# Full Recovery Grid EA v1.10 Stability Pack

README สำหรับ `Full_Recovery_Grid_System_v1_08_UtilityMode.mq5`  
เวอร์ชันใน EA: `#property version "1.10"`

## ภาพรวม

Full Recovery Grid EA เป็น EA สำหรับจัดการพอร์ตเมื่อ position หลักติดลบ โดยระบบจะ:

- เปิดไม้แรกเองได้ในโหมด Standalone ด้วยสัญญาณ Bollinger Bands + RSI
- ทำงานเป็น Utility เพื่อช่วยแก้ position จากมือหรือ EA ตัวอื่นได้
- เปิด hedge เพื่อล็อก exposure เมื่อ position หลักติดลบถึงระดับที่กำหนด
- เปิด recovery grid ตามระยะ dynamic step จาก ATR
- ใช้กำไรจาก recovery มาช่วย partial close position ที่ขาดทุนหนักที่สุด
- ปิด basket ทั้งหมดเมื่อถึงกำไรรวมตามเป้า
- ส่ง telemetry ไปยัง Spider Control Center Web Dashboard

> คำเตือน: EA นี้เป็นระบบ recovery/grid/hedge มีความเสี่ยงสูง ต้องทดสอบใน Strategy Tester และ demo forward test ก่อนใช้เงินจริง

## ไฟล์หลัก

- Source EA: `C:\Spider AW\Full_Recovery_Grid_System_v1_08_UtilityMode.mq5`
- Compiled EA: `C:\Spider AW\Full_Recovery_Grid_System_v1_08_UtilityMode.ex5`
- Web UI source: `C:\Spider Se_mi_auto\set\spider_control_center_web_ui.tsx`
- Web server: `C:\Spider Se_mi_auto\set\server.js`
- Web URL local: `http://127.0.0.1:8787`

## โหมดการทำงาน

### MODE_STANDALONE

EA เปิดไม้แรกเองจากเงื่อนไข:

- Timeframe signal: M15
- Bollinger Bands
- RSI closed bar
- Spread ต้องไม่เกิน `InpMaxSpreadPoints`

เหมาะกับการให้ EA ทำงานครบวงจรเอง

### MODE_UTILITY_MANUAL

EA ไม่เปิดไม้แรกเอง แต่จะช่วยจัดการ position เทรดมือ:

- Target magic = `0`
- ใช้ position มือเป็น primary/source position
- EA เปิด hedge/recovery ด้วย magic ของระบบเอง

เหมาะกับการใช้ EA เป็นตัวช่วยแก้พอร์ตจาก manual trade

### MODE_UTILITY_AUTO

EA ไม่เปิดไม้แรกเอง แต่จะช่วยจัดการ position จาก EA ตัวอื่น:

- Target magic = `InpTargetMagicNumber`
- ใช้ position ที่มี magic ตรงกับ target เป็น primary/source position

เหมาะกับการใช้ Full Recovery เป็น recovery module แยกจาก EA หลัก

## Magic Numbers

EA แยก magic ตามหน้าที่:

- `EXPERT_MAGIC_FIRST = 888000`
- `EXPERT_MAGIC_HEDGE = 888500`
- `EXPERT_MAGIC_RECOVERY = 888999`

ใน Utility modes:

- Manual source ใช้ magic `0`
- Auto source ใช้ `InpTargetMagicNumber`

## Flow การทำงานหลัก

1. EA ตรวจ margin level และ basket TP ก่อนทุกอย่าง
2. ถ้าไม่มี position:
   - Standalone: รอสัญญาณเปิดไม้แรก
   - Utility: รอ target position
3. ถ้า primary/source position ติดลบถึง hedge trigger:
   - เปิด hedge ฝั่งตรงข้ามตาม net exposure
   - ตั้ง `isLockingExecuted = true`
4. ถ้าระยะจาก order ล่าสุดถึง dynamic step และ trend filter ผ่าน:
   - เปิด recovery order
5. ถ้า recovery มีกำไรพอชดเชย partial loss:
   - partial close position ที่ขาดทุนหนักที่สุดก่อน
   - เมื่อ partial สำเร็จจึงปิด recovery และ hedge
6. ถ้า basket profit ถึงเป้า:
   - ปิด managed positions ทั้งหมด

## Input สำคัญ

### Entry & Utility Mode

- `InpEntryMode`: เลือก Standalone / Utility Manual / Utility Auto
- `InpTargetMagicNumber`: magic ของ EA เป้าหมายใน Utility Auto
- `InpFirstLotSize`: lot ไม้แรก
- `InpInitialTPPoints`: TP ไม้แรกเป็น points ตั้งจาก fill price จริง

### Recovery Grid Matrix

- `InpPartToCloseRatio`: ตัวหารสำหรับ lot ที่จะ partial close
- `InpVolumeMultiplier`: ตัวคูณ lot recovery ไม้แรก
- `InpLotMultiplier`: ตัวคูณ lot recovery ตาม level
- `InpTPPointsPartial`: threshold สำหรับ partial close

### Dynamic Step

- `InpATRTimeframe`: timeframe สำหรับ ATR
- `InpATRLength`: period ATR
- `InpATRDivider`: ตัวหาร ATR เพื่อหา base step
- `InpStepMultiplier`: ตัวคูณขยาย step ตาม recovery level

### Trend Filter

