//+------------------------------------------------------------------+
//|                         Full_Recovery_Grid_System_v1_10_UtilityMode.mq5 |
//|                                  Copyright 2026, Master Blueprint |
//|                                             https://www.mql5.com  |
//| v1.02 BugFixed Changelog:                                      |
//| - Separate Magic Numbers: FIRST / HEDGE / RECOVERY              |
//| - Recovery distance ignores Hedge positions                     |
//| - Partial Close closes Recovery + Hedge and resets lock flag    |
//| - New Bar Guard for primary entry                               |
//| - Partial TP threshold uses InpTPPointsPartial                  |
//| - Spread Guard before order execution                           |
//| v1.03 Dashboard Changelog:                                      |
//| - Added chart dashboard for entry/recovery/risk telemetry        |
//| - Shows basket profit, DD, margin, spread, levels, ATR step      |
//| v1.04 Deprecated Clean Changelog:                               |
//| - Replaced ACCOUNT_FREEMARGIN with ACCOUNT_MARGIN_FREE           |
//| - Removed deprecated POSITION_COMMISSION usage                   |
//| - Added GetSelectedPositionCommission() via history deals        |
//| v1.05 Big Dashboard Changelog:                                  |
//| - Replaced Comment dashboard with large OBJ_LABEL panel          |
//| - Added colored sections, larger fonts, and top-left layout      |
//| v1.06 Dashboard Permission Fix Changelog:                        |
//| - Fixed Permission display while no positions are open            |
//| - Primary-entry state now shows BB+RSI waiting message            |
//| v1.07 Progress Bar Dashboard Changelog:                          |
//| - Added text progress bar for Entry/Grid Readiness                |
//| v1.08 Utility Mode Changelog:                                    |
//| - Added STANDALONE / UTILITY_MANUAL / UTILITY_AUTO modes          |
//| - Added target magic filtering for manual or external EA recovery |
//| v1.09 Critical/Major/Minor Fixes Changelog:                       |
//| - Reverse partial-close order so Recovery/Hedge close after success|
//| - Restore isLockingExecuted from existing Hedge positions on init  |
//| - Avoid wiping SL/TP during locking phase                          |
//| - Add recovery lot hard cap using max volume and free margin       |
//| - Tie-break same-time last orders by highest ticket                |
//| - Prevent near-zero hedge lots using minimum symbol volume         |
//| - Align dashboard RSI readiness with closed-bar entry signal       |
//| - Add retry loop and logging to CloseAllPositions                  |
//| - Remove unsafe long-to-int cast for utility target magic display  |
//| - Validate critical zero/invalid inputs in OnInit                  |
//| - Close orphan hedge/recovery positions when target order is gone  |
//| v1.10 Stability Pack Changelog:                                  |
//| - Removed unnecessary PositionModify in locking lot scan           |
//| - Added retries for closing recovery and hedge positions           |
//| - Added locked-state guard to orphan internal cleanup              |
//| - Returned signed grid distance and guarded dashboard readiness    |
//| - Passed stable position identifiers to commission calculation     |
//| - Added separate hedge trigger points input                        |
//| - Updated dashboard version title                                  |
//| - Normalized lot digits from symbol volume step                    |
//| - Set initial TP from actual fill price                            |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, Master Blueprint"
#property link      "https://www.mql5.com"
#property version   "1.10"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

#define EXPERT_MAGIC_FIRST    888000
#define EXPERT_MAGIC_HEDGE    888500
#define EXPERT_MAGIC_RECOVERY 888999

//--- ENUMS
enum ENUM_FILTER_MODE { FILTER_OFF, FILTER_CANDLE, FILTER_RSI };
enum ENUM_MAX_LEVEL_ACTION { ACTION_FREEZE_GRID, ACTION_HARD_CUT_ALL };
enum ENUM_ENTRY_MODE
{
    MODE_STANDALONE,      // EA เปิดไม้แรกเองด้วย BB+RSI
    MODE_UTILITY_MANUAL,  // แก้พอร์ตให้ออเดอร์เทรดมือ Magic = 0
    MODE_UTILITY_AUTO     // แก้พอร์ตให้ EA ตัวอื่นตาม Target Magic
};

//+------------------------------------------------------------------+
//| INPUT PARAMETERS                                                 |
//+------------------------------------------------------------------+
sinput string SECTION_1 = "====== 1. ENTRY & UTILITY MODE ======";
input ENUM_ENTRY_MODE   InpEntryMode        = MODE_STANDALONE;   // โหมดการทำงานของ EA
input long              InpTargetMagicNumber= 123456;            // Magic Number ของ EA เป้าหมาย สำหรับ UTILITY_AUTO
input int               InpBB_Period        = 20;                // Bollinger Bands Period
input double            InpBB_Deviation     = 2.0;               // Bollinger Bands Deviation
input int               InpInitialRSI_Period= 14;                // RSI Period (ไม้แรก)
input double            InpInitialRSI_OS    = 30.0;              // RSI Oversold (ไม้แรก)
input double            InpInitialRSI_OB    = 70.0;              // RSI Overbought (ไม้แรก)
input double            InpFirstLotSize     = 0.01;              // ขนาดลอตเริ่มต้นของไม้ที่ 1
input int               InpInitialTPPoints  = 200;               // Take Profit ไม้แรก (Points)

sinput string SECTION_2 = "====== 2. RECOVERY GRID MATRIX ======";
input double            InpPartToCloseRatio = 4.0;               // ตัวหารแบ่งปิดไม้ลบ (Lot ไม้ลบ / ค่านี้)
input double            InpVolumeMultiplier = 1.5;               // ตัวคูณลอตไม้แก้แรก (PartToClose * ค่านี้)
input double            InpLotMultiplier    = 1.2;               // ตัวคูณลอตสำหรับไม้กริดถัดไป
input int               InpTPPointsPartial  = 300;               // เป้าหมายระยะกำไรสำหรับการปิดรายครั้ง (Points)

sinput string SECTION_3 = "====== 3. DYNAMIC STEP ======";
input ENUM_TIMEFRAMES   InpATRTimeframe     = PERIOD_D1;         // ไทม์เฟรมคำนวณความผันผวน
input int               InpATRLength        = 14;                // ATR Period
input double            InpATRDivider       = 3.0;               // ตัวหาร ATR หาค่าก้าวเริ่มต้น (Base Step)
input double            InpStepMultiplier   = 1.2;               // ตัวคูณขยายระยะห่างตารางในไม้ลึก

sinput string SECTION_4 = "====== 4. TREND FILTER MODULE ======";
input ENUM_FILTER_MODE  InpFilterMode       = FILTER_RSI;        // โหมดกรองเทรนด์สำหรับไม้แก้เกม
input ENUM_TIMEFRAMES   InpFilterTimeframe  = PERIOD_H1;         // ไทม์เฟรมตรวจสอบแนวโน้มหลัก
input int               InpRecoveryRSI_Peri = 14;                // RSI Period (ไม้แก้)
input double            InpRecoveryRSI_OS   = 25.0;              // RSI Oversold สำหรับฝั่ง Buy แก้เกม
input double            InpRecoveryRSI_OB   = 75.0;              // RSI Overbought สำหรับฝั่ง Sell แก้เกม

sinput string SECTION_5 = "====== 5. SAFETY & MAX LEVELS ======";
input int               InpMaxRecoveryLevels= 6;                 // จำนวนไม้แก้เกมสูงสุด (Max Levels)
input int               InpHedgeTriggerPoints = 0;               // จุดที่ primary ต้องติดลบก่อน hedge (0 = ใช้ค่า ATR Step แรก)
input ENUM_MAX_LEVEL_ACTION InpMaxLevelAct  = ACTION_FREEZE_GRID; // สิ่งที่ต้องทำเมื่อไม้ครบโควตา
input double            InpEmergencyMarginLevel = 30.0;          // ตัดขาดทุนทั้งหมดเมื่อ Margin Level ต่ำกว่า (%)
input double            InpBasketTPMoney    = 10.0;              // กำไรรวมของพอร์ตรวมค่า Swap/Comm แล้วล้างพอร์ต ($)
input int               InpMaxSpreadPoints  = 50;                // Spread สูงสุดที่ยอมให้เปิดออเดอร์ (Points)

