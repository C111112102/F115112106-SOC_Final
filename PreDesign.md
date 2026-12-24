# 系統晶片設計實習期末專題：智慧停車場車牌辨識與雲端遠端監控系統

> **目前進度：已完成選題定案、規格書（Specifications）與系統拆解（Analysis / Breakdown），尚未進入設計階段（Design）。**

---

## 1. 專案總覽與進度 (Project Overview & Status)

### 1.1 專題目標

本專題採用 **e-elements Zynq-7020 (`xc7z020clg484-1`)** 開發板，實作一套軟硬體協同運作的智慧停車場系統。當車輛壓到入口感應線時，系統會透過 FPGA（PL 端）即時偵測中斷並加速定位車牌邊界，再交由 ARM Linux（PS 端）辨識車牌號碼、控制閘門放行（具硬體層防砸車安全互鎖），並同步將進出紀錄上傳至雲端網頁儀表板。當網路中斷時，現場仍可照常運作並將資料暫存於板端資料庫，待連線恢復後自動補傳。

### 1.2 開發進度追蹤（對齊課程文件架構）

| 階段 | 文件 / 產出內容 | 目前狀態 |
| :--- | :--- | :--- |
| **前置基礎（HW2～HW4）** | 自訂 AXI4-Lite IP、中斷驗證、PetaLinux 純開機、動態掛載驅動 | 已完成驗證 |
| **Specifications（規格書）** | 功能、效能、介面、驗證腳本規劃、系統限制 | 已完成（本文第 3 節） |
| **Analysis / Breakdown** | B1～B7 軟硬體模組分工與職責拆解 | 已完成（本文第 4 節） |
| **Design（設計圖）** | 暫存器最終定義、方塊 I/O 接線圖、FSM 狀態機、AoV 流程圖 | **尚未進入** |
| **Code（程式碼實作）** | Verilog RTL、Vivado BD、Linux Driver、邊緣與雲端程式 | 尚未開始 |
| **Verification（驗收與加分）** | 期待值 vs. 實測值比較、PPA 與 `memory #access` 數據 | 尚未開始 |

### 1.3 系統整體架構概念圖

```mermaid
flowchart LR
    subgraph EDGE["現場端：Zynq-7020 開發板"]
        S["感測輸入：入口地感 / 防砸紅外線"] --> PL["PL 端 FPGA (B1-B4)<br/>感測防砸・AXI Wrapper・車牌定位"]
        DDR["DDR3 記憶體"] <-->|"S_AXI_HP0 (Burst)"| PL
        PL <-->|"M_AXI_GP0 / IRQ_F2P[0]"| PS["PS 端 ARM Linux (B5-B6)<br/>parking_drv.ko・OCR・SQLite"]
        PL --> GATE["閘門輸出（LED 模擬）"]
    end

    subgraph CLOUD["雲端後端與監控 (B7)"]
        SRV["Flask 後端 + SQLite"] --> WEB["Web 監控儀表板<br/>剩餘車位・進出紀錄・遠端開閘"]
    end

    PS <-->|"eth0 HTTP JSON"| SRV
```

### 1.4 專案範圍與方案決策紀錄

* **最終定案主題**：智慧停車場車牌辨識與雲端遠端監控系統。
* **已放棄之舊構想**：先前討論過的「救護車車牌測距」與「H.264 影像壓縮」已確定放棄，不納入本專題範圍。
* **雲端架構升級**：初期曾評估以 Google Sheets / Apps Script 作為資料表與 Webhook，後續升級定案為自架網頁監控伺服器（Flask + SQLite + Web Dashboard，含遠端強制開閘按鈕）。

---

## 2. 開發環境與前置基礎 (Environment & Prior Work)

本專題延續 HW2～HW4 已完成的軟硬體開發架構，無須從零建置系統環境。

### 2.1 軟硬體環境