- `InpFilterMode`: OFF / CANDLE / RSI
- `InpFilterTimeframe`: timeframe ของ filter
- `InpRecoveryRSI_OS`: RSI oversold สำหรับฝั่ง buy recovery
- `InpRecoveryRSI_OB`: RSI overbought สำหรับฝั่ง sell recovery

### Safety

- `InpMaxRecoveryLevels`: จำนวน recovery สูงสุด
- `InpHedgeTriggerPoints`: ระยะติดลบก่อน hedge ถ้าเป็น `0` จะใช้ ATR step level 0
- `InpMaxLevelAct`: Freeze grid หรือ hard cut all
- `InpEmergencyMarginLevel`: margin level ต่ำกว่านี้จะ emergency close
- `InpBasketTPMoney`: กำไรรวมของ basket เพื่อปิด managed positions
- `InpMaxSpreadPoints`: spread สูงสุดที่อนุญาตให้ส่ง order

### Web Dashboard

- `WebDashboard_Enable`: เปิด/ปิดการส่ง telemetry
- `WebDashboard_Url`: ค่า default `http://127.0.0.1:8787/api/telemetry`
- `WebDashboard_Token`: token สำหรับ dashboard server
- `WebDashboard_IntervalSec`: ความถี่ส่งข้อมูล

## Web Dashboard

EA ส่งข้อมูลไปยัง Spider Control Center ผ่าน `WebRequest()` โดย payload มี:

- สถานะ recovery
- basket profit
- buy/sell count และ lots
- margin/drawdown
- distance/step
- last action
- account summary
- terminal positions table

ตาราง `Terminal Positions` บนเว็บแสดงข้อมูลเหมือนด้านล่างของ MT5:

- Symbol
- Ticket
- Type
- Lot
- Open price
- Current price
- Profit
- Magic
- Comment

### การเปิดใช้งาน WebRequest ใน MT5

ใน MT5 ไปที่:

`Tools > Options > Expert Advisors`

เพิ่ม URL นี้ในรายการ allowed WebRequest:

```text
http://127.0.0.1:8787
```

จากนั้นเปิด server:

```powershell
cd "C:\Spider Se_mi_auto\set"
npm run start
```

เปิดหน้าเว็บ:

```text
http://127.0.0.1:8787
```

## การติดตั้งใน MT5

1. เปิด MetaTrader 5
2. เปิด MetaEditor
3. วางหรือเปิดไฟล์ `.mq5`
4. Compile ให้ได้ `0 errors, 0 warnings`
5. Attach EA กับ chart symbol ที่ต้องการ เช่น XAUUSD M15
6. เปิด Algo Trading
7. ตั้งค่า input ตาม account และ risk ที่รับได้

## การทดสอบที่แนะนำ

### Smoke Test

- Symbol: XAUUSD หรือ EURUSD
- Timeframe: M15
- Model: Every tick based on real ticks
- Period: 3 เดือนล่าสุด
- เป้าหมาย: ตรวจว่าเปิด hedge, recovery, partial close, basket close ได้ครบ

### Stability Test

- Period: 2023-01-01 ถึง 2025-12-31
- ทดสอบช่วง trend, sideway, volatility สูง
- ตรวจ max drawdown และ margin level

### Forward Demo

- รัน demo อย่างน้อย 2-4 สัปดาห์
- ใช้ broker/symbol suffix เดียวกับบัญชีจริง
- ตรวจ slippage, spread, execution, swap, commission

## Checklist ก่อนใช้เงินจริง

- Compile ผ่าน `0 errors, 0 warnings`
- WebRequest URL ถูก allow แล้ว
- Magic number ไม่ชนกับ EA อื่น
- Lot และ multiplier เหมาะกับ balance
- Max recovery levels ไม่สูงเกิน margin
- Emergency margin level ตั้งตาม stop-out ของ broker
- ทดสอบ set file กับ symbol จริงของ broker แล้ว
- ทดลองปิด/เปิด EA ใหม่ระหว่างมี hedge เพื่อเช็ก restore lock state

## v1.10 Stability Pack Highlights

- ปิด recovery/hedge หลัง partial close สำเร็จเท่านั้น
- Restore `isLockingExecuted` จาก hedge position จริงตอน `OnInit`
- ลบ `PositionModify` ที่ไม่จำเป็นใน locking scan
- เพิ่ม lot hard cap จาก max volume และ free margin
- ใช้ signed distance สำหรับ grid step
- เพิ่ม retry loop ใน close functions
- แก้ commission ให้ใช้ position identifier ที่ชัดเจน
- เพิ่ม `InpHedgeTriggerPoints`
- ใช้ fill price จริงตั้ง TP ไม้แรก
- ส่ง terminal positions ไปแสดงบน web dashboard

## ข้อควรระวัง

- Grid/recovery สามารถเพิ่ม exposure ได้เร็วเมื่อราคาไปทางเดียวแรง
- Lot multiplier สูงทำให้ margin ถูกใช้เร็วมาก
- XAUUSD ต้องระวังช่วงข่าวและ spread กว้าง
- Utility mode ควรตั้ง target magic ให้ถูก ไม่อย่างนั้น EA อาจไม่เห็น position เป้าหมาย
- ห้ามใช้ set เดียวกันกับทุกบัญชีโดยไม่ปรับตาม leverage, contract size, spread และ stop-out