sinput string SECTION_6 = "====== 6. DASHBOARD ======";
input bool              InpShowDashboard    = true;              // แสดง Dashboard บนกราฟ
input int               InpDashboardRefreshSeconds = 1;          // ความถี่อัปเดต Dashboard (วินาที)
input int               InpDashboardFontSize = 11;                 // ขนาดตัวอักษร Dashboard
input int               InpDashboardTitleFontSize = 14;            // ขนาดหัวข้อ Dashboard
input int               InpDashboardX = 10;                        // ระยะ Dashboard จากซ้าย
input int               InpDashboardY = 18;                        // ระยะ Dashboard จากบน
input int               InpDashboardLineHeight = 18;               // ระยะห่างแต่ละบรรทัด
input int               InpDashboardPanelWidth = 470;              // ความกว้างพื้นหลัง Dashboard
input int               InpDashboardPanelHeight = 790;             // ความสูงพื้นหลัง Dashboard

sinput string SECTION_7 = "====== 7. WEB DASHBOARD ======";
input bool              WebDashboard_Enable      = true;
input string            WebDashboard_Url         = "http://127.0.0.1:8787/api/telemetry";
input string            WebDashboard_Token       = "spider-local-token";
input int               WebDashboard_IntervalSec = 1;

//--- GLOBAL VARIABLES
bool isLockingExecuted = false;

int hBB = INVALID_HANDLE;
int hInitialRSI = INVALID_HANDLE;
int hATR = INVALID_HANDLE;
int hRecoveryRSI = INVALID_HANDLE;

datetime g_lastDashboardUpdate = 0;
string   g_lastActionMessage = "EA initialized";
datetime g_lastWebDashboardPost = 0;
datetime g_lastWebDashboardErrorLog = 0;

bool SymbolMatches(string a, string b)
{
    StringToUpper(a);
    StringToUpper(b);
    return(a == b);
}

//+------------------------------------------------------------------+
//| Utility: normalize lot                                           |
//+------------------------------------------------------------------+
double NormalizeLot(double lot)
{
    double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
    double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
    double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

    if(lot < minLot) lot = minLot;
    if(lot > maxLot) lot = maxLot;

    if(stepLot > 0.0)
        lot = MathFloor(lot / stepLot) * stepLot;

    int lotDigits = 2;
    if(stepLot > 0.0 && stepLot < 0.1)
        lotDigits = (int)MathRound(-MathLog10(stepLot));
    return(NormalizeDouble(lot, lotDigits));
}

//+------------------------------------------------------------------+
//| Utility: selected position commission without deprecated property |
//+------------------------------------------------------------------+
double GetSelectedPositionCommission(ulong positionId = 0)
{
    // POSITION_COMMISSION is deprecated in newer MQL5 builds.
    // This helper estimates commission for the currently selected position
    // from its related history deals via POSITION_IDENTIFIER.
    if(positionId == 0)
        positionId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
    if(positionId == 0)
        return(0.0);

    double commission = 0.0;

    if(!HistorySelectByPosition(positionId))
        return(0.0);

    int totalDeals = HistoryDealsTotal();
    for(int i = 0; i < totalDeals; i++)
    {
        ulong dealTicket = HistoryDealGetTicket(i);
        if(dealTicket == 0) continue;

        commission += HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
    }

    return(commission);
}

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
    trade.SetExpertMagicNumber(EXPERT_MAGIC_RECOVERY);

    if(InpPartToCloseRatio <= 0.0)
    {
        Print("ERROR: InpPartToCloseRatio must be > 0");
        return(INIT_PARAMETERS_INCORRECT);
    }
    if(InpATRDivider <= 0.0)
    {
        Print("ERROR: InpATRDivider must be > 0");
        return(INIT_PARAMETERS_INCORRECT);
    }
    if(InpFirstLotSize <= 0.0)
    {
        Print("ERROR: InpFirstLotSize must be > 0");
        return(INIT_PARAMETERS_INCORRECT);
    }
    if(InpMaxRecoveryLevels < 1)
    {
        Print("ERROR: InpMaxRecoveryLevels must be >= 1");
        return(INIT_PARAMETERS_INCORRECT);
    }

    hBB = iBands(_Symbol, PERIOD_M15, InpBB_Period, 0, InpBB_Deviation, PRICE_CLOSE);
    hInitialRSI = iRSI(_Symbol, PERIOD_M15, InpInitialRSI_Period, PRICE_CLOSE);
    hATR = iATR(_Symbol, InpATRTimeframe, InpATRLength);
    hRecoveryRSI = iRSI(_Symbol, InpFilterTimeframe, InpRecoveryRSI_Peri, PRICE_CLOSE);

    if(hBB == INVALID_HANDLE || hInitialRSI == INVALID_HANDLE || hATR == INVALID_HANDLE || hRecoveryRSI == INVALID_HANDLE)
    {
        Print("Indicator handle creation failed.");
        return(INIT_FAILED);
    }

    // Restore locking flag from real hedge positions
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        if(PositionGetInteger(POSITION_MAGIC) == EXPERT_MAGIC_HEDGE)
        {
            isLockingExecuted = true;
            Print("OnInit: Hedge position found — restoring isLockingExecuted = true");
            break;
        }
    }

    return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
    if(hBB != INVALID_HANDLE) IndicatorRelease(hBB);
    if(hInitialRSI != INVALID_HANDLE) IndicatorRelease(hInitialRSI);
    if(hATR != INVALID_HANDLE) IndicatorRelease(hATR);
    if(hRecoveryRSI != INVALID_HANDLE) IndicatorRelease(hRecoveryRSI);

    Comment("");
    DeleteDashboardObjects();
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
    UpdateDashboard();
    MaybePostWebDashboardTelemetry();

    double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);

    if(marginLevel > 0.0 && marginLevel <= InpEmergencyMarginLevel && CountCurrentPositions() > 0)
    {
        CloseAllPositions();
        g_lastActionMessage = "EMERGENCY STOP OUT: margin level too low";
        Print("EMERGENCY STOP OUT TRIGGERED!");
        UpdateDashboard(true);
        return;
    }

    if(GetTotalBasketProfit() >= InpBasketTPMoney && CountCurrentPositions() > 0)
    {
        CloseAllPositions();
        isLockingExecuted = false;
        g_lastActionMessage = "Basket TP reached: closed managed positions";
        Print("BASKET TAKE PROFIT REACHED. MANAGED POSITIONS CLOSED.");
        UpdateDashboard(true);
        return;
    }

    if(CountPrimarySourcePositions() == 0 && CountInternalRecoveryPositions() > 0
       && isLockingExecuted)
    {
        Print("[FullRecovery] Orphan detected: primary gone, internal remain. Cleaning up.");
        CloseInternalRecoveryPositions();
        isLockingExecuted = false;
        g_lastActionMessage = "Orphan hedge/recovery cleanup: target position not found";
        Print("ORPHAN INTERNAL POSITIONS CLEANED: no target/source position remains.");
        UpdateDashboard(true);
        return;
    }

    int totalPositions = CountCurrentPositions();

    // STANDALONE: EA is allowed to open its own first order.
    if(InpEntryMode == MODE_STANDALONE && totalPositions == 0)
    {
        isLockingExecuted = false;
        ExecutePrimaryEntryEngine();
        UpdateDashboard();
        return;
    }

    // UTILITY modes: EA must not open the first order by itself.
    // It waits until it finds a target manual order or target EA order.
    if((InpEntryMode == MODE_UTILITY_MANUAL || InpEntryMode == MODE_UTILITY_AUTO) && totalPositions == 0)
    {
        isLockingExecuted = false;
        g_lastActionMessage = "Utility mode: waiting for target position";
        UpdateDashboard();
        return;
    }

    if(totalPositions > 0)
    {
        if(IsFirstOrderInDrawdown() && !isLockingExecuted)
        {
            ExecuteLockingPhase();
        }

        int currentRecoveryLevels = GetCurrentRecoveryLevels();
        if(currentRecoveryLevels < InpMaxRecoveryLevels)
        {
            int nextRequiredStep = CalculateDynamicStep(currentRecoveryLevels);
            if(GetDistanceFromLastOrder() >= nextRequiredStep && IsTrendFilterApproved())
            {
                OpenAveragingOrder();
                UpdateDashboard(true);
            }
        }
        else
        {
            if(InpMaxLevelAct == ACTION_HARD_CUT_ALL)
            {
                CloseAllPositions();
                isLockingExecuted = false;
                g_lastActionMessage = "Max recovery levels reached: hard cut managed positions";
                Print("MAX LEVELS REACHED. HARD CUT EXECUTED.");
                UpdateDashboard(true);
                return;
            }
        }

        ProcessPartialRecoveryManager();
        UpdateDashboard();
    }
}