* **硬體平台**：e-elements Zynq-7020 (`xc7z020clg484-1`)
* **硬體工具**：Vivado 2018.3（Windows 環境）
* **嵌入式系統環境**：Windows WSL2（Ubuntu-18.04）搭配常駐 Docker 容器（`plnx_dev`）與 PetaLinux 2018.3
* **Linux 核心版本**：`4.14.0-xilinx-v2018.3`

### 2.2 HW2～HW4 已驗證基礎總覽

| 作業階段 | PS 端（軟體 / 作業系統） | PL 端（硬體 / FPGA） | 本專題可沿用之核心能力 |
| :--- | :--- | :--- | :--- |
| **HW2** | 裸機 C 程式（`xil_io.h`：`Xil_In32` / `Xil_Out32`），整合 GIC 與 ISR | 自訂 AXI4-Lite IP `myip_v1_0`（基底位址 `0x43C00000`），含 `myip_v1_0.v` 與 `myip_v1_0_S00_AXI.v` | 自訂 IP 打包、暫存器讀寫、`IRQ_F2P[0]`（GIC SPI ID `#61`）中斷觸發與寫入 `0x08` 手動清除 |
| **HW3** | PetaLinux 2018.3 匯入 `design_HW2_wrapper.hdf`，產出純開機 `BOOT.BIN`（不含 `.bit`）與 `image.ub` | 維持開機不燒錄 PL 之乾淨狀態 | SD 卡（FAT32）嵌入式 Linux 獨立開機與序列埠登入流程 |
| **HW4** | 核心驅動模組 `blink.ko`（`/dev/myip_led`）搭配使用者空間測試程式 `app.c` | 透過 Linux FPGA Manager 動態燒錄 `hw2.bit.bin` | 免重編系統映像檔的分離式架構、`ioremap()` / `request_irq()` 及驅動與應用層分離機制 |

#### 參考硬體手冊基準（UG585 Zynq-7000 TRM）

* **GIC Distributor Base Address**：`0xF8F0_1000`（Chapter 7, p. 7-6 ～ 7-22）
* **GIC CPU Interface Base Address**：`0xF8F0_0100`（Chapter 7, p. 7-1 ～ 7-5）
* **PL 至 PS 共享周邊中斷對應**：`IRQ_F2P[0]` 對應 **SPI Interrupt ID `#61`**（Chapter 7, p. 7-10）

---

## 3. Specifications（工程需求規格書）

> 本章與第 4 章採用結構化撰寫，可作為後續進入設計階段及 AI 輔助開發的規格基準。

### 3.1 功能需求 (Functional Requirements)

| 編號 | 項目 | 需求說明 |
| :--- | :--- | :--- |
| **FR-01** | 進場感測與中斷 | 車輛壓到入口感應線時，PL 端硬體立即拉高中斷訊號通知 CPU，避免 CPU 空轉輪詢。 |
| **FR-02** | 車牌影像加速定位 | 針對 640×480 影像（逾 30 萬像素），由 FPGA 主動從記憶體搬運並執行轉灰階、垂直邊緣偵測（Sobel）、二值化與投影統計，計算車牌邊界座標 `(x_min, x_max, y_min, y_max)`。 |
| **FR-03** | 車牌字元辨識（OCR） | CPU 取得 PL 端回報之座標後，僅裁切車牌區域執行英文字母與數字辨識。 |
| **FR-04** | 閘門開關與防砸安全互鎖 | 辨識完成後控制閘門開關；於硬體層直接實作安全互鎖邏輯（如 OR 閘），只要閘門下方防砸感測器仍偵測到車輛，欄杆絕對禁止落下。 |
| **FR-05** | 雲端同步與斷線續傳 | 進出紀錄優先寫入板端 SQLite 資料庫，再由背景執行緒上傳雲端；斷網時現場照常運作，復網後自動補傳。 |
| **FR-06** | 網頁遠端監控與手動開閘 | 管理員透過瀏覽器即時檢視剩餘車位與進出紀錄，並可點擊網頁按鈕下達遠端強制開閘指令。 |

### 3.2 效能需求 (Performance Requirements)

