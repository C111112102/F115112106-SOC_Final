# 系統晶片設計實習期末專題：智慧停車場車牌辨識與雲端遠端監控系統

> **目前進度：已完成選題定案、規格書（Specifications）、系統拆解（Analysis / Breakdown）與設計階段（Design：B1～B7 架構、Register Map、FSM 與核心骨架），準備進入實作（Code）與驗證（Verification）階段。**

---

## 1. 專案總覽與進度 (Project Overview & Status)

### 1.1 專題目標

本專題採用 **e-elements Zynq-7020 (`xc7z020clg484-1`)** 開發板，實作一套軟硬體協同運作的智慧停車場系統。當車輛壓到入口感應線（Demo 以 `SW7` 模擬）時，FPGA（PL 端）立即偵測並觸發硬體中斷（`IRQ_F2P[0]` / SPI `#61`），同時透過 AXI4-Full Master 主動從 DDR3 讀取影像、加速定位車牌邊界框（ROI），再交由 ARM Linux（PS 端）執行輕量 OCR 字元辨識、控制閘門開關（具硬體層防砸車安全互鎖），並透過 **USB 網卡** 以 HTTPS JSON 將進出紀錄寫入 **Google 試算表** 與輪詢遠端開閘指令。

### 1.2 開發進度追蹤（對齊課程文件架構）

| 階段 | 文件 / 產出內容 | 目前狀態 |
| :--- | :--- | :---: |
| **前置基礎（HW2～HW4）** | 自訂 AXI4-Lite IP、中斷驗證、PetaLinux 純開機、動態掛載驅動 | 已完成驗證 |
| **Specifications（規格書）** | 功能、效能、介面（含 USB 網卡 / Google 試算表）、驗證腳本、限制 | 已定案（第 3 節） |
| **Analysis / Breakdown** | B1～B7 軟硬體模組分工與職責拆解 | 已定案（第 4 節） |
| **Design（設計文件）** | 系統架構圖、統一暫存器映射表、FSM、AoV 流程圖、模組骨架設計 | 已定案（第 5 節） |
| **Code（程式碼實作）** | 完整 Verilog RTL、Testbench、Vivado BD、`parking_drv.ko`、`edge_app.c`、`apps_script.gs` | 進行中（已有骨架） |
| **Verification（驗收與加分）** | 期待值 vs. 實測值比較表、PPA 與 `memory #access` 數據 | 待實測回填 |

### 1.3 系統整體方塊圖（B1～B7）

