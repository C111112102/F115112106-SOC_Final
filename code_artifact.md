# Zynq-7020 期末專案：智慧停車場車牌辨識與雲端資料表同步系統

## 1. 專案簡介與設計目標 (Project Overview)

本專案基於 **Xilinx Zynq-7020 SoC** 平台進行軟硬體協同設計（Hardware/Software Co-design），實作一套即時「智慧停車場車牌辨識與雲端資料表同步系統」。系統透過 **PL 端（FPGA）** 硬體加速器執行高速影像前處理與車牌邊界定位，並藉由硬體中斷（IRQ）通知 **PS 端（ARM Cortex-A9 Embedded Linux）** 進行車牌字元辨識（OCR），最終透過有線網路（Ethernet）即時將車牌號碼、進場時間與狀態寫入雲端 **Google Sheets 網路資料表**，並控制開發板 LED 模擬停車場柵欄機放行。

### 系統核心架構 (System Architecture)

```text
【攝影機 / 測試影像】 ──> 【Zynq-7020 PL 端 (FPGA 硬體加速)】 ──(AXI DMA)──> 【DDR3 記憶體】
                              │                                                │
                              ├── 1. RGB2Gray 灰階化 & Sobel 垂直邊緣偵測        │ (Linux Driver .ko)
                              ├── 2. 二值化與投影法車牌定位 (Bounding Box)      ▼
                              ├── 3. 地感線圈觸發 IRQ_F2P[0] (SPI #61) ───> 【Zynq-7020 PS 端 (ARM Linux)】
                              │                                            ├── 1. 接收硬體中斷並讀取車牌 ROI
                              ├── AXI4-Lite Slave (0x43C0_0000) <──(控制)──┼── 2. 執行車牌字元辨識 (OCR)
                              └── slv_reg0 控制 LED 模擬柵欄機開閘          └── 3. 透過 Ethernet (HTTP POST)
                                                                                     │
                                                                                     ▼
                                                                           【Google Sheets 網路資料表】
```

---

## 2. 工程需求規格書 (System Requirements Specification)

### 2.1 功能需求 (Functional Requirements)
* **FR-01 車輛進場感測觸發**：利用開發板實體開關/按鈕（如 `SW7` / `S5`）模擬停車場入口紅外線與地感線圈；當車輛進入感測區時，PL 端拉高 `irq_out` 觸發硬體中斷。
* **FR-02 車牌影像前處理與定位**：PL 端即時完成 `RGB 轉灰階`、`Sobel 垂直邊緣偵測` 與 `水平/垂直投影統計`，框選出車牌邊界座標 `(X_min, X_max, Y_min, Y_max)` 並寫入 AXI 暫存器。
* **FR-03 車牌字元辨識 (OCR)**：PS 端 Linux 應用程式收到中斷通知後，從 DDR3 讀取車牌 ROI 區域影像，完成字元分割與比對，輸出標準車牌字串（例如 `ABC-1234`）。
* **FR-04 雲端網路資料表同步**：辨識完成後，PS 端透過有線網路（`eth0`）發送 HTTPS POST 請求至 Google Apps Script Webhook，將「進場時間、車牌號碼、進出場狀態、辨識耗時」自動寫入 Google 試算表。
* **FR-05 停車場柵欄機連動控制**：確認雲端資料寫入成功後，PS 端透過 Linux 驅動程式寫入 `slv_reg0`（Offset `0x00`），點亮開發板 8 顆 LED（腳位 `T22`~`U14`）模擬柵欄機開啟放行。

### 2.2 效能需求 (Performance Requirements)
* **PR-01 端到端辨識延遲 (Latency)**：從車輛觸發地感線圈中斷至完成 OCR 並送出網路封包的總延遲需 **$< 500\text{ ms}$**。
* **PR-02 車牌辨識準確率 (Accuracy)**：在標準光照與正向拍攝條件下，台灣車牌英數字元辨識準確率需 **$\ge 90\%$**。
* **PR-03 雲端寫入成功率**：在網路連線正常情況下，HTTP POST 資料表寫入成功率需達 **$100\%$**（具備重試機制）。

### 2.3 介面需求 (Interface Requirements)
* **IR-01 PL-PS 匯流排介面**：控制與座標狀態採用 **AXI4-Lite Slave**（Base Address: `0x43C0_0000`）；影像資料串流採用 **AXI4-Stream + AXI DMA** 寫入 DDR3。
* **IR-02 硬體中斷介面**：PL 端觸發訊號連接至 PS 端 `IRQ_F2P[0:0]`，對應 GIC 中斷控制器 **SPI ID #61**。
* **IR-03 Linux 驅動介面**：核心模組（`parking_drv.ko`）註冊字元裝置節點 `/dev/parking_ip`，提供 `open()`、`read()`、`write()` 與 `ioctl()` 系統呼叫介面。
* **IR-04 外部網路與腳位介面**：對外網路採用 Zynq PS 端 **RJ45 Gigabit Ethernet (`eth0`)**；PL 端實體 LED 與開關腳位遵循 `pin_constraints.xdc`（LVCMOS33）。