| 項目 | 目標規格 |
| :--- | :--- |
| FPGA 單張車牌定位耗時 | ≤ 15 ms |
| 整體壓線至開閘延遲 | ≤ 0.5 s |
| 雲端紀錄同步延遲 | ≤ 1 s |
| 遠端開閘按鈕至現場動作延遲 | ≤ 2 s |
| 車牌定位率 | ≥ 95% |
| 整牌字元辨識率 | ≥ 90% |

### 3.3 介面需求 (Interface Requirements)

| 介面類別 | 規格與對應位置 | 用途說明 |
| :--- | :--- | :--- |
| **AXI4-Lite Slave** | `0x43C0_0000`（`M_AXI_GP0`） | 供 CPU 讀寫控制指令、開關狀態、中斷清除、車牌座標與統計計數器。 |
| **AXI4-Full Master** | `S_AXI_HP0`（連接 DDR3） | 供 FPGA 主動整批（Burst）搬運影像資料並統計 `memory #access`。 |
| **硬體中斷** | `IRQ_F2P[0]`（SPI ID `#61`） | PL 端感測或運算完成時通知 PS 端 ARM CPU。 |
| **Linux 裝置節點** | `/dev/parking_io`（`parking_drv.ko`） | 隔離核心空間與使用者空間，提供標準檔案讀寫與中斷等待介面。 |
| **網路通訊** | **USB 網卡（`eth1` / `wlan0`）** | 採用 USB 網卡連線外網（HTTP/HTTPS JSON），免拉長網路線（備援：板載 `eth0`）。 |
| **雲端資料表** | **Google Sheets + Apps Script** | 以 Google 試算表作為免架站雲端資料庫，透過 Webhook URL 寫入與查詢。 |

#### 雲端 REST API 介面草案

| 方法 | 路徑 | 方向 | 說明 |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/plate` | Zynq → 雲端 | 上傳設備 ID、車牌號碼、進出方向、辨識耗時與時間戳記。 |
| `GET` | `/api/gate_cmd` | Zynq → 雲端 | 輪詢遠端開閘指令（回傳 `OPEN` / `CLOSE`）。 |
| `POST` | `/api/remote_open` | 網頁 → 雲端 | 由監控網頁觸發遠端強制開閘指令。 |
| `GET` | `/api/monitor_data` | 客戶端 → 雲端 | 取得總車位、剩餘車位與進出紀錄 JSON。 |

### 3.4 系統限制與約束 (Constraints)

* **CR-01 硬體資源限制**：Zynq-7020 PL 端邏輯單元（Slice LUTs）與記憶體（BRAM）總使用率皆需控制在 **80% 以下**。
* **CR-02 腳位與電氣約束**：實體 LED 與 Switch 需透過 XDC 檔綁定至開發板 `LVCMOS33` 標準腳位（規劃為 LED: `M15~H15`；SW: `G14~J20`，實際腳位於設計階段再與實體板圖最終核對）。
* **CR-03 鏡頭拍攝角度限制**：攝影機水平夾角控制在 **30 度以內**。
* **CR-04 現場安全獨立性**：閘門防砸安全控制與現場過車邏輯完全不依賴網路連線狀態。

### 3.5 驗證腳本規劃 (Verification Plan)

1. **RTL 模擬驗證**：使用 Python 將測試圖片轉為 `.hex` 檔，再由 Testbench 自動比對 PL 端輸出的車牌邊界座標。
2. **Linux 系統與驅動驗證**：撰寫測試 C 程式與 Shell 腳本，驗證驅動讀寫、中斷觸發與斷網自動補傳流程。
3. **PPA 與記憶體存取統計驗證**：以腳本解析 Vivado Implementation 報表，並在 AXI Master 內建讀寫計數器記錄 DDR3 交易次數。

---

## 4. Analysis / Breakdown（系統功能拆解）

將整套智慧停車場系統拆解為 **7 個獨立功能模組（B1～B7）**，各自維持單一職責：

| 模組編號 | 所屬層級 | 模組名稱 | 核心職責 |
| :--- | :--- | :--- | :--- |
| **B1** | PL 端（FPGA） | 感測與防砸安全邏輯 | 處理感測器訊號去彈跳、拉高進場硬體中斷，並以硬體邏輯互鎖實作防砸保護（下方有車即禁止落閘）。 |
| **B2** | PL 端（FPGA） | AXI4-Lite Slave Wrapper | 被動接收 CPU 透過 `M_AXI_GP0`（`0x43C0_0000`）之讀寫，處理參數設定、開閘命令、中斷清除及座標/統計值回報。 |
| **B3** | PL 端（FPGA） | AXI4-Full Master Wrapper | 主動透過 `S_AXI_HP0` 對 DDR3 執行 Burst 影像搬運與寫回，並內建讀寫交易計數器統計 `memory #access`。 |
| **B4** | PL 端（FPGA） | 車牌影像前處理加速器 | 執行轉灰階、垂直邊緣偵測（Sobel）、二值化與投影統計，輸出車牌邊界框座標。 |
| **B5** | PS 端（Linux Kernel） | 核心驅動程式（`parking_drv.ko`） | 註冊 `/dev/parking_io`、透過 `ioremap()` 存取暫存器並處理硬體中斷喚醒，擔任軟硬體橋樑。 |
| **B6** | PS 端（Linux User Space） | 多執行緒邊緣主程式（`edge_parking_app`） | 將即時辨識開閘、SQLite 斷網儲存補傳與遠端開閘輪詢分開執行，避免網路延遲阻塞現場運作。 |
| **B7** | 雲端試算表 | Google Sheets + Apps Script | 提供 `doPost(e)` 接收車牌紀錄並自動新增一列；提供 `doGet(e)` 供遠端查詢與回傳開閘指令（`OPEN` / `CLOSE`）。 |