![Zynq-7020 智慧停車場系統架構方塊圖]([docs/system_arch.png](https://github.com/C111112102/F115112106-SOC_Final/blob/main/image/Gemini_Generated_Image_032236a64547e4b3.jpeg))

> *內部控制補充*：PL 端除圖示主資料流外，**B2（AXI4-Lite Slave Wrapper）** 亦透過內部訊號線連接 **B3（AXI4-Full Master）**，傳遞 `start`、`img_base`、`img_meta` 並回讀 `mem_rd_cnt`（`0x20`）與 `mem_wr_cnt`（`0x24`）。

### 1.4 專案範圍與方案決策紀錄

* **最終定案主題**：智慧停車場車牌辨識與雲端遠端監控系統（兩週 MVP 版）。
* **已放棄之舊構想**：先前評估的「救護車車牌測距」與「H.264 影像壓縮」不納入本專題範圍。
* **網路與雲端簡化定案**：為於剩餘兩週內快速落地、免架設後端伺服器與資料庫，網路介面定案採用 **USB 網卡（`eth1` / `wlan0`，備援板載 `eth0`）**，雲端資料儲存與遠端指令定案採用 **Google Sheets + Apps Script Web App**（取代原 Flask + SQLite 伺服器規劃）。

---

## 2. 開發環境與前置基礎 (Environment & Prior Work)

本專題延續 HW2～HW4 已完成的軟硬體開發架構，免從零建置環境。

### 2.1 軟硬體環境

* **硬體平台**：e-elements Zynq-7020 (`xc7z020clg484-1`)
* **硬體工具**：Vivado 2018.3（Windows 環境）
* **嵌入式系統環境**：Windows WSL2（Ubuntu-18.04）搭配常駐 Docker 容器（`plnx_dev`）與 PetaLinux 2018.3
* **Linux 核心版本**：`4.14.0-xilinx-v2018.3`

### 2.2 HW2～HW4 已驗證基礎總覽

| 作業階段 | PS 端（軟體 / 作業系統） | PL 端（硬體 / FPGA） | 本專題沿用之核心能力 |
| :--- | :--- | :--- | :--- |
| **HW2** | 裸機 C 程式（`xil_io.h`）、GIC 與 ISR | 自訂 AXI4-Lite IP `myip_v1_0`（`0x43C0_0000`） | 自訂 IP 打包、暫存器讀寫、`IRQ_F2P[0]`（GIC SPI `#61`）觸發與寫 `0x08` 手動清除 |
| **HW3** | PetaLinux 2018.3 匯入 `.hdf` 產出純開機 `BOOT.BIN` 與 `image.ub` | 維持開機不燒錄 PL 之乾淨狀態 | SD 卡（FAT32）嵌入式 Linux 獨立開機與序列埠登入流程 |
| **HW4** | 核心驅動模組 `blink.ko`（`/dev/myip_led`）+ `app.c` | Linux FPGA Manager 動態燒錄 `.bit.bin` | 免重編系統映像檔分離式架構、`ioremap()` / `request_irq()` 及驅動與應用層解耦 |

#### 參考硬體手冊基準（UG585 Zynq-7000 TRM）

* **GIC Distributor Base Address**：`0xF8F0_1000`
* **GIC CPU Interface Base Address**：`0xF8F0_0100`
* **PL 至 PS 中斷對應**：`IRQ_F2P[0]` 對應 **SPI Interrupt ID `#61`**

---

## 3. Specifications（工程需求規格書 — 兩週 MVP 定案版）

### 3.1 功能需求 (Functional Requirements, FR)

| 編號 | 項目 | 需求說明 |
| :--- | :--- | :--- |
| **FR-01** | 進場感測與硬體中斷 | 車輛壓到入口感應線（Demo：`SW7` 上升緣）時，PL 端雙級同步並鎖存中斷原因、拉高 `IRQ_F2P[0]` 通知 PS 端，避免 CPU 空轉輪詢。 |
| **FR-02** | 車牌影像加速定位 | 針對 `640 × 480` 影像（逾 30 萬像素），由 PL 端（B3+B4）主動從 DDR3 單次管線掃描執行 RGB2Gray、Sobel 垂直邊緣偵測（`\|Gx\|`）、二值化與列邊緣投影統計，輸出 `(X_min, X_max, Y_min, Y_max)` 並觸發完成中斷。 |
| **FR-03** | 車牌字元辨識（OCR） | PS 端（B6）收到完成中斷後，讀取 ROI 座標並裁切車牌小圖執行輕量模板比對，輸出英數字車牌字串（無法辨識時標記 `UNKNOWN`）。 |
| **FR-04** | 閘門開關與防砸安全互鎖 | 辨識完成或收到遠端開閘指令時下達開閘（`gate_open_cmd`）；PL 端直接以硬體組合邏輯 **`gate_actual_open = gate_open_cmd \| sw6_crush`** 保護，只要閘下防砸（`SW6`）為 `1`，即使軟體關閘或 Linux 當機亦禁止落閘。 |
| **FR-05** | 雲端紀錄寫入（Google 試算表） | 辨識完成後由 B6 透過 USB 網卡以 HTTPS JSON `POST` 至 Google Apps Script Web App（`doPost`），自動新增一列紀錄（時間戳記、車牌、狀態、辨識耗時）。 |
| **FR-06** | 遠端查詢與手動強制開閘 | 管理員直接檢視 Google 試算表並在控制格 `F1` 填入 `OPEN`；B6 背景執行緒每 2 秒 `GET`（`doGet`），讀到 `OPEN` 即開閘放行並由 Apps Script **自動重置為 `CLOSE`** 防止重複觸發。 |

### 3.2 效能需求 (Performance Requirements, PR)

| 項目 | 目標規格（兩週 MVP） |
| :--- | :--- |
| FPGA 單張車牌定位耗時（`640 × 480`） | ≤ 15 ms |
| 現場端到端辨識放行延遲（不含雲端上傳） | ≤ 0.5 s |
| Google 試算表紀錄同步延遲（正常外網） | ≤ 2 s |
| 遠端 `F1=OPEN` 至現場 LED 開閘響應延遲 | ≤ 3 s（含 2 秒輪詢週期） |
| 測試影像集定位率 / 整牌辨識率 | ≥ 90%（標準測試圖集、水平傾角 ±30° 內） |

### 3.3 介面需求 (Interface Requirements, IR)

| 介面類別 | 規格與對應位置 | 用途說明 |
| :--- | :--- | :--- |
| **AXI4-Lite Slave** | `0x43C0_0000`（`M_AXI_GP0`，位址寬度 6-bit） | 供 CPU 讀寫控制指令、開關狀態、中斷清除、車牌座標與統計計數器。 |
| **AXI4-Full Master** | `S_AXI_HP0`（連接 DDR3，INCR Burst-16） | 供 FPGA 主動整批搬運影像資料並統計 `memory #access`。 |
| **硬體中斷** | `IRQ_F2P[0]`（SPI ID `#61`） | 支援雙來源中斷（`SW7` 進場 / `B4` 定位完成）通知 PS 端 ARM CPU。 |
| **Linux 裝置節點** | `/dev/parking_io`（`parking_drv.ko`） | 隔離核心空間與使用者空間，提供 `open` / `read`（阻塞等待中斷）/ `write` 介面。 |
| **網路通訊** | **USB 網卡（`eth1` / `wlan0`）** | 透過 USB 網卡連線外網（HTTPS JSON），免拉長網路線（備援：板載 `eth0`）。 |
| **雲端資料表** | **Google Sheets + Apps Script** | 以 Google 試算表作為免架站雲端資料庫，透過 Web App URL（`doPost` / `doGet`）雙向讀寫。 |

### 3.4 系統限制與約束 (Constraints, CR)

* **CR-01 硬體資源限制**：Zynq-7020 PL 端 Slice LUTs 與 BRAM 使用率皆需控制在 **80% 以下**。
* **CR-02 實體腳位約束**：LED 與 Switch 透過 XDC 綁定開發板 `LVCMOS33` 腳位（規劃前先與實體開發板原理圖最終核對）。
* **CR-03 兩週 MVP 範圍取捨**：影像輸入優先採用預存於 SD 卡／DDR3 之測試車牌圖片集；感測器與繼電器分別以 `SW7`、`SW6` 與 `LED0` 模擬；USB 網卡優先選用 Linux 4.14 免額外編譯驅動之 **USB 轉 RJ45 有線網卡**（如 AX88179 / RTL8153，或以板載 `eth0` 備援）；嵌入式 Linux `curl` 測試時使用 `-L -k` 處理 Google 轉址與憑證。
* **CR-04 現場安全獨立性**：閘門防砸安全互鎖完全在 PL 硬體層執行，不依賴網路連線或作業系統狀態。

### 3.5 驗證規劃 (Verification Plan)

1. **RTL 模擬驗證**：以 Python 將測試圖轉為 `.hex` 檔與標準座標，於 Testbench（`xsim`）驗證 `SW7` 觸發、`SW6` 防砸、`B4` 座標誤差與 `B3` 讀取拍數。
2. **USB 網卡與雲端驗證**：以 `lsusb`、`ifconfig -a`、`udhcpc`、`ping` 與 `curl -L -k` 確認板端能成功寫入 Google 試算表並讀取 `F1` 指令。
3. **端到端與 PPA 驗證**：比較純 ARM 軟體處理與 PL 硬體加速耗時，讀取 `0x20`/`0x24` 統計 `memory #access` 並擷取 Vivado Implementation 面積與功耗報表。

---

## 4. Analysis / Breakdown（系統功能拆解：B1～B7）

| 編號 | 所屬層級 | 模組名稱 | 主要輸入 (Inputs) | 主要輸出 (Outputs) | 核心職責 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **B1** | PL（RTL） | `sensor_gate_ctrl` | `sws_8bits`, `accel_done_pulse`, `gate_open_cmd`, `irq_clr` | `irq_out`, `irq_cause[1:0]`, `gate_actual_open`, `leds_8bits` | 2-FF 同步、雙來源中斷鎖存/手動清除、硬體防砸互鎖（`open \| sw6`） |
| **B2** | PL（Wrapper） | `parking_ip_S00_AXI` | AXI4-Lite Bus (`M_AXI_GP0`)、B1/B3/B4 狀態與計數 | 控制脈衝、參數暫存器、中斷清除線 | 位址解碼（`0x00`～`0x24`），統一打包 PL 對外控制窗口 |
| **B3** | PL（Wrapper） | `axi_master_reader` | AXI4-Full Bus (`S_AXI_HP0`), `start`, `base_addr`, `total_beats` | `pix_valid`, `pix_data`, `frame_done`, `mem_rd_cnt`, `mem_wr_cnt` | 主動以 INCR Burst-16 從 DDR3 讀取影像串流，並統計 `memory #access` |
| **B4** | PL（RTL） | `plate_roi_accel` | `rgb_in[23:0]`, `pix_valid`, `img_w/h`, `frame_done_in` | `roi_xmin/xmax/ymin/ymax`, `accel_busy`, `accel_done_pulse` | 單次管線掃描：定點 RGB2Gray → 3×3 Line Buffer → Sobel `\|Gx\|` → 列投影 ROI |
| **B5** | PS（Kernel） | `parking_drv.ko` | `/dev/parking_io` 呼叫、`IRQ #61` | `wait_queue` 喚醒、`parking_evt` 結構 | `ioremap(0x43C0_0000)`、動態映射 SPI `#61`、ISR 清中斷與阻塞讀寫 |
| **B6** | PS（User） | `edge_app.c` | `/dev/parking_io`、DDR3 影像緩衝、Google Sheets 回應 | 開閘控制、JSON POST、2 秒 GET 輪詢 | 雙執行緒（`pthread`）：即時處理 OCR/開閘 與 背景輪詢遠端 `OPEN` 指令 |
| **B7** | Cloud | Google Sheets + Apps Script | JSON POST / HTTP GET | 試算表紀錄、`{"remote_gate_cmd":"OPEN"\|"CLOSE"}` | 免架站雲端紀錄表（`doPost`）與遠端開閘控制格 `F1` 讀後重置（`doGet`） |

---

## 5. Design（系統設計：Register Map / FSM / AoV / 程式碼契約）

### 5.1 統一暫存器映射表（Base: `0x43C0_0000`, `C_S00_AXI_ADDR_WIDTH = 6`）

沿用 HW2 `myip_v1_0` 架構並將位址寬度擴增至 `6`（以 `awaddr[5:2]` / `araddr[5:2]` 解碼 16 個 32-bit 暫存器空間）：

| Offset | 名稱 | R/W | 欄位定義與用途說明 |
| :--- | :--- | :---: | :--- |
| **`0x00`** | `REG_CTRL` | R/W | `bit[0]`：`start_accel`（單拍啟動脈衝）；`bit[1]`：`gate_open_cmd`（`1`=開閘、`0`=關閘） |
| **`0x04`** | `REG_SENSOR_SW` | R | `bit[7:0]`：`sws_8bits`（`bit7`=`SW7` 入口地感；`bit6`=`SW6` 防砸感測） |
| **`0x08`** | `REG_IRQ_CLR` | W | `bit[0]`：寫 `1` 產生單拍脈衝清除 `irq_out` 與 `irq_cause` |
| **`0x0C`** | `REG_STATUS` | R | `bit[0]`：`irq_sw7`；`bit[1]`：`irq_done`；`bit[2]`：`accel_busy`；`bit[3]`：`gate_actual_open` |
| **`0x10`** | `REG_ROI_X` | R | `[15:0]`：`X_min`；`[31:16]`：`X_max` |
| **`0x14`** | `REG_ROI_Y` | R | `[15:0]`：`Y_min`；`[31:16]`：`Y_max` |
| **`0x18`** | `REG_IMG_BASE` | R/W | DDR3 原始影像起始實體位址（供 B3 Master 主動讀取） |
| **`0x1C`** | `REG_IMG_META` | R/W | `[15:0]`：`img_width`（預設 `640`）；`[31:16]`：`img_height`（預設 `480`） |
| **`0x20`** | `REG_RD_CNT` | R | `memory #access`：B3 讀取 DDR3 總拍數（`RVALID && RREADY` 累加） |
| **`0x24`** | `REG_WR_CNT` | R | `memory #access`：B3 寫回 DDR3 總拍數（純讀串流架構下固定為 `0`） |

### 5.2 B3 AXI4-Full Master 狀態機（FSM）

```text
[S_IDLE] --(start=1)--> [S_SEND_AR] --(ARVALID & ARREADY)--> [S_WAIT_R]
   ^                        ^                                    |
   |                        | (RLAST=1 且 beats_left > 16)       | (RVALID & RREADY: mem_rd_cnt++)
   |                        +------------------------------------+
   +--(frame_done=1)------- [S_DONE] <--(RLAST=1 且已讀完)-------+
```

* **`M_AXI_ARLEN = 15`**（16 Beats / Burst）、**`M_AXI_ARSIZE = 3'b010`**（4 Bytes / Beat，單筆 Burst 64 Bytes）、**`M_AXI_ARBURST = 2'b01`**（INCR）。
* 每拍像素格式對齊 32-bit（`0x00RRGGBB`），免除複雜 Byte-Pack 邏輯；若 `total_beats` 非 16 倍數，最後一筆需動態計算 `ARLEN`。

### 5.3 端到端資料與控制流程（AoV）

```text
[Thread 1: 中斷與辨識主迴圈]
  SW7 上升緣 ─> B1 拉高 IRQ #61 ─> B5 ISR 寫 0x08 清中斷並喚醒 read()
    ─> B6 寫入 0x18/0x1C/0x00[0]=1 ─> B3 從 DDR3 Burst 讀圖進 B4 (累計 mem_rd_cnt)
    ─> B4 管線算完 ROI ─> 觸發 B1 accel_done_pulse ─> B5 再次喚醒 read()
    ─> B6 讀取 0x10/0x14 裁切 OCR ─> USB 網卡 HTTPS POST 寫入 Google 試算表
    ─> B6 寫入 0x00[1]=1 開閘 3 秒後寫 0 關閘（受 B1 防砸 OR 閘保護）

[Thread 2: 背景遠端開閘輪詢]
  每 2 秒透過 USB 網卡 GET Google Apps Script
    ─> 若回傳 "OPEN"（雲端同時將 F1 重置為 "CLOSE"）─> 呼叫 set_gate(1) 開閘 3 秒後關閘
```

### 5.4 雲端通訊契約（B6 ↔ B7）

* **寫入紀錄（`POST` JSON）**：
  ```json
  { "plate": "ABC-1234", "status": "IN", "latency_ms": 145 }
  ```
  回應：`{"result":"success","plate":"ABC-1234"}`，試算表 `A:D` 欄自動新增 `[時間戳記, 車牌號碼, 狀態, 辨識耗時(ms)]`。
* **查詢遠端指令（`GET`）**：
  讀取試算表 **`F1`**：若為 `OPEN` 則回傳 `{"remote_gate_cmd":"OPEN"}` 並將 `F1` 自動改回 `CLOSE`；否則回傳 `{"remote_gate_cmd":"CLOSE"}`。

---

## 6. 程式與硬體檔案架構 (Code Structure)

```text
├── README.md                      # 本技術報告
├── docs/
│   ├── system_arch.png            # 系統方塊架構圖（B1～B7）
│   ├── block_diagram.png          # [待貼入] Vivado Block Design 截圖
│   └── waveform_sim.png           # [待貼入] xsim 模擬波形截圖
├── rtl/
│   ├── parking_ip_v1_0.v          # Custom IP 頂層包裝（整合 B1～B4）
│   ├── sensor_gate_ctrl.v         # [B1] 2-FF 同步、雙來源中斷與防砸 OR 互鎖
│   ├── parking_ip_S00_AXI.v       # [B2] AXI4-Lite Slave 暫存器解碼（0x00～0x24）
│   ├── axi_master_reader.v        # [B3] AXI4-Full Master Burst-16 讀取與 #access 計數
│   └── plate_roi_accel.v          # [B4] RGB2Gray、2-Line Buffer、Sobel 與列投影 ROI
├── tb/
│   └── tb_parking_ip.v            # RTL 驗證 Testbench
├── constraints/
│   └── pin_constraints.xdc        # Zynq-7020 LED / Switch 腳位約束（LVCMOS33）
├── driver/
│   ├── parking_drv.c              # [B5] Linux 字元驅動（/dev/parking_io, SPI #61）
│   └── Makefile                   # ARM 交叉編譯 Makefile
├── app/
│   ├── golden_model.py            # Python 黃金模型與 .hex 測試資料產生器
│   ├── edge_app.c                 # [B6] 雙執行緒主程式（OCR + curl + 遠端開閘輪詢）
│   └── sw_baseline.c              # 純 ARM 軟體對照組（量測 PPA 加速倍率）
└── cloud/
    └── apps_script.gs             # [B7] Google Sheets doPost / doGet 接收腳本
```

### Vivado Block Design (BD) 連線檢核
* `parking_ip_0/S00_AXI` ↔ `processing_system7_0/M_AXI_GP0`（位址：`0x43C0_0000`）
* `parking_ip_0/M00_AXI` ↔ `processing_system7_0/S_AXI_HP0`（連接 DDR3）
* `parking_ip_0/irq_out` → `processing_system7_0/IRQ_F2P[0:0]`（對應 GIC SPI `#61`）
* External Ports：`sws_8bits[7:0]`、`leds_8bits[7:0]`（透過 XDC 綁定開發板腳位）

---

## 7. 驗證與測試報告 (Verification: Expected v.s. Measured)

### 7.1 RTL 模擬驗證

| 測試案例 | 測試條件 | 期待結果 | 實測結果 | 狀態 |
| :--- | :--- | :--- | :--- | :---: |
| **Case 1：雙來源中斷與清除** | 模擬 `SW7` 上升緣與 `accel_done_pulse` | `irq_out` 拉高且 `irq_cause` 正確記錄；寫 `0x08[0]=1` 後清零 | `[待模擬填入]` | `[ ]` |
| **Case 2：防砸車硬體互鎖** | `gate_open_cmd=0`、`SW6=1` | `gate_actual_open` 強制維持 **`1`** | `[待模擬填入]` | `[ ]` |
| **Case 3：B4 車牌 ROI 座標** | 輸入 `golden_model.py` 測試圖 `.hex` | `(X_min, X_max, Y_min, Y_max)` 與 Golden 誤差 ≤ 2 px | `[待模擬填入]` | `[ ]` |
| **Case 4：B3 DDR `#access`** | 單張 `640 × 480`（1 Word/px, Burst-16） | `REG_RD_CNT == 307,200` Beats（對應 `19,200` Bursts）、`REG_WR_CNT == 0` | `[待模擬填入]` | `[ ]` |

### 7.2 上板整合與雲端測試（USB 網卡 + Google 試算表）

| 驗收項目 | 驗證操作 | 期待結果 | 實測結果 | 狀態 |
| :--- | :--- | :--- | :--- | :---: |
| **USB 網卡連網** | `lsusb`、`ifconfig -a`、`udhcpc -i eth1`、`ping -c 3 8.8.8.8` | 出現介面並取得 IP，`0% packet loss` | `[待實測]` | `[ ]` |
| **動態燒錄與驅動** | `fpga_manager` 燒錄 `.bit.bin` + `insmod parking_drv.ko` | 建立 `/dev/parking_io`，`/proc/interrupts` 顯示 SPI #61 | `[待實測]` | `[ ]` |
| **端到端辨識與寫表** | 撥動 `SW7` 觸發進場辨識 | LED0 亮起放行且 Google 試算表新增紀錄 | `[待實測]` | `[ ]` |
| **遠端 `F1` 強制開閘** | 試算表 `F1` 改填 `OPEN` | ≤ 3 秒內現場 LED0 亮起，`F1` 自動變回 `CLOSE` | `[待實測]` | `[ ]` |

### 7.3 板端快速測試指令

```bash
# 1. USB 網卡取得 IP 並測試 Google Apps Script 上傳
udhcpc -i eth1   # 若使用板載孔則改為 eth0
ping -c 3 8.8.8.8
curl -L -k -H "Content-Type: application/json" \
  -d '{"plate":"TEST-8888","status":"IN","latency_ms":120}' \
  "[https://script.google.com/macros/s/YOUR_DEPLOY_ID/exec](https://script.google.com/macros/s/YOUR_DEPLOY_ID/exec)"

# 2. 動態燒錄 Bitstream 與掛載驅動（沿用 HW4 流程）
mount /dev/mmcblk0p1 /mnt
mkdir -p /lib/firmware
cp /mnt/parking_final.bit.bin /lib/firmware/
echo 0 > /sys/class/fpga_manager/fpga0/flags
echo parking_final.bit.bin > /sys/class/fpga_manager/fpga0/firmware
insmod /mnt/parking_drv.ko

# 3. 啟動雙執行緒主控程式
./edge_app
```

---

## 8. 效能、功耗、面積與記憶體存取分析 (Bonus: PPA & Memory Access)

### 8.1 Area 與 Power（Vivado Implementation Reports）

| 指標項目 | 使用量 (Used) | Zynq-7020 總量 (Available) | 使用率 (%) | 規格上限 |
| :--- | :---: | :---: | :---: | :---: |
| **Slice LUTs** | `[待填入]` | `53,200` | `[xx.x]%` | ≤ 80% |
| **Slice Registers (FF)** | `[待填入]` | `106,400` | `[xx.x]%` | ≤ 80% |
| **Block RAM Tile (36 Kb)** | `[待填入]` | `140` | `[xx.x]%` | ≤ 80% |
| **DSP Slices (DSP48E1)** | `[待填入]` | `220` | `[xx.x]%` | ≤ 80% |
| **Total On-Chip Power** | `[待填入] W` | — | Dynamic: `[x.xx] W` / Static: `[x.xx] W` | — |

### 8.2 Performance 與 DDR Memory Access 對比

* **理論單張讀取量（`640 × 480`，4 Bytes/px，Burst-16）**：
  * **資料總拍數（Beats，`REG_RD_CNT`）** = `640 × 480` = **`307,200`** beats
  * **交易次數（Bursts）** = `307,200 / 16` = **`19,200`** bursts

| 評估指標 | 純 ARM 軟體對照 (`sw_baseline.c`) | 本專案軟硬體協同 (PS + PL) | 加速倍率 / 改善說明 |
| :--- | :---: | :---: | :--- |
| **單張定位耗時 (ms/frame)** | `[待實測] ms` | `[待實測] ms` | **加速 `[x.x]` 倍**（目標 PL ≤ 15 ms） |
| **DDR 讀取拍數 (`REG_RD_CNT`)** | 需多次掃描原圖與中間陣列 | `[待實測]`（預期 `307,200` beats） | 單次管線掃描完成定位 |
| **DDR 寫入拍數 (`REG_WR_CNT`)** | 寫回灰階圖與邊緣圖（≥ 2× 整幀） | `0` beats（僅回傳暫存器座標） | 省下寫回 DDR3 之頻寬與動態功耗 |

---

## 9. 兩週衝刺進度表 (14-Day Sprint Roadmap)

| 時程 | 階段重點 | 具體產出與驗收目標 | 狀態 |
| :--- | :--- | :--- | :---: |
| **Day 1～2** | 規格/設計定案 + 雲端通聯 | 完成 `README.md`、`docs/system_arch.png`；部署 Google Apps Script 並用 `curl` 驗證 USB 網卡寫入 | 進行中 |
| **Day 3～5** | PL 端 RTL 與 Testbench | 完成 `B1～B4` 完整 Verilog（補齊 Line Buffer 與 4KB 邊界保護）並與 `golden_model.py` 模擬比對通過 | `[ ]` |
| **Day 6～8** | Vivado 整合與報表 | 包裝 Custom IP 接線 `M_AXI_GP0` / `S_AXI_HP0` / `IRQ_F2P[0]`，產出 `.bit.bin` 與 Area/Power 報表 | `[ ]` |
| **Day 9～11** | Linux 驅動與主程式 | 完成 `parking_drv.ko`（動態映射 SPI #61）與 `edge_app.c`（OCR 模板比對 + 雙執行緒 Google 試算表串接） | `[ ]` |
| **Day 12～13** | 上板驗收與 PPA 實測 | 跑完第 7.2 節測試、截圖波形與試算表紀錄，完成 `sw_baseline.c` 加速倍率與 `#access` 回填 | `[ ]` |
| **Day 14** | 報告收尾與口試演練 | 補齊所有實測數值，確認每位組員均能完整講解負責方塊之 FSM、暫存器與中斷清除機制 | `[ ]` |

---

## 10. 發表口試檢核重點 (Presentation Q&A Checklist)

1. **為何暫存器位址寬度需從 HW2 的 4 擴增為 6？**
   原本 `C_S00_AXI_ADDR_WIDTH = 4` 僅支援 4 個 32-bit 暫存器（`0x00`～`0x0C`）；本系統擴充至 10 個暫存器（`0x00`～`0x24`），改用 6-bit 位址寬度以 `awaddr[5:2]` 解碼，可覆蓋 16 個暫存器空間。
2. **為何 `B3` 讀取計數（Beats）與 Burst 交易次數要區分？**
   `REG_RD_CNT` 累加 `RVALID && RREADY` 反映實際搬運字組數（`307,200` words），除以 `BURST_LEN = 16` 即得實際發起的 AXI 讀取交易次數（`19,200` bursts），同時因 `B4` 採單次串流不寫回中間圖，`REG_WR_CNT` 為 `0`。
3. **防砸車如何確保 Linux 當機也不落閘？**
   `B1` 的 `assign gate_actual_open = gate_open_cmd | sw6_crush;` 為純硬體組合邏輯，直接控制開發板輸出；只要閘下 `SW6` 為 `1`，軟體無論下達什麼指令均強制維持開啟。
4. **Google 試算表 `F1` 為何要在 `doGet` 內重置為 `CLOSE`？**
   避免 `B6` 背景執行緒每 2 秒輪詢一次時重複讀到舊的 `OPEN` 而讓閘門無限開啟，確保單次遠端點擊僅觸發一次放行。