---

## 3. 硬體架構與暫存器規劃 (Hardware & Register Map)

本專案之 Custom IP（`parking_accel_v1_0`）採用雙層階層化設計，並沿用已驗證之手動中斷清除（Handshake Clear）機制：

| 暫存器 / 腳位 | 位址偏移量 (Offset) | 讀/寫權限 | 功能與邏輯說明 |
| :--- | :--- | :--- | :--- |
| `slv_reg0[7:0]` / `leds_8bits` | `0x00` | 讀 / 寫 (R/W) | **柵欄機控制暫存器**：CPU 寫入燈號樣式驅動 8 顆實體 LED 模擬開閘放行。 |
| `slv_reg1[7:0]` / `sws_8bits` | `0x04` | 唯讀 (R) | **入口感測器狀態**：讀取經兩級同步器後的實體開關狀態（`SW7` 模擬地感線圈）。 |
| `slv_reg2[0]` | `0x08` | 唯寫 (W) | **中斷清除暫存器**：CPU 寫入 `0x01` 產生清除脈衝，將 `irq_out` 降回 `0`。 |
| `slv_reg3[31:0]` | `0x0C` | 唯讀 (R) | **車牌 X 軸邊界暫存器**：`[15:0]` 為 `X_min`，`[31:16]` 為 `X_max`。 |
| `slv_reg4[31:0]` | `0x10` | 唯讀 (R) | **車牌 Y 軸邊界暫存器**：`[15:0]` 為 `Y_min`，`[31:16]` 為 `Y_max`。 |

### 實體腳位約束 (`pin_constraints.xdc`)
```tcl
# 8-bits LED 輸出腳位 (模擬停車場柵欄機狀態燈)
set_property IOSTANDARD LVCMOS33 [get_ports {leds_8bits[*]}]
set_property PACKAGE_PIN T22 [get_ports {leds_8bits[0]}]
set_property PACKAGE_PIN T21 [get_ports {leds_8bits[1]}]
set_property PACKAGE_PIN U22 [get_ports {leds_8bits[2]}]
set_property PACKAGE_PIN U21 [get_ports {leds_8bits[3]}]
set_property PACKAGE_PIN V22 [get_ports {leds_8bits[4]}]
set_property PACKAGE_PIN W22 [get_ports {leds_8bits[5]}]
set_property PACKAGE_PIN U19 [get_ports {leds_8bits[6]}]
set_property PACKAGE_PIN U14 [get_ports {leds_8bits[7]}]

# 8-bits 開關輸入腳位 (SW7 模擬停車場入口地感線圈)
set_property IOSTANDARD LVCMOS33 [get_ports {sws_8bits[*]}]
set_property PACKAGE_PIN F22 [get_ports {sws_8bits[0]}]
set_property PACKAGE_PIN G22 [get_ports {sws_8bits[1]}]
set_property PACKAGE_PIN H22 [get_ports {sws_8bits[2]}]
set_property PACKAGE_PIN F21 [get_ports {sws_8bits[3]}]
set_property PACKAGE_PIN H19 [get_ports {sws_8bits[4]}]
set_property PACKAGE_PIN H18 [get_ports {sws_8bits[5]}]
set_property PACKAGE_PIN H17 [get_ports {sws_8bits[6]}]
set_property PACKAGE_PIN M15 [get_ports {sws_8bits[7]}]
```

---

## 4. 軟體架構與雲端資料表串接 (Software & Cloud Integration)

### 4.1 軟硬體執行流程
1. **系統啟動與動態載入**：透過 SD 卡開機進入 Embedded Linux（`BOOT.BIN` + `image.ub`），使用 FPGA Manager 載入位元流，並透過 `insmod parking_drv.ko` 掛載驅動程式建立 `/dev/parking_ip`。
2. **觸發與辨識**：撥動 `SW7` 觸發中斷 $\rightarrow$ Linux 應用程式讀取 `0x0C` 與 `0x10` 取得車牌座標 $\rightarrow$ 裁切 DDR3 影像執行 OCR 辨識出車牌字串。
3. **HTTP POST 上傳雲端**：應用程式透過網路介面（`eth0`）呼叫 `curl` 或 HTTP Client 傳送 JSON 封包至 Google Sheets。