//+------------------------------------------------------------------+
//| MODULE 1: PRIMARY ENTRY ENGINE                                   |
//+------------------------------------------------------------------+
void ExecutePrimaryEntryEngine()
{
    // In Utility modes, this EA must not create the first order.
    if(InpEntryMode != MODE_STANDALONE) return;
    if(!IsSpreadAcceptable()) return;

    // BUG-m1: Bar Lock Guard
    // เปิดไม้แรกได้เพียง 1 ครั้งต่อแท่ง M15 เพื่อป้องกันสัญญาณ BB+RSI ตรงหลาย tick แล้วเปิดซ้ำ
    static datetime lastBarTime = 0;
    datetime currentBarTime = iTime(_Symbol, PERIOD_M15, 0);
    if(currentBarTime == lastBarTime) return;

    double upperBand[1], middleBand[1], lowerBand[1], rsi[1];

    if(CopyBuffer(hBB, 0, 1, 1, middleBand) <= 0) return;
    if(CopyBuffer(hBB, 1, 1, 1, upperBand) <= 0) return;
    if(CopyBuffer(hBB, 2, 1, 1, lowerBand) <= 0) return;
    if(CopyBuffer(hInitialRSI, 0, 1, 1, rsi) <= 0) return;

    double closePrice = iClose(_Symbol, PERIOD_M15, 1);
    double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
    double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
    double lot = NormalizeLot(InpFirstLotSize);

    // BUG-M1: ไม้แรกต้องใช้ Magic แยกจาก Recovery/Hedge
    trade.SetExpertMagicNumber(EXPERT_MAGIC_FIRST);

    bool sent = false;

    if(closePrice <= lowerBand[0] && rsi[0] <= InpInitialRSI_OS)
    {
        sent = trade.Buy(lot, _Symbol, ask, 0.0, 0.0, "First_Order_BUY");
    }
    else if(closePrice >= upperBand[0] && rsi[0] >= InpInitialRSI_OB)
    {
        sent = trade.Sell(lot, _Symbol, bid, 0.0, 0.0, "First_Order_SELL");
    }

    if(sent && trade.ResultRetcode() == TRADE_RETCODE_DONE)
    {
        lastBarTime = currentBarTime;
        string side = (closePrice <= lowerBand[0] ? "BUY" : "SELL");

        // ตั้ง TP จาก fill price จริง เพื่อให้ห่างตรง InpInitialTPPoints พอดี
        ulong ticket = trade.ResultOrder();
        if(ticket > 0 && PositionSelectByTicket(ticket))
        {
            double fillPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            double tp = (side == "BUY")
                        ? fillPrice + InpInitialTPPoints * _Point
                        : fillPrice - InpInitialTPPoints * _Point;
            double sl = PositionGetDouble(POSITION_SL);
            trade.PositionModify(ticket, sl, tp);
        }

        g_lastActionMessage = "Primary entry opened: " + side;
    }
}

//+------------------------------------------------------------------+
//| MODULE 2: PROTECTION & LOCKING PHASE                             |
//+------------------------------------------------------------------+
void ExecuteLockingPhase()
{
    if(!IsSpreadAcceptable()) return;

    double buyLots = 0.0;
    double sellLots = 0.0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsManagedPosition(magic)) continue;

        long   type = PositionGetInteger(POSITION_TYPE);
        double lot  = PositionGetDouble(POSITION_VOLUME);

        if(type == POSITION_TYPE_BUY)  buyLots  += lot;
        if(type == POSITION_TYPE_SELL) sellLots += lot;
    }

    double netLot = buyLots - sellLots;
    double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
    if(MathAbs(netLot) < minLot)
    {
        isLockingExecuted = true;
        return;
    }

    double hedgeLot = NormalizeLot(MathAbs(netLot));
    trade.SetExpertMagicNumber(EXPERT_MAGIC_HEDGE);

    if(netLot > 0.0)
    {
        trade.Sell(hedgeLot, _Symbol, SymbolInfoDouble(_Symbol, SYMBOL_BID), 0.0, 0.0, "HEDGE_LOCK_SELL");
        g_lastActionMessage = "Hedge lock opened: SELL lot=" + DoubleToString(hedgeLot, 2);
    }
    else
    {
        trade.Buy(hedgeLot, _Symbol, SymbolInfoDouble(_Symbol, SYMBOL_ASK), 0.0, 0.0, "HEDGE_LOCK_BUY");
        g_lastActionMessage = "Hedge lock opened: BUY lot=" + DoubleToString(hedgeLot, 2);
    }

    isLockingExecuted = true;
}

//+------------------------------------------------------------------+
//| MODULE 3: DYNAMIC STEP GENERATOR                                 |
//+------------------------------------------------------------------+
int CalculateDynamicStep(int currentLevel)
{
    double atr[1];
    double baseStep = 200.0;

    if(CopyBuffer(hATR, 0, 1, 1, atr) > 0 && atr[0] > 0.0)
        baseStep = (atr[0] / _Point) / InpATRDivider;

    int finalStepPoints = (int)MathRound(baseStep * MathPow(InpStepMultiplier, currentLevel));
    if(finalStepPoints < 1) finalStepPoints = 1;

    return(finalStepPoints);
}

//+------------------------------------------------------------------+
//| MODULE 4: TREND FILTER MODULE                                    |
//+------------------------------------------------------------------+
bool IsTrendFilterApproved()
{
    if(InpFilterMode == FILTER_OFF) return(true);

    int direction = GetRecoveryDirection();
    if(direction == 0) return(false);

    if(InpFilterMode == FILTER_CANDLE)
    {
        double openPrice = iOpen(_Symbol, InpFilterTimeframe, 1);
        double closePrice = iClose(_Symbol, InpFilterTimeframe, 1);

        if(direction > 0 && closePrice > openPrice) return(true);
        if(direction < 0 && closePrice < openPrice) return(true);

        return(false);
    }

    if(InpFilterMode == FILTER_RSI)
    {
        double rsi[1];
        if(CopyBuffer(hRecoveryRSI, 0, 1, 1, rsi) <= 0) return(false);

        if(direction > 0 && rsi[0] <= InpRecoveryRSI_OS) return(true);
        if(direction < 0 && rsi[0] >= InpRecoveryRSI_OB) return(true);

        return(false);
    }

    return(false);
}

//+------------------------------------------------------------------+
//| MODULE 5: PARTIAL CLOSE MANAGER                                  |
//+------------------------------------------------------------------+
void ProcessPartialRecoveryManager()
{
    ulong furthestLossTicket = 0;
    double maxLossAmount = 0.0;

    // 1) หาไม้ที่ขาดทุนหนักที่สุดใน Symbol ปัจจุบัน
    //    ตัวนี้คือไม้ที่ระบบจะค่อย ๆ ตัดออกด้วย Partial Close
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsPrimarySourcePosition(magic)) continue;

        double positionProfit = PositionGetDouble(POSITION_PROFIT)
                              + PositionGetDouble(POSITION_SWAP)
                              + GetSelectedPositionCommission(posId);

        if(positionProfit < maxLossAmount)
        {
            maxLossAmount = positionProfit;
            furthestLossTicket = ticket;
        }
    }

    // 2) รวมกำไรสุทธิจากกลุ่มไม้แก้เกมเท่านั้น
    // BUG-M1: กรองด้วย Magic EXPERT_MAGIC_RECOVERY เป็นหลัก ไม่พึ่ง comment แล้ว
    double netAveragingProfit = 0.0;
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        if(PositionGetInteger(POSITION_MAGIC) != EXPERT_MAGIC_RECOVERY) continue;

        netAveragingProfit += PositionGetDouble(POSITION_PROFIT);
        netAveragingProfit += PositionGetDouble(POSITION_SWAP);
        netAveragingProfit += GetSelectedPositionCommission(posId);
    }

    if(furthestLossTicket <= 0) return;
    if(netAveragingProfit <= 0.0) return;
    if(!PositionSelectByTicket(furthestLossTicket)) return;
    ulong furthestLossPosId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);

    double fullLot = PositionGetDouble(POSITION_VOLUME);
    if(fullLot <= 0.0) return;

    // 3) คำนวณ Lot ส่วนที่จะตัดจากไม้ลบ
    double partToClose = NormalizeLot(fullLot / InpPartToCloseRatio);
    if(partToClose > fullLot) partToClose = fullLot;

    double totalPositionLoss = PositionGetDouble(POSITION_PROFIT)
                             + PositionGetDouble(POSITION_SWAP)
                             + GetSelectedPositionCommission(furthestLossPosId);

    // 4) lossForThisPart เป็นค่าติดลบตามสัดส่วน Lot ที่จะ Partial Close
    double lossForThisPart = (totalPositionLoss / fullLot) * partToClose;

    // 5) สูตร Partial Close ตาม Blueprint เดิม:
    //    netResultAfterPartial = กำไรไม้แก้เกม + ขาดทุนของชิ้นส่วนที่จะตัด
    //    ตัวอย่าง: +15 + (-10) = +5
    double netResultAfterPartial = netAveragingProfit + lossForThisPart;

    // BUG-m2: ใช้ InpTPPointsPartial เป็น threshold แยกจาก Basket TP
    double partialThreshold = CalcPartialTPThreshold(partToClose);

    if(netResultAfterPartial >= partialThreshold)
    {
        // BUG-M3: เมื่อ Partial Recovery สำเร็จ ต้องปิดทั้ง Recovery และ Hedge
        // เพื่อไม่ให้พอร์ตยังถูกล็อกค้างหลังจากตัดขาดทุนสำเร็จ
        if(trade.PositionClosePartial(furthestLossTicket, partToClose))
        {
            CloseAllAveragingOrders();
            CloseHedgeOrders();
            isLockingExecuted = false;
            g_lastActionMessage = "Partial close executed: part lot=" + DoubleToString(partToClose, 2);

            Print("Master Blueprint Telemetry: Partial Recovery Executed Successfully. NetAfterPartial=",
                  DoubleToString(netResultAfterPartial, 2),
                  " Threshold=", DoubleToString(partialThreshold, 2),
                  " AveragingProfit=", DoubleToString(netAveragingProfit, 2),
                  " LossPart=", DoubleToString(lossForThisPart, 2),
                  " PartLot=", DoubleToString(partToClose, 2));
        }
        else
        {
            Print("Partial Recovery Failed. Retcode=", trade.ResultRetcode(),
                  " Description=", trade.ResultRetcodeDescription());
        }
    }
}