---

## 5. 加分指標規劃（Bonus: PPA & memory #access）

| 評估指標 | 規劃量測方式 | 備註 |
| :--- | :--- | :--- |
| **Power（功耗）** | 擷取 Vivado Implementation 後之 Power 報表 | 進入實作後填寫 |
| **Performance（效能）** | 比較「純 ARM CPU 軟體影像前處理」與「FPGA 硬體加速」單張處理耗時（ms） | 進入實作後填寫 |
| **Area（面積）** | 擷取 Vivado Utilization 報表（Slice LUTs / FF / BRAM 使用率） | 需符合 CR-01（≤ 80%） |
| **memory #access（記憶體存取次數）** | 於 B3（AXI4-Full Master）加入讀/寫計數器，記錄單張影像 DDR3 交易次數 | 供 CPU 直接讀取比較 |

---

## 6. 待進入階段（Next Phases — 尚未開始）

### 6.1 Design（設計階段）待補項目

* PL 端完整 Register Map 定案（擴充自 HW2 之 `slv_reg0`～`slv_reg2`，規劃影像致能、開關狀態、中斷清除、車牌座標與統計計數器位元定義）
* B1～B7 方塊間詳細 Input / Output 訊號與接線圖
* **FSM（有限狀態機）**：等車待命 → 讀取 DDR3 影像 → 影像前處理與邊緣定位 → 寫回座標並觸發中斷
* **AoV 流程圖**：壓線感測 → 影像取得 → 硬體定位 → 軟體 OCR → 開閘放行與雲端同步（含斷線續傳分支）
* 團隊人數分工與硬體實體腳位（`pin_constraints.xdc`）最終核對

### 6.2 Code（實作階段）待補項目

* Verilog RTL（`myip_v1_0` 擴充與車牌邊緣偵測模組）、Vivado Block Design（BD）
* Linux 驅動程式（`parking_drv.ko`）與邊緣主程式（`edge_parking_app`）
* 雲端伺服器（`cloud_server.py`）與測試圖片集（模擬攝影機輸入）

### 6.3 Verification（驗收報告）待補項目

* 期待值 vs. 實測值完整對照表（對應第 3.2 節效能目標與 FR-01～FR-06 功能測試）
* PPA（LUT / FF / BRAM / Power）與 `memory #access` 實測截圖與數據比較