### 4.2 Google Sheets 雲端接收端 (`Code.gs`)
在 Google 試算表建立欄位 `時間戳記 | 車牌號碼 | 進出場狀態 | 辨識耗時(ms)`，並透過 Apps Script 部署為網頁應用程式（Web App）：
```javascript
function doPost(e) {
  var sheet = SpreadsheetApp.getActiveSpreadsheet().getActiveSheet();
  var data = JSON.parse(e.postData.contents);
  
  sheet.appendRow([
    new Date(),
    data.plate_number,
    data.status,
    data.latency_ms
  ]);
  
  return ContentService.createTextOutput(
    JSON.stringify({ "result": "success", "plate": data.plate_number })
  ).setMimeType(ContentService.MimeType.JSON);
}
```

### 4.3 Zynq Linux 端測試上傳指令範例
```bash
# 1. 取得 DHCP 網路位址並確認外網連通
udhcpc -i eth0
ping -c 3 8.8.8.8

# 2. 透過 HTTP POST 將辨識結果寫入 Google 試算表
curl -L -X POST "https://script.google.com/macros/s/YOUR_SCRIPT_ID/exec" \
     -H "Content-Type: application/json" \
     -d '{"plate_number":"ABC-1234","status":"ENTRY","latency_ms":142}'
```

---

## 5. 專案檔案結構 (Repository Structure)

```text
├── README.md                       # 專案完整技術規格與設計報告
├── rtl/
│   ├── parking_accel_v1_0.v        # Custom IP 頂層包裝模組 (Top Wrapper)
│   ├── parking_accel_S00_AXI.v     # AXI4-Lite 暫存器解碼、邊界座標輸出與中斷控制
│   └── plate_edge_proj.v           # RGB2Gray、Sobel 垂直邊緣與投影定位管線
├── constraints/
│   └── pin_constraints.xdc         # Zynq-7020 LED 與 SW 實體腳位約束檔
├── driver/
│   ├── parking_drv.c               # Linux 字元裝置驅動程式 (IRQ #61 與 /dev/parking_ip)
│   └── Makefile                    # Kernel Module 交叉編譯設定檔
├── app/
│   ├── parking_ocr_upload.py       # 車牌字元辨識 (OCR) 與 Google Sheets HTTP 上傳程式
│   └── golden_model.py             # Python 演算法驗證基準模型
└── cloud/
    └── apps_script_doPost.gs       # Google Sheets 雲端資料表 Webhook 接收腳本
```

---

## 6. 驗證與測試計畫 (Verification: Expected vs. Measured)

| 測試項目 | 測試方法與輸入條件 | 預期結果 (Expected) | 實際量測 (Measured) | 狀態 |
| :--- | :--- | :--- | :--- | :--- |
| **硬體中斷與柵欄連動** | 撥動 `SW7` 觸發 `IRQ_F2P[0]` | 驅動程式收到 SPI #61 中斷並點亮 LED | [待填入] | [待測] |
| **PL 車牌座標定位** | 輸入 $640 \times 480$ 測試車牌影像 | 暫存器 `0x0C`/`0x10` 輸出正確 Bounding Box | [待填入] | [待測] |
| **PS 端 OCR 辨識準確率** | 測試 20 張不同角度/光照台灣車牌 | 字元辨識準確率 $\ge 90\%$，延遲 $< 500\text{ ms}$ | [待填入] | [待測] |
| **網路資料表即時同步** | 完成辨識後透過 `eth0` 發送 POST | Google Sheets 1 秒內自動新增對應車牌紀錄 | [待填入] | [待測] |

---

## 7. 效能、功耗與面積評估 (Bonus: PPA & Memory Access Analysis)

### 7.1 硬體資源與功耗 (Vivado Implementation Report)
* **Slice LUTs**：`[待填入]` / 53,200 (`[xx]%`)
* **Slice Registers (FF)**：`[待填入]` / 106,400 (`[xx]%`)
* **Block RAM Tile**：`[待填入]` / 140 (`[xx]%`)
* **Total On-Chip Power**：`[待填入]` W

### 7.2 軟硬體效能對比 (Performance & Memory Access)
| 評估指標 | 純 ARM 軟體處理 (PS Only) | 本專案軟硬體協同設計 (PS + PL 加速) | 改善幅度 |
| :--- | :--- | :--- | :--- |
| **前處理與定位延遲** | `[待量測]` ms | `[待量測]` ms | **加速 `[x]` 倍** |
| **DDR 記憶體存取次數** | 需多次讀寫整張灰階與邊緣影像 | PL 管線即時運算，僅回傳座標與 ROI | **大幅降低匯流排負載** |