//+------------------------------------------------------------------+
//| Recovery order execution                                         |
//+------------------------------------------------------------------+
void OpenAveragingOrder()
{
    if(!IsSpreadAcceptable()) return;

    int direction = GetRecoveryDirection();
    if(direction == 0) return;

    int level = GetCurrentRecoveryLevels();

    // 1) ใช้ Lot ของไม้ที่ขาดทุนหนักที่สุดเป็นฐานตาม Blueprint
    double largestLossLot = GetLargestLossLot();
    if(largestLossLot <= 0.0)
        largestLossLot = InpFirstLotSize;

    // 2) คำนวณชิ้นส่วนที่จะใช้ Partial Close ก่อน
    //    นี่คือฐานคณิตศาสตร์ของระบบแก้พอร์ต:
    //    PartToClose = Lot ไม้ลบหนักสุด / InpPartToCloseRatio
    double partToClose = largestLossLot / InpPartToCloseRatio;

    // 3) คำนวณ Lot ไม้แก้จาก PartToClose
    //    ไม้แก้แรก: partToClose * InpVolumeMultiplier
    //    ไม้แก้ level ถัดไป: คูณเพิ่มด้วย MathPow(InpLotMultiplier, level)
    double rawRecoveryLot = partToClose
                          * InpVolumeMultiplier
                          * MathPow(InpLotMultiplier, level);

    double lot = NormalizeLot(rawRecoveryLot);

    double maxAllowedLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
    double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
    double marginPerLot = SymbolInfoDouble(_Symbol, SYMBOL_MARGIN_INITIAL);
    if(marginPerLot > 0.0)
    {
        double marginBasedMax = NormalizeLot((freeMargin * 0.8) / marginPerLot);
        if(marginBasedMax < maxAllowedLot) maxAllowedLot = marginBasedMax;
    }
    if(lot > maxAllowedLot)
    {
        Print("Lot capped from ", DoubleToString(lot,2), " to ", DoubleToString(maxAllowedLot,2),
              " due to margin/max limit.");
        lot = NormalizeLot(maxAllowedLot);
    }
    if(lot <= 0.0)
    {
        Print("OpenAveragingOrder: Lot = 0 after cap. Skipping.");
        return;
    }

    trade.SetExpertMagicNumber(EXPERT_MAGIC_RECOVERY);

    bool sent = false;

    if(direction > 0)
    {
        sent = trade.Buy(lot,
                         _Symbol,
                         SymbolInfoDouble(_Symbol, SYMBOL_ASK),
                         0.0,
                         0.0,
                         "RECOVERY_BUY");
    }
    else
    {
        sent = trade.Sell(lot,
                          _Symbol,
                          SymbolInfoDouble(_Symbol, SYMBOL_BID),
                          0.0,
                          0.0,
                          "RECOVERY_SELL");
    }

    if(sent)
    {
        g_lastActionMessage = "Recovery order opened: level=" + IntegerToString(level) + " lot=" + DoubleToString(lot, 2);
        Print("OpenAveragingOrder: Level=", level,
              " LargestLossLot=", DoubleToString(largestLossLot, 2),
              " PartToClose=", DoubleToString(partToClose, 2),
              " RawRecoveryLot=", DoubleToString(rawRecoveryLot, 4),
              " NormalizedLot=", DoubleToString(lot, 2));
    }
    else
    {
        Print("OpenAveragingOrder Failed. Retcode=", trade.ResultRetcode(),
              " Description=", trade.ResultRetcodeDescription());
    }
}

string WebJsonEscape(const string value)
{
    string out = value;
    StringReplace(out, "\\", "\\\\");
    StringReplace(out, "\"", "\\\"");
    StringReplace(out, "\r", "\\r");
    StringReplace(out, "\n", "\\n");
    return(out);
}

string UlongToString(ulong value)
{
    return(StringFormat("%I64u", value));
}

string PositionTypeToString(long type)
{
    if(type == POSITION_TYPE_BUY)  return("buy");
    if(type == POSITION_TYPE_SELL) return("sell");
    return("unknown");
}

string PositionRoleToString(long magic)
{
    if(IsPrimarySourcePosition(magic))       return("MAIN");
    if(magic == EXPERT_MAGIC_HEDGE)         return("HEDGE");
    if(magic == EXPERT_MAGIC_RECOVERY)      return("RECOVERY");
    return("OTHER");
}

string GetRecoverySystemStatus()
{
    int primaryCount = CountPrimarySourcePositions();
    int internalCount = CountInternalRecoveryPositions();
    int recoveryCount = GetCurrentRecoveryLevels();

    if(primaryCount + internalCount == 0)
        return(InpEntryMode == MODE_STANDALONE ? "WAITING PRIMARY ENTRY" : "UTILITY: WAITING TARGET ORDER");
    if(isLockingExecuted && recoveryCount == 0)
        return("HEDGE LOCKED / WAITING RECOVERY");
    if(recoveryCount > 0)
        return("RECOVERY GRID RUNNING");
    return("PRIMARY ORDER ACTIVE");
}

string GetRecoveryPermissionText()
{
    bool spreadOK = IsSpreadAcceptableSilent();
    int currentLevel = GetCurrentRecoveryLevels();
    int nextStep = CalculateDynamicStep(currentLevel);
    double distance = GetDistanceFromLastOrder();

    if(CountCurrentPositions() == 0)
    {
        if(!spreadOK) return("BLOCKED: SPREAD TOO WIDE");
        if(InpEntryMode == MODE_STANDALONE) return("WAIT: BB+RSI SIGNAL");
        return("WAIT: TARGET POSITION");
    }

    if(currentLevel >= InpMaxRecoveryLevels) return("BLOCKED: MAX LEVEL");
    if(!spreadOK) return("BLOCKED: SPREAD TOO WIDE");
    if(distance < nextStep) return("WAIT: DISTANCE NOT ENOUGH");
    if(!IsTrendFilterApproved()) return("WAIT: TREND FILTER");
    return("APPROVED: READY TO OPEN");
}

string BuildWebDashboardTelemetryJson()
{
    int primaryCount = 0, hedgeCount = 0, recoveryCount = 0;
    int buyCount = 0, sellCount = 0;
    double buyLots = 0.0, sellLots = 0.0;
    string positionsJson = "";
    bool firstPosition = true;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsManagedPosition(magic)) continue;

        long type = PositionGetInteger(POSITION_TYPE);
        double lot = PositionGetDouble(POSITION_VOLUME);
        double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
        double sl = PositionGetDouble(POSITION_SL);
        double tp = PositionGetDouble(POSITION_TP);
        double currentPrice = PositionGetDouble(POSITION_PRICE_CURRENT);
        double profit = PositionGetDouble(POSITION_PROFIT);
        datetime posTime = (datetime)PositionGetInteger(POSITION_TIME);
        string comment = PositionGetString(POSITION_COMMENT);

        if(type == POSITION_TYPE_BUY)
        {
            buyCount++;
            buyLots += lot;
        }
        else if(type == POSITION_TYPE_SELL)
        {
            sellCount++;
            sellLots += lot;
        }

        if(IsPrimarySourcePosition(magic)) primaryCount++;
        else if(magic == EXPERT_MAGIC_HEDGE) hedgeCount++;
        else if(magic == EXPERT_MAGIC_RECOVERY) recoveryCount++;

        if(!firstPosition)
            positionsJson += ",";
        firstPosition = false;

        positionsJson += "{";
        positionsJson += "\"symbol\":\"" + WebJsonEscape(PositionGetString(POSITION_SYMBOL)) + "\"";
        positionsJson += ",\"ticket\":\"" + UlongToString(ticket) + "\"";
        positionsJson += ",\"time\":\"" + WebJsonEscape(TimeToString(posTime, TIME_DATE|TIME_SECONDS)) + "\"";
        positionsJson += ",\"type\":\"" + PositionTypeToString(type) + "\"";
        positionsJson += ",\"role\":\"" + PositionRoleToString(magic) + "\"";
        positionsJson += ",\"volume\":" + DoubleToString(lot, 2);
        positionsJson += ",\"openPrice\":" + DoubleToString(openPrice, _Digits);
        positionsJson += ",\"sl\":" + DoubleToString(sl, _Digits);
        positionsJson += ",\"tp\":" + DoubleToString(tp, _Digits);
        positionsJson += ",\"currentPrice\":" + DoubleToString(currentPrice, _Digits);
        positionsJson += ",\"profit\":" + DoubleToString(profit, 2);
        positionsJson += ",\"magic\":" + IntegerToString(magic);
        positionsJson += ",\"comment\":\"" + WebJsonEscape(comment) + "\"";
        positionsJson += "}";
    }

    double balance = AccountInfoDouble(ACCOUNT_BALANCE);
    double equity = AccountInfoDouble(ACCOUNT_EQUITY);
    double margin = AccountInfoDouble(ACCOUNT_MARGIN);
    double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
    double ddPct = (balance > 0.0 ? MathMax(0.0, (balance - equity) / balance * 100.0) : 0.0);
    double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
    if(marginLevel <= 0.0) marginLevel = 9999.0;

    int level = GetCurrentRecoveryLevels();
    int nextStep = CalculateDynamicStep(level);
    double distance = GetDistanceFromLastOrder();

    string json = "{";
    json += "\"token\":\"" + WebJsonEscape(WebDashboard_Token) + "\"";
    json += ",\"source\":\"full_recovery\"";
    json += ",\"symbol\":\"" + WebJsonEscape(_Symbol) + "\"";
    json += ",\"entryMode\":\"" + WebJsonEscape(EntryModeToString()) + "\"";
    json += ",\"targetMagic\":" + IntegerToString(InpTargetMagicNumber);
    json += ",\"hedgeMagic\":" + IntegerToString(EXPERT_MAGIC_HEDGE);
    json += ",\"recoveryMagic\":" + IntegerToString(EXPERT_MAGIC_RECOVERY);
    json += ",\"primaryCount\":" + IntegerToString(primaryCount);
    json += ",\"hedgeCount\":" + IntegerToString(hedgeCount);
    json += ",\"recoveryCount\":" + IntegerToString(recoveryCount);
    json += ",\"buyCount\":" + IntegerToString(buyCount);
    json += ",\"sellCount\":" + IntegerToString(sellCount);
    json += ",\"buyLots\":" + DoubleToString(buyLots, 2);
    json += ",\"sellLots\":" + DoubleToString(sellLots, 2);
    json += ",\"basketProfit\":" + DoubleToString(GetTotalBasketProfit(), 2);
    json += ",\"basketTpTarget\":" + DoubleToString(InpBasketTPMoney, 2);
    json += ",\"isLockingExecuted\":" + (isLockingExecuted ? "true" : "false");
    json += ",\"systemStatus\":\"" + WebJsonEscape(GetRecoverySystemStatus()) + "\"";
    json += ",\"permission\":\"" + WebJsonEscape(GetRecoveryPermissionText()) + "\"";
    json += ",\"distancePoints\":" + DoubleToString(distance, 0);
    json += ",\"stepPoints\":" + IntegerToString(nextStep);
    json += ",\"marginLevel\":" + DoubleToString(marginLevel, 2);
    json += ",\"drawdownPct\":" + DoubleToString(ddPct, 2);
    json += ",\"account\":{";
    json += "\"balance\":" + DoubleToString(balance, 2);
    json += ",\"equity\":" + DoubleToString(equity, 2);
    json += ",\"margin\":" + DoubleToString(margin, 2);
    json += ",\"freeMargin\":" + DoubleToString(freeMargin, 2);
    json += ",\"marginLevel\":" + DoubleToString(marginLevel, 2);
    json += ",\"floatingProfit\":" + DoubleToString(equity - balance, 2);
    json += "}";
    json += ",\"positions\":[" + positionsJson + "]";
    json += ",\"lastAction\":\"" + WebJsonEscape(g_lastActionMessage) + "\"";
    json += "}";
    return(json);
}

bool PostWebDashboardTelemetry(const string payload)
{
    char post[];
    int postLen = StringToCharArray(payload, post, 0, WHOLE_ARRAY, CP_UTF8);
    if(postLen > 0 && post[postLen - 1] == 0)
        ArrayResize(post, postLen - 1);

    char result[];
    string resultHeaders = "";
    string headers = "Content-Type: application/json\r\nX-Dashboard-Token: " + WebDashboard_Token + "\r\n";

    ResetLastError();
    int status = WebRequest("POST", WebDashboard_Url, headers, 1000, post, result, resultHeaders);
    if(status < 200 || status >= 300)
    {
        if(TimeCurrent() - g_lastWebDashboardErrorLog >= 30)
        {
            Print("[FullRecovery][WebDashboard] POST failed status=", status, " err=", GetLastError());
            g_lastWebDashboardErrorLog = TimeCurrent();
        }
        return(false);
    }
    return(true);
}

void MaybePostWebDashboardTelemetry()
{
    if(!WebDashboard_Enable) return;
    int intervalSec = MathMax(WebDashboard_IntervalSec, 1);
    if(TimeCurrent() - g_lastWebDashboardPost < intervalSec) return;

    g_lastWebDashboardPost = TimeCurrent();
    PostWebDashboardTelemetry(BuildWebDashboardTelemetryJson());
}


//+------------------------------------------------------------------+
//| DASHBOARD: Large OBJ_LABEL telemetry panel                        |
//+------------------------------------------------------------------+
void UpdateDashboard(bool force=false)
{
    if(!InpShowDashboard)
    {
        Comment("");
        DeleteDashboardObjects();
        return;
    }

    datetime now = TimeCurrent();
    if(!force && g_lastDashboardUpdate > 0 && (now - g_lastDashboardUpdate) < InpDashboardRefreshSeconds)
        return;

    g_lastDashboardUpdate = now;

    int firstCount = 0, hedgeCount = 0, recoveryCount = 0;
    double firstLots = 0.0, hedgeLots = 0.0, recoveryLots = 0.0;
    double buyLots = 0.0, sellLots = 0.0;
    int buyCount = 0, sellCount = 0;
    double floatingProfit = 0.0;
    double worstProfit = 0.0;
    double worstLot = 0.0;
    string worstTicketText = "NONE";
    string worstSide = "NONE";

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsManagedPosition(magic)) continue;

        long type  = PositionGetInteger(POSITION_TYPE);
        double lot = PositionGetDouble(POSITION_VOLUME);
        double profit = PositionGetDouble(POSITION_PROFIT)
                      + PositionGetDouble(POSITION_SWAP)
                      + GetSelectedPositionCommission(posId);

        floatingProfit += profit;

        if(type == POSITION_TYPE_BUY)
        {
            buyLots += lot;
            buyCount++;
        }
        if(type == POSITION_TYPE_SELL)
        {
            sellLots += lot;
            sellCount++;
        }

        if(IsPrimarySourcePosition(magic))
        {
            firstCount++;
            firstLots += lot;
        }
        else if(magic == EXPERT_MAGIC_HEDGE)
        {
            hedgeCount++;
            hedgeLots += lot;
        }
        else if(magic == EXPERT_MAGIC_RECOVERY)
        {
            recoveryCount++;
            recoveryLots += lot;
        }

        if(profit < worstProfit)
        {
            worstProfit = profit;
            worstLot = lot;
            worstSide = (type == POSITION_TYPE_BUY ? "BUY" : "SELL");
            worstTicketText = IntegerToString((int)ticket);
        }
    }

    int currentLevel = GetCurrentRecoveryLevels();
    int nextStep = CalculateDynamicStep(currentLevel);
    double distance = GetDistanceFromLastOrder();
    int direction = GetRecoveryDirection();
    string recoverySide = direction > 0 ? "BUY" : (direction < 0 ? "SELL" : "NONE");
    bool filterOK = IsTrendFilterApproved();
    bool spreadOK = IsSpreadAcceptableSilent();

    double nextPartToClose = 0.0;
    double nextRawLot = 0.0;
    double nextLot = 0.0;
    double partialThreshold = 0.0;

    if(worstLot > 0.0)
    {
        nextPartToClose = worstLot / InpPartToCloseRatio;
        nextRawLot = nextPartToClose * InpVolumeMultiplier * MathPow(InpLotMultiplier, currentLevel);
        nextLot = NormalizeLot(nextRawLot);
        partialThreshold = CalcPartialTPThreshold(NormalizeLot(nextPartToClose));
    }

    double atrPoints = GetATRPoints();
    double filterRSI = GetRecoveryRSIValue();
    int spreadPoints = (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);

    double balance = AccountInfoDouble(ACCOUNT_BALANCE);
    double equity = AccountInfoDouble(ACCOUNT_EQUITY);
    double margin = AccountInfoDouble(ACCOUNT_MARGIN);
    double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
    double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
    double ddMoney = MathMax(balance - equity, 0.0);
    double ddPercent = (balance > 0.0 ? (ddMoney / balance) * 100.0 : 0.0);

    string status = "IDLE";
    if(firstCount + hedgeCount + recoveryCount == 0)
        status = (InpEntryMode == MODE_STANDALONE ? "WAITING PRIMARY ENTRY" : "UTILITY: WAITING TARGET ORDER");
    else if(isLockingExecuted && recoveryCount == 0) status = "HEDGE LOCKED / WAITING RECOVERY";
    else if(recoveryCount > 0) status = "RECOVERY GRID RUNNING";
    else status = "PRIMARY ORDER ACTIVE";

    string permission = "";
    int totalPositions = CountCurrentPositions();

    // v1.06 FIX:
    // If the portfolio is empty, the EA is in Primary Entry mode.
    // Do not display Recovery Grid permission such as distance/step waiting.
    if(totalPositions == 0)
    {
        if(!spreadOK)
            permission = "BLOCKED: SPREAD TOO WIDE";
        else if(InpEntryMode == MODE_STANDALONE)
            permission = "WAIT: BB+RSI SIGNAL";
        else
            permission = "WAIT: TARGET POSITION";
    }
    else
    {
        // Recovery permission is evaluated only when at least one position exists.
        if(currentLevel >= InpMaxRecoveryLevels)
            permission = "BLOCKED: MAX LEVEL";
        else if(!spreadOK)
            permission = "BLOCKED: SPREAD TOO WIDE";
        else if(distance < nextStep)
            permission = "WAIT: DISTANCE NOT ENOUGH";
        else if(!filterOK)
            permission = "WAIT: TREND FILTER";
        else
            permission = "APPROVED: READY TO OPEN";
    }

    string safetyText = "SAFE";
    color safetyColor = clrLime;
    if(marginLevel > 0.0 && marginLevel <= InpEmergencyMarginLevel * 1.5)
    {
        safetyText = "WARNING";
        safetyColor = clrOrangeRed;
    }

    string readinessLabel = "";
    string readinessBar = "";
    double readinessPercent = 0.0;

    if(totalPositions == 0)
    {
        readinessLabel = "Entry Readiness";
        readinessPercent = GetEntryReadinessPercent();
    }
    else
    {
        readinessLabel = "Grid Readiness";
        readinessPercent = GetGridReadinessPercent();
    }

    readinessBar = GetProgressBar(readinessPercent);

    color profitColor = (floatingProfit >= 0.0 ? clrLime : clrTomato);
    color filterColor = (filterOK ? clrLime : clrGold);
    color spreadColor = (spreadOK ? clrLime : clrTomato);
    color permissionColor = (StringFind(permission, "READY") >= 0 ? clrLime : (StringFind(permission, "BLOCKED") >= 0 ? clrTomato : clrGold));
    color readinessColor = (readinessPercent >= 100.0 ? clrLime : (readinessPercent >= 70.0 ? clrGold : clrSilver));

    DeleteDashboardObjects();
    DrawDashboardPanel();

    int row = 0;
    DashboardLine(row, "FULL RECOVERY GRID EA v1.10 UTILITY", clrYellow, InpDashboardTitleFontSize, 0);
    DashboardLine(row, "Mode: " + EntryModeToString(), clrAqua, InpDashboardFontSize, 0);
    DashboardLine(row, "Symbol: " + _Symbol + "   Time: " + TimeToString(now, TIME_DATE|TIME_SECONDS), clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Last: " + g_lastActionMessage, clrSilver, InpDashboardFontSize, 0);
    DashboardSep(row);

    DashboardLine(row, "1. ACCOUNT & SAFETY", clrDeepSkyBlue, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Balance              " + DoubleToString(balance, 2), clrLime, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Equity               " + DoubleToString(equity, 2), clrLime, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Floating             " + DoubleToString(floatingProfit, 2), profitColor, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Drawdown             " + DoubleToString(ddPercent, 2) + "%", (ddPercent > 10.0 ? clrTomato : clrLime), InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Margin Level         " + DoubleToString(marginLevel, 2) + "%", safetyColor, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Emergency Level      " + DoubleToString(InpEmergencyMarginLevel, 2) + "%", clrGold, InpDashboardFontSize, 0);
    DashboardLine(row, "Status               " + safetyText, safetyColor, InpDashboardFontSize + 1, 0);
    DashboardSep(row);

    DashboardLine(row, "2. RECOVERY SYSTEM STATUS", clrGold, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "System Status        " + status, (recoveryCount > 0 ? clrAqua : clrLime), InpDashboardFontSize, 0);
    DashboardLine(row, "Recovery Level       " + IntegerToString(currentLevel) + " / " + IntegerToString(InpMaxRecoveryLevels), clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Recovery Side        " + recoverySide, clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Distance / Step      " + DoubleToString(distance, 0) + " / " + IntegerToString(nextStep) + " pts", clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Trend Filter         " + FilterModeToString(InpFilterMode) + " RSI=" + DoubleToString(filterRSI, 2), filterColor, InpDashboardFontSize, 0);
    DashboardLine(row, "Permission           " + permission, permissionColor, InpDashboardFontSize, 0);
    DashboardLine(row, readinessLabel + "    " + readinessBar, readinessColor, InpDashboardFontSize, 0);
    DashboardLine(row, "Lock Executed        " + (isLockingExecuted ? "YES" : "NO"), (isLockingExecuted ? clrGold : clrLime), InpDashboardFontSize, 0);
    DashboardSep(row);

    DashboardLine(row, "3. POSITION METRICS", clrLime, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Buy Count / Lots     " + IntegerToString(buyCount) + " / " + DoubleToString(buyLots, 2), clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Sell Count / Lots    " + IntegerToString(sellCount) + " / " + DoubleToString(sellLots, 2), clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Net Exposure Lot     " + DoubleToString(buyLots - sellLots, 2), clrAqua, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Main / Hedge / Rec   " + IntegerToString(firstCount) + " / " + IntegerToString(hedgeCount) + " / " + IntegerToString(recoveryCount), clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Basket Profit        " + DoubleToString(floatingProfit, 2), profitColor, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Basket TP Target     " + DoubleToString(InpBasketTPMoney, 2), clrAqua, InpDashboardFontSize + 1, 0);
    DashboardSep(row);

    DashboardLine(row, "4. PARTIAL CLOSE TELEMETRY", clrMagenta, InpDashboardFontSize + 1, 0);
    DashboardLine(row, "Worst Ticket         " + worstTicketText, clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Worst Side           " + worstSide, clrWhite, InpDashboardFontSize, 0);
    DashboardLine(row, "Worst Lot / Loss     " + DoubleToString(worstLot, 2) + " / " + DoubleToString(worstProfit, 2), (worstProfit < 0.0 ? clrTomato : clrLime), InpDashboardFontSize, 0);
    DashboardLine(row, "Part To Close        " + DoubleToString(nextPartToClose, 2), clrLime, InpDashboardFontSize, 0);
    DashboardLine(row, "Next Recovery Lot    " + DoubleToString(nextLot, 2), clrLime, InpDashboardFontSize, 0);
    DashboardLine(row, "Partial Threshold    " + DoubleToString(partialThreshold, 2), clrMagenta, InpDashboardFontSize, 0);
    DashboardSep(row);

    DashboardLine(row, "Spread: " + IntegerToString(spreadPoints) + " / " + IntegerToString(InpMaxSpreadPoints) + " pts"
                       + "   ATR: " + DoubleToString(atrPoints, 0) + " pts"
                       + "   StepMult: " + DoubleToString(InpStepMultiplier, 2), spreadColor, InpDashboardFontSize, 0);

    ChartRedraw(0);
}


//+------------------------------------------------------------------+
//| Dashboard helper: text progress bar                               |
//| Example: [||||||----] 60.0%                                      |
//+------------------------------------------------------------------+
string GetProgressBar(double percent)
{
    if(percent < 0.0)   percent = 0.0;
    if(percent > 100.0) percent = 100.0;

    int totalBars = 10;
    int filledBars = (int)MathRound((percent / 100.0) * totalBars);

    if(filledBars < 0) filledBars = 0;
    if(filledBars > totalBars) filledBars = totalBars;

    string bar = "[";

    for(int i = 0; i < totalBars; i++)
    {
        if(i < filledBars)
            bar += "|";
        else
            bar += "-";
    }

    bar += "] ";
    bar += DoubleToString(percent, 1);
    bar += "%";

    return(bar);
}

//+------------------------------------------------------------------+
//| Dashboard helper: first-entry readiness from M15 RSI              |
//| RSI 50 = 0%, RSI reaches OS/OB = 100%                            |
//+------------------------------------------------------------------+
double GetEntryReadinessPercent()
{
    double rsi[1];

    if(CopyBuffer(hInitialRSI, 0, 1, 1, rsi) <= 0)
        return(0.0);

    double rsiValue = rsi[0];
    double buyReadiness = 0.0;
    double sellReadiness = 0.0;

    if(rsiValue < 50.0)
    {
        double denominator = 50.0 - InpInitialRSI_OS;
        if(denominator > 0.0)
            buyReadiness = ((50.0 - rsiValue) / denominator) * 100.0;
    }

    if(rsiValue > 50.0)
    {
        double denominator = InpInitialRSI_OB - 50.0;
        if(denominator > 0.0)
            sellReadiness = ((rsiValue - 50.0) / denominator) * 100.0;
    }

    double readiness = MathMax(buyReadiness, sellReadiness);

    if(readiness < 0.0)   readiness = 0.0;
    if(readiness > 100.0) readiness = 100.0;

    return(readiness);
}

//+------------------------------------------------------------------+
//| Dashboard helper: recovery-grid readiness from Distance / Step     |
//+------------------------------------------------------------------+
double GetGridReadinessPercent()
{
    int level = GetCurrentRecoveryLevels();
    int nextStep = CalculateDynamicStep(level);

    if(nextStep <= 0)
        return(0.0);

    double distance = GetDistanceFromLastOrder();
    if(distance <= 0.0)
        return(0.0);

    double percent = (distance / (double)nextStep) * 100.0;

    if(percent < 0.0)   percent = 0.0;
    if(percent > 100.0) percent = 100.0;

    return(percent);
}

//+------------------------------------------------------------------+
//| Dashboard object prefix                                           |
//+------------------------------------------------------------------+
string DashboardPrefix()
{
    return("FRG_DASH_");
}

//+------------------------------------------------------------------+
//| Dashboard background panel                                        |
//+------------------------------------------------------------------+
void DrawDashboardPanel()
{
    string name = DashboardPrefix() + "PANEL";

    ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
    ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
    ObjectSetInteger(0, name, OBJPROP_XDISTANCE, InpDashboardX - 6);
    ObjectSetInteger(0, name, OBJPROP_YDISTANCE, InpDashboardY - 8);
    ObjectSetInteger(0, name, OBJPROP_XSIZE, InpDashboardPanelWidth);
    ObjectSetInteger(0, name, OBJPROP_YSIZE, InpDashboardPanelHeight);
    ObjectSetInteger(0, name, OBJPROP_BGCOLOR, clrBlack);
    ObjectSetInteger(0, name, OBJPROP_COLOR, clrDimGray);
    ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
    ObjectSetInteger(0, name, OBJPROP_BACK, false);
    ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
    ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
}

//+------------------------------------------------------------------+
//| Dashboard single line                                             |
//+------------------------------------------------------------------+
void DashboardLine(int &row, string text, color clr, int fontSize, int xOffset)
{
    string name = DashboardPrefix() + "L" + IntegerToString(row);

    ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
    ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
    ObjectSetInteger(0, name, OBJPROP_XDISTANCE, InpDashboardX + xOffset);
    ObjectSetInteger(0, name, OBJPROP_YDISTANCE, InpDashboardY + row * InpDashboardLineHeight);
    ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
    ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
    ObjectSetString(0, name, OBJPROP_FONT, "Arial Bold");
    ObjectSetString(0, name, OBJPROP_TEXT, text);
    ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
    ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
    ObjectSetInteger(0, name, OBJPROP_BACK, false);

    row++;
}

//+------------------------------------------------------------------+
//| Dashboard separator                                               |
//+------------------------------------------------------------------+
void DashboardSep(int &row)
{
    DashboardLine(row, "------------------------------------------------", clrDimGray, InpDashboardFontSize, 0);
}

//+------------------------------------------------------------------+
//| Delete dashboard objects                                          |
//+------------------------------------------------------------------+
void DeleteDashboardObjects()
{
    string prefix = DashboardPrefix();

    for(int i = ObjectsTotal(0, -1, -1) - 1; i >= 0; i--)
    {
        string name = ObjectName(0, i, -1, -1);
        if(StringFind(name, prefix) == 0)
            ObjectDelete(0, name);
    }
}

//+------------------------------------------------------------------+
//| Dashboard helper: spread check without log spam                   |
//+------------------------------------------------------------------+
bool IsSpreadAcceptableSilent()
{
    int spreadPoints = (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
    return(spreadPoints <= InpMaxSpreadPoints);
}

//+------------------------------------------------------------------+
//| Dashboard helper: ATR in points                                   |
//+------------------------------------------------------------------+
double GetATRPoints()
{
    double atr[1];
    if(CopyBuffer(hATR, 0, 1, 1, atr) > 0 && atr[0] > 0.0)
        return(atr[0] / _Point);
    return(0.0);
}

//+------------------------------------------------------------------+
//| Dashboard helper: recovery RSI                                    |
//+------------------------------------------------------------------+
double GetRecoveryRSIValue()
{
    double rsi[1];
    if(CopyBuffer(hRecoveryRSI, 0, 1, 1, rsi) > 0)
        return(rsi[0]);
    return(0.0);
}

//+------------------------------------------------------------------+
//| Dashboard helper: filter mode text                                |
//+------------------------------------------------------------------+
string FilterModeToString(ENUM_FILTER_MODE mode)
{
    if(mode == FILTER_OFF) return("OFF");
    if(mode == FILTER_CANDLE) return("CANDLE");
    if(mode == FILTER_RSI) return("RSI");
    return("UNKNOWN");
}

//+------------------------------------------------------------------+
//| UTILITY FUNCTIONS                                                |
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| Utility Mode Position Filters                                    |
//+------------------------------------------------------------------+
bool IsPrimarySourcePosition(long magic)
{
    // Positions that are treated as the original/main order to be rescued.
    if(InpEntryMode == MODE_STANDALONE)
        return(magic == EXPERT_MAGIC_FIRST);

    if(InpEntryMode == MODE_UTILITY_MANUAL)
        return(magic == 0);

    if(InpEntryMode == MODE_UTILITY_AUTO)
        return(magic == InpTargetMagicNumber);

    return(false);
}

bool IsInternalRecoveryPosition(long magic)
{
    return(magic == EXPERT_MAGIC_HEDGE || magic == EXPERT_MAGIC_RECOVERY);
}

bool IsManagedPosition(long magic)
{
    // Managed positions = target/main positions + this EA's hedge/recovery positions.
    if(IsPrimarySourcePosition(magic)) return(true);
    if(IsInternalRecoveryPosition(magic)) return(true);
    return(false);
}

string EntryModeToString()
{
    if(InpEntryMode == MODE_STANDALONE)     return("STANDALONE");
    if(InpEntryMode == MODE_UTILITY_MANUAL) return("UTILITY MANUAL | Magic 0");
    if(InpEntryMode == MODE_UTILITY_AUTO)   return("UTILITY AUTO | TargetMagic=" + IntegerToString(InpTargetMagicNumber));
    return("UNKNOWN");
}

int CountPrimarySourcePositions()
{
    int count = 0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsPrimarySourcePosition(magic)) continue;

        count++;
    }

    return(count);
}

int CountInternalRecoveryPositions()
{
    int count = 0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsInternalRecoveryPosition(magic)) continue;

        count++;
    }

    return(count);
}

int CountCurrentPositions()
{
    int count = 0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsManagedPosition(magic)) continue;

        count++;
    }

    return(count);
}

int GetCurrentRecoveryLevels()
{
    int count = 0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        // BUG-M1: นับเฉพาะไม้ Recovery ด้วย Magic Number ไม่พึ่งพา comment
        if(PositionGetInteger(POSITION_MAGIC) != EXPERT_MAGIC_RECOVERY) continue;

        count++;
    }

    return(count);
}

double GetTotalBasketProfit()
{
    double total = 0.0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsManagedPosition(magic)) continue;

        total += PositionGetDouble(POSITION_PROFIT);
        total += PositionGetDouble(POSITION_SWAP);
        total += GetSelectedPositionCommission(posId);
    }

    return(total);
}

bool IsFirstOrderInDrawdown()
{
    // ถ้า InpHedgeTriggerPoints > 0 ใช้ค่านั้นโดยตรง
    // ถ้าเป็น 0 ใช้ dynamic step level 0 เหมือนเดิม (backward compatible)
    int step = (InpHedgeTriggerPoints > 0)
               ? InpHedgeTriggerPoints
               : CalculateDynamicStep(0);

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsPrimarySourcePosition(magic)) continue;

        long   type      = PositionGetInteger(POSITION_TYPE);
        double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
        double bid       = SymbolInfoDouble(_Symbol, SYMBOL_BID);
        double ask       = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

        if(type == POSITION_TYPE_BUY  && ((openPrice - bid) / _Point) >= step)
            return(true);
        if(type == POSITION_TYPE_SELL && ((ask - openPrice) / _Point) >= step)
            return(true);
    }

    return(false);
}

double GetDistanceFromLastOrder()
{
    datetime lastTime = 0;
    ulong lastTicket = 0;
    double lastPrice = 0.0;
    long lastType = -1;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);

        // BUG-M2: ใช้เฉพาะไม้ Recovery หรือไม้แรกเป็น reference point
        // ไม่เลือก Hedge เพราะ Hedge เป็นไม้ล็อกพอร์ต ไม่ใช่จุดอ้างอิงการถ่าง Grid
        if(magic != EXPERT_MAGIC_RECOVERY && !IsPrimarySourcePosition(magic)) continue;

        datetime posTime = (datetime)PositionGetInteger(POSITION_TIME);
        if(posTime > lastTime || (posTime == lastTime && ticket > lastTicket))
        {
            lastTime = posTime;
            lastTicket = ticket;
            lastPrice = PositionGetDouble(POSITION_PRICE_OPEN);
            lastType = PositionGetInteger(POSITION_TYPE);
        }
    }

    if(lastPrice <= 0.0 || lastType < 0) return(0.0);

    double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
    double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

    // BUY: adverse move = ราคาลงต่ำกว่า entry -> lastPrice - bid > 0
    // SELL: adverse move = ราคาขึ้นสูงกว่า entry -> ask - lastPrice > 0
    // คืนค่าบวก = ยิ่งลึก, ค่าลบ = ราคากลับทิศ (กำไรแล้ว)
    if(lastType == POSITION_TYPE_BUY)
        return((lastPrice - bid) / _Point);

    if(lastType == POSITION_TYPE_SELL)
        return((ask - lastPrice) / _Point);

    return(0.0);
}

void CloseAllPositions()
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsManagedPosition(magic)) continue;

        bool closed = false;
        for(int attempt = 1; attempt <= 3 && !closed; attempt++)
        {
            closed = trade.PositionClose(ticket);
            if(!closed)
                Print("CloseAllPositions: Attempt ", attempt, " failed for ticket=", ticket,
                      " Retcode=", trade.ResultRetcode());
            else
                Print("CloseAllPositions: Closed ticket=", ticket, " on attempt ", attempt);
        }
    }
}

void CloseInternalRecoveryPositions()
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;

        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsInternalRecoveryPosition(magic)) continue;

        bool closed = false;
        for(int attempt = 1; attempt <= 3 && !closed; attempt++)
        {
            ResetLastError();
            closed = trade.PositionClose(ticket);
            if(!closed)
                Print("CloseInternalRecoveryPositions: Attempt ", attempt,
                      " failed for ticket=", ticket,
                      " magic=", magic,
                      " Retcode=", trade.ResultRetcode(),
                      " Error=", GetLastError());
            else
                Print("CloseInternalRecoveryPositions: Closed ticket=", ticket,
                      " magic=", magic,
                      " on attempt ", attempt);
        }
    }
}

void CloseAllAveragingOrders()
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        if(PositionGetInteger(POSITION_MAGIC) != EXPERT_MAGIC_RECOVERY) continue;

        bool closed = false;
        for(int attempt = 1; attempt <= 3 && !closed; attempt++)
        {
            ResetLastError();
            closed = trade.PositionClose(ticket);
            if(!closed)
                Print("[FullRecovery] CloseAllAveragingOrders: Attempt ", attempt,
                      " failed ticket=", ticket,
                      " Retcode=", trade.ResultRetcode(),
                      " Error=", GetLastError());
            else
                Print("[FullRecovery] CloseAllAveragingOrders: Closed ticket=", ticket,
                      " on attempt ", attempt);
            if(!closed && attempt < 3) Sleep(150);
        }
    }
}

//+------------------------------------------------------------------+
//| Close hedge lock orders                                          |
//+------------------------------------------------------------------+
void CloseHedgeOrders()
{
    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        if(PositionGetInteger(POSITION_MAGIC) != EXPERT_MAGIC_HEDGE) continue;

        bool closed = false;
        for(int attempt = 1; attempt <= 3 && !closed; attempt++)
        {
            ResetLastError();
            closed = trade.PositionClose(ticket);
            if(!closed)
                Print("[FullRecovery] CloseHedgeOrders: Attempt ", attempt,
                      " failed ticket=", ticket,
                      " Retcode=", trade.ResultRetcode(),
                      " Error=", GetLastError());
            else
                Print("[FullRecovery] CloseHedgeOrders: Closed ticket=", ticket,
                      " on attempt ", attempt);
            if(!closed && attempt < 3) Sleep(150);
        }
    }
}

//+------------------------------------------------------------------+
//| Partial TP threshold in account currency                         |
//+------------------------------------------------------------------+
double CalcPartialTPThreshold(double partLot)
{
    double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
    double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);

    if(partLot <= 0.0 || tickValue <= 0.0 || tickSize <= 0.0)
        return(InpBasketTPMoney);

    // แปลง Points เป็นมูลค่าเงินตาม lot ที่กำลังจะ partial close
    double valuePerPoint = (tickValue / tickSize) * _Point * partLot;
    double threshold = InpTPPointsPartial * valuePerPoint;

    if(threshold <= 0.0)
        threshold = InpBasketTPMoney;

    return(threshold);
}

//+------------------------------------------------------------------+
//| Spread guard                                                     |
//+------------------------------------------------------------------+
bool IsSpreadAcceptable()
{
    int spreadPoints = (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);

    if(spreadPoints > InpMaxSpreadPoints)
    {
        Print("Spread too wide: ", spreadPoints,
              " points > MaxAllowed=", InpMaxSpreadPoints,
              ". Skipping order execution.");
        return(false);
    }

    return(true);
}

int GetRecoveryDirection()
{
    ulong worstTicket = 0;
    double worstProfit = 0.0;
    long worstType = -1;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsPrimarySourcePosition(magic)) continue;

        double profit = PositionGetDouble(POSITION_PROFIT)
                      + PositionGetDouble(POSITION_SWAP)
                      + GetSelectedPositionCommission(posId);

        if(profit < worstProfit)
        {
            worstProfit = profit;
            worstTicket = ticket;
            worstType = PositionGetInteger(POSITION_TYPE);
        }
    }

    if(worstTicket == 0) return(0);

    if(worstType == POSITION_TYPE_BUY) return(1);
    if(worstType == POSITION_TYPE_SELL) return(-1);

    return(0);
}

double GetLargestLossLot()
{
    double worstProfit = 0.0;
    double worstLot = 0.0;

    for(int i = PositionsTotal() - 1; i >= 0; i--)
    {
        ulong ticket = PositionGetTicket(i);
        if(ticket == 0) continue;
        if(!PositionSelectByTicket(ticket)) continue;
        ulong posId = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
        if(!SymbolMatches(PositionGetString(POSITION_SYMBOL), _Symbol)) continue;
        long magic = PositionGetInteger(POSITION_MAGIC);
        if(!IsPrimarySourcePosition(magic)) continue;

        double profit = PositionGetDouble(POSITION_PROFIT)
                      + PositionGetDouble(POSITION_SWAP)
                      + GetSelectedPositionCommission(posId);

        if(profit < worstProfit)
        {
            worstProfit = profit;
            worstLot = PositionGetDouble(POSITION_VOLUME);
        }
    }

    return(worstLot);
}
//+------------------------------------------------------------------+
