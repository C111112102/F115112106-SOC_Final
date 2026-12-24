# 系統晶片設計實習期末專題：智慧停車場車牌辨識與雲端遠端監控系統

> **目前進度：已完成選題定案、規格書（Specifications）、系統拆解（Analysis / Breakdown）、設計階段（Design）與全模組程式碼骨架（Code Skeleton），準備進入完整實作與驗證（Verification）階段。**

---

## 1. 專案總覽與進度 (Project Overview & Status)

### 1.1 專題目標

本專題採用 **e-elements Zynq-7020 (`xc7z020clg484-1`)** 開發板，實作軟硬體協同運作的智慧停車場系統。當車輛壓到入口感應線（Demo 以 `SW7` 模擬）時，FPGA（PL 端）立即偵測並觸發硬體中斷（`IRQ_F2P[0]` / SPI `#61`），透過 AXI4-Full Master 主動從 DDR3 讀取影像、加速定位車牌邊界框（ROI），再交由 ARM Linux（PS 端）執行輕量 OCR 字元比對、控制閘門開關（具硬體層防砸車安全互鎖），並透過 **USB 網卡** 以 HTTPS JSON 將進出紀錄寫入 **Google 試算表** 與輪詢遠端開閘指令。

### 1.2 開發進度追蹤

| 階段 | 文件 / 產出內容 | 目前狀態 |
| :--- | :--- | :---: |
| **前置基礎（HW2～HW4）** | 自訂 AXI4-Lite IP、中斷驗證、PetaLinux 純開機、動態掛載驅動 | 已完成驗證 |
| **Specifications（規格書）** | 功能、效能、介面（含 USB 網卡 / Google 試算表）、驗證腳本、限制 | 已定案（第 3 節） |
| **Analysis / Breakdown** | B1～B7 軟硬體模組分工與職責拆解 | 已定案（第 4 節） |
| **Design（設計文件）** | 系統架構圖、統一暫存器映射表、FSM、AoV 流程圖 | 已定案（第 5 節） |
| **Code（程式碼架構與骨架）** | 中文架構關係圖 + `rtl/`、`constraints/`、`tb/`、`driver/`、`app/`、`cloud/` 骨架 | 已建立（第 6 節） |
| **Verification（驗收與加分）** | 期待值 vs. 實測值比較表、PPA 與 `memory #access` 數據 | 待實測回填 |

### 1.3 系統整體方塊圖（B1～B7）

![Zynq-7020 智慧停車場系統架構方塊圖](https://github.com/C111112102/F115112106-SOC_Final/blob/main/image/Gemini_Generated_Image_032236a64547e4b3.jpeg)

> *內部控制補充*：PL 端除圖示主資料流外，**B2（AXI4-Lite Slave Wrapper）** 亦透過內部訊號線連接 **B3（AXI4-Full Master）**，傳遞 `start`、`img_base`、`img_meta` 並回讀 `mem_rd_cnt`（`0x20`）與 `mem_wr_cnt`（`0x24`）。

### 1.4 專案範圍與方案決策紀錄

* **最終定案主題**：智慧停車場車牌辨識與雲端遠端監控系統（兩週 MVP 版）。
* **已放棄之舊構想**：先前評估的「救護車車牌測距」與「H.264 影像壓縮」不納入本專題範圍。
* **網路與雲端簡化定案**：為於兩週內快速落地，網路介面採用 **USB 網卡（`eth1` / `wlan0`，備援板載 `eth0`）**，雲端儲存與遠端指令採用 **Google Sheets + Apps Script Web App**（取代原 Flask + SQLite 伺服器規劃）。

---

## 2. 開發環境與前置基礎 (Environment & Prior Work)

* **硬體平台**：e-elements Zynq-7020 (`xc7z020clg484-1`)
* **硬體工具**：Vivado 2018.3（Windows 環境）
* **嵌入式系統環境**：Windows WSL2（Ubuntu-18.04）搭配常駐 Docker 容器（`plnx_dev`）與 PetaLinux 2018.3
* **Linux 核心版本**：`4.14.0-xilinx-v2018.3`

### 2.1 HW2～HW4 已驗證基礎總覽

| 作業階段 | PS 端（軟體 / 作業系統） | PL 端（硬體 / FPGA） | 本專題沿用之核心能力 |
| :--- | :--- | :--- | :--- |
| **HW2** | 裸機 C 程式、GIC 與 ISR | 自訂 AXI4-Lite IP `myip_v1_0`（`0x43C0_0000`） | 自訂 IP 打包、暫存器讀寫、`IRQ_F2P[0]`（SPI `#61`）觸發與寫 `0x08` 手動清除 |
| **HW3** | PetaLinux 2018.3 產出純開機 `BOOT.BIN` 與 `image.ub` | 維持開機不燒錄 PL 之乾淨狀態 | SD 卡（FAT32）嵌入式 Linux 獨立開機流程（免重編直接沿用） |
| **HW4** | 核心驅動模組 `blink.ko` + 測試程式 | Linux FPGA Manager 動態燒錄 `.bit.bin` | 分離式載入架構、`ioremap()`、GIC SPI `#61` 動態映射與 `miscdevice` 介面 |

---

## 3. Specifications（工程需求規格書 — 兩週 MVP 定案版）

### 3.1 功能需求 (Functional Requirements, FR)

| 編號 | 項目 | 需求說明 |
| :--- | :--- | :--- |
| **FR-01** | 進場感測與硬體中斷 | 車輛壓線（Demo：`SW7` 上升緣）時，PL 端雙級同步並拉高 `IRQ_F2P[0]` 通知 PS 端。 |
| **FR-02** | 車牌影像加速定位 | 針對 `640 × 480` 影像，由 PL 端主動從 DDR3 單次掃描執行 RGB2Gray、Sobel 垂直邊緣（`\|Gx\|`）、二值化與列投影，輸出 `(X_min, X_max, Y_min, Y_max)`。 |
| **FR-03** | 車牌字元辨識（OCR） | PS 端收到完成中斷後，讀取 ROI 座標並裁切車牌區域執行輕量模板比對，輸出車牌字串（無法辨識標記 `UNKNOWN`）。 |
| **FR-04** | 閘門開關與防砸互鎖 | PL 端以硬體邏輯 **`gate_actual_open = gate_open_cmd \| sw6_crush`** 保護，防砸感測（`SW6`）為 `1` 時強制不落閘。 |
| **FR-05** | 雲端紀錄寫入 | B6 透過 USB 網卡以 HTTPS JSON `POST` 至 Google Apps Script（`doPost`），自動新增試算表紀錄。 |
| **FR-06** | 遠端查詢與手動開閘 | 管理員在 Google 試算表 `F1` 填入 `OPEN`；B6 每 2 秒 `GET`（`doGet`）讀取並開閘放行，雲端同步重置 `F1` 為 `CLOSE`。 |

### 3.2 效能與介面需求 (PR / IR / CR)

* **效能目標**：PL 單幀定位 `≤ 15 ms`、現場端到端辨識放行 `≤ 0.5 s`、Google 試算表寫入 `≤ 2 s`、遠端 `F1=OPEN` 開閘響應 `≤ 3 s`、標準測試圖集定位與整牌辨識率 `≥ 90%`（水平傾角 ±30° 內）。
* **硬體介面**：AXI4-Lite Slave（`0x43C0_0000` / `M_AXI_GP0`）、AXI4-Full Master（`S_AXI_HP0` Burst-16）、`IRQ_F2P[0]`（SPI `#61`）、`/dev/parking_io`。
* **網路與雲端**：USB 網卡（`eth1` / `wlan0`，備援板載 `eth0`），搭配 Google Sheets + Apps Script Web App（測試期 `curl` 使用 `-L -k` 處理轉址與憑證）。
* **系統限制**：Zynq-7020 Slice LUTs / BRAM 使用率 `≤ 80%`；防砸安全控制完全獨立於網路與作業系統。

---

## 4. Analysis / Breakdown（系統功能拆解：B1～B7）
### 4.1
| 編號 | 所屬層級 | 模組名稱 | 主要輸入 (Inputs) | 主要輸出 (Outputs) | 核心職責 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **B1** | PL（RTL） | `sensor_gate_ctrl` | `sws_8bits`, `accel_done_pulse`, `gate_open_cmd`, `irq_clr` | `irq_out`, `irq_cause[1:0]`, `gate_actual_open`, `leds_8bits` | 2-FF 同步、雙來源中斷鎖存/清除、防砸 OR 互鎖 |
| **B2** | PL（Wrapper） | `parking_ip_S00_AXI` | AXI4-Lite Bus (`M_AXI_GP0`)、B1/B3/B4 狀態 | 控制脈衝、參數暫存器、中斷清除線 | 暫存器解碼（`0x00`～`0x24`） |
| **B3** | PL（Wrapper） | `axi_master_reader` | AXI4-Full Bus (`S_AXI_HP0`), `start`, `base_addr`, `total_beats` | `pix_valid`, `pix_data`, `frame_done`, `mem_rd_cnt`, `mem_wr_cnt` | Burst-16 讀 DDR3 並統計 `memory #access` |
| **B4** | PL（RTL） | `plate_roi_accel` | `rgb_in[23:0]`, `pix_valid`, `img_w/h`, `frame_done_in` | `roi_xmin/xmax/ymin/ymax`, `accel_busy`, `accel_done_pulse` | RGB2Gray → 2-Line Buffer → Sobel `\|Gx\|` → 列投影 ROI |
| **B5** | PS（Kernel） | `parking_drv.ko` | `/dev/parking_io` 呼叫、`IRQ #61` | `wait_queue` 喚醒、`parking_evt` 結構 | `ioremap`、動態映射 SPI `#61`、ISR 與阻塞讀寫 |
| **B6** | PS（User） | `edge_app.c` | `/dev/parking_io`、DDR3 影像、試算表回應 | 開閘指令、JSON POST、2 秒 GET 輪詢 | 雙執行緒處理 OCR/開閘與遠端輪詢 |
| **B7** | Cloud | Google Sheets + Apps Script | JSON POST / HTTP GET | 試算表紀錄、`{"remote_gate_cmd":"OPEN"\|"CLOSE"}` | 紀錄寫入（`doPost`）與 `F1` 讀後重置（`doGet`） |


### 4.2 訊號與物理資料對照表（電氣型態 vs. 物理意義）

![Zynq-7020 智慧停車場系統架構方塊圖](https://github.com/C111112102/F115112106-SOC_Final/blob/main/image/Gemini_Generated_Image_ef916069ae267baa.jpeg)

| 連線路徑 | 圖上標示 | 電氣 / 資料型態 | 實際物理資料與單位說明 |
| :--- | :--- | :--- | :--- |
| **`SW7 / SW6` → `B1`** | `3.3V 數位電位` | 外部 `LVCMOS33` 直流電位（非同步輸入） | **車輛存在狀態（布林邏輯）**：`0 V`（邏輯 `0`）＝無車／閘下淨空；`3.3 V`（邏輯 `1`）＝`SW7`（`J20`）入口壓線進場 或 `SW6`（`H20`）閘下有車遮擋。*(正式停車場現場需透過光耦合將地感／紅外線 12V/24V 乾接點轉為 3.3V)* |
| **`B1` → `LED0 閘門`** | `3.3V 驅動輸出` | 外部 `LVCMOS33` 直流驅動輸出 | **柵欄機致動狀態**：`0 V`（`LED0` 熄滅）＝落閘；`3.3 V`（`LED0` `M15` 點亮）＝開閘。硬體直接以 `gate_open_cmd \| sw6_crush` 驅動。*(現場實接須經繼電器切換馬達電源)* |
| **`B1` → `B5`** | `IRQ #61 (高位準鎖存)` | 晶片內部 1-bit 事件訊號線（`IRQ_F2P[0]`） | **「有事件發生」的中斷通知**：本身不帶數值，從 `0 → 1` 拉高後保持鎖存，通知 ARM CPU 立刻停下手邊工作；需由 ISR 寫 `0x08[0]=1` 才拉回 `0` |
| **`B4` → `B1`** | `done_irq 單拍脈衝` | FPGA 內部 1-bit 同步脈衝（寬度 1 個 `clk`，100 MHz 下為 `10 ns`） | **單幀運算完成事件**：代表整張影像已掃完且 ROI 座標已穩定鎖存，可觸發 `B1` 拉高 `IRQ #61` |
| **`B2` ↔ `B1`** | `ctrl/clr 脈衝` / `status 位元` | FPGA 內部 1-bit 同步邏輯位元 | **控制命令與狀態旗標**：`start_accel` 與 `irq_clr` 為單拍觸發脈衝；`gate_open_cmd` 為持續位準；回傳之 `irq_cause[1:0]` 區分是「進場」還是「算完」 |
| **`B2` ↔ `B3`** | `位址/計數 (32-bit)` | FPGA 內部 32-bit 無號整數匯流排 | **記憶體位置與存取次數**：`img_base` 為 DDR3 實體起始位址（如 `0x10000000`）；`img_meta` 為影像寬高（像素數）；`mem_rd_cnt` / `mem_wr_cnt` 為實際匯流排讀寫拍數（單位：Beats，用於 PPA `#access` 分析） |
| **`DDR3` ↔ `B3`** | `S_AXI_HP0 (Burst-16 / 64B)` | DDR3 SDRAM 電容位元 ↔ 晶片內部 32-bit AXI4-Full 匯流排 | **原始影像記憶體區塊**：每筆 Burst 連續搬運 `16 × 4 Bytes = 64 Bytes`；每個 32-bit Word 裝 1 顆像素（`0x00RRGGBB`），整張 `640 × 480` 共 `307,200` Words（約 `1.17 MB`） |
| **`B3` → `B4`** | `RGB888 像素 (0–255)` | 24-bit 同步平行串流（搭 `pix_valid` / `frame_done`） | **光的紅／綠／藍亮度取樣值**：由左至右、由上至下逐拍輸入（`R=[23:16]`, `G=[15:8]`, `B=[7:0]`，範圍 `0` 最暗～`255` 最亮），進入 `B4` 後再轉為灰階亮度與垂直邊緣梯度 `\|Gx\|` |
| **`B4` → `B2`** | `ROI 16-bit 座標` | 4 組 16-bit 無號整數（打包進 `0x10`、`0x14`） | **影像平面空間位置（單位：Pixel）**：以左上角 `(0, 0)` 為原點，`X_min/X_max`（`0～639`）與 `Y_min/Y_max`（`0～479`）界定車牌矩形邊界框 |
| **`B2` ↔ `B5`** | `M_AXI_GP0 (32-bit 讀寫)` | 晶片內部 AXI4-Lite 匯流排（基底位址 `0x43C0_0000`） | **控制與狀態暫存器數值**：CPU 以 32-bit 字組讀寫暫存器（`0x00`～`0x24`），包含控制開關、中斷清除、車牌座標、影像位址與記憶體存取次數 |
| **`B5` ↔ `B6`** | `/dev/parking_io (struct)` | RAM 內的二進位結構體（非實體電線，經 `copy_to/from_user` 傳遞） | **事件與命令資料包**：`parking_evt`（20 Bytes：狀態、ROI、讀寫計數）與 `parking_cmd`（12 Bytes：控制位元、DDR 位址、寬高） |
| **`B6` ↔ `B7`** | `HTTPS POST` / `GET` | UTF-8 JSON 純文字封包 → TLS/TCP/IP → USB 網卡電訊號／無線電波 | **業務紀錄與遠端指令**：`POST` 上傳車牌字串、通行狀態、系統辨識耗時（單位：`ms`）；`GET` 回傳雲端 `F1` 儲存格的開關閘控制字串（`"OPEN"` / `"CLOSE"`） |

---

## 5. Design（暫存器映射表、FSM 與 AoV 流程）

### 5.1 統一暫存器映射表（Base: `0x43C0_0000`, `C_S00_AXI_ADDR_WIDTH = 6`）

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

---

## 6. 程式與硬體檔案架構與大致程式碼 (Code Structure & Skeletons)

### 6.1 檔案架構與建置部署關係圖

![程式與硬體檔案架構關係圖（中文版）](https://github.com/C111112102/F115112106-SOC_Final/blob/main/image/Gemini_Generated_Image_e907ef5376a11a76.jpeg)

> *補充說明*：執行 `xsim 模擬驗證` 時，除了圖中箭頭指向的 `tb/tb_parking_ip.v` 與 `golden_model.py` 產出之 `.hex` 檔外，亦會一併載入 `rtl/` 內的 5 個 Verilog 檔案進行模擬驗證。

```text
├── README.md                      # 本技術報告
├── docs/                          # system_arch.png / code_structure.png / BD 與波形截圖
├── rtl/                           # PL 端硬體模組 [B1～B4]
├── constraints/                   # 開發板腳位約束 (.xdc)
├── tb/                            # RTL 模擬測試台
├── driver/                        # Linux 核心驅動模組 [B5] 與 Makefile
├── app/                           # Python 黃金模型、主控 App [B6]、純軟體對照組
└── cloud/                         # Google Apps Script 雲端腳本 [B7]
```

---

### 6.2 `rtl/` — PL 端硬體模組骨架（B1～B4）

#### `rtl/parking_ip_v1_0.v`（Custom IP 頂層 Wrapper）

```verilog
module parking_ip_v1_0 #(
    parameter integer C_S00_AXI_DATA_WIDTH = 32,
    parameter integer C_S00_AXI_ADDR_WIDTH = 6   // 擴增至 6-bit 支援 0x00~0x3F
)(
    // 外部實體腳位與中斷
    input  wire [7:0] sws_8bits,
    output wire [7:0] leds_8bits,
    output wire       irq_out,
    // AXI4-Lite Slave (接 M_AXI_GP0)
    input  wire       s00_axi_aclk, s00_axi_aresetn,
    input  wire [5:0] s00_axi_awaddr, /* ... 其餘標準 AXI4-Lite 訊號 ... */
    // AXI4-Full Master Read (接 S_AXI_HP0)
    output wire [31:0] m00_axi_araddr,
    output wire [7:0]  m00_axi_arlen,
    output wire [2:0]  m00_axi_arsize,
    output wire [1:0]  m00_axi_arburst,
    output wire        m00_axi_arvalid,
    input  wire        m00_axi_arready,
    input  wire [31:0] m00_axi_rdata,
    input  wire        m00_axi_rlast, m00_axi_rvalid,
    output wire        m00_axi_rready
);
    // 內部控制 / 狀態 / 串流連線
    wire        start_pulse, gate_open_cmd, irq_clr_pulse;
    wire        pix_valid, frame_done, accel_busy, accel_done_pulse, gate_actual_open;
    wire [1:0]  irq_cause;
    wire [31:0] img_base, img_meta, pix_data, mem_rd_cnt, mem_wr_cnt;
    wire [15:0] roi_xmin, roi_xmax, roi_ymin, roi_ymax;

    // [B1] 感測同步、雙來源中斷與硬體防砸互鎖
    sensor_gate_ctrl u_b1 (
        .clk(s00_axi_aclk), .rst_n(s00_axi_aresetn),
        .sws_8bits(sws_8bits), .accel_done_pulse(accel_done_pulse),
        .gate_open_cmd(gate_open_cmd), .irq_clr(irq_clr_pulse),
        .irq_out(irq_out), .irq_cause(irq_cause),
        .gate_actual_open(gate_actual_open), .leds_8bits(leds_8bits)
    );

    // [B2] AXI4-Lite Slave 暫存器解碼
    parking_ip_S00_AXI u_b2 ( /* 連接 AXI4-Lite、控制線與 B1/B3/B4 狀態暫存器 */ );

    // [B3] AXI4-Full Master Burst-16 讀圖與 #access 計數
    axi_master_reader #(.BURST_LEN(16)) u_b3 (
        .clk(s00_axi_aclk), .rst_n(s00_axi_aresetn),
        .start(start_pulse), .base_addr(img_base),
        .total_beats(img_meta[15:0] * img_meta),
        .pix_valid(pix_valid), .pix_data(pix_data), .pix_ready(1'b1),
        .frame_done(frame_done), .mem_rd_cnt(mem_rd_cnt), .mem_wr_cnt(mem_wr_cnt),
        .M_AXI_ARADDR(m00_axi_araddr), .M_AXI_ARLEN(m00_axi_arlen),
        .M_AXI_ARSIZE(m00_axi_arsize), .M_AXI_ARBURST(m00_axi_arburst),
        .M_AXI_ARVALID(m00_axi_arvalid), .M_AXI_ARREADY(m00_axi_arready),
        .M_AXI_RDATA(m00_axi_rdata), .M_AXI_RLAST(m00_axi_rlast),
        .M_AXI_RVALID(m00_axi_rvalid), .M_AXI_RREADY(m00_axi_rready)
    );

    // [B4] 車牌 ROI 定位加速器（RGB2Gray -> Sobel -> 列投影）
    plate_roi_accel u_b4 (
        .clk(s00_axi_aclk), .rst_n(s00_axi_aresetn),
        .start(start_pulse), .img_w(img_meta[15:0]), .img_h(img_meta),
        .pix_valid(pix_valid), .rgb_in(pix_data[23:0]), .frame_done_in(frame_done),
        .accel_busy(accel_busy), .accel_done_pulse(accel_done_pulse),
        .roi_xmin(roi_xmin), .roi_xmax(roi_xmax), .roi_ymin(roi_ymin), .roi_ymax(roi_ymax)
    );
endmodule
```

#### `rtl/sensor_gate_ctrl.v`（[B1] 感測中斷與防砸互鎖）

```verilog
module sensor_gate_ctrl (
    input  wire       clk, rst_n,
    input  wire [7:0] sws_8bits,
    input  wire       accel_done_pulse, gate_open_cmd, irq_clr,
    output reg        irq_out,
    output reg  [1:0] irq_cause,        // [0]: SW7, [1]: B4 完成
    output wire       gate_actual_open,
    output wire [7:0] leds_8bits
);
    reg [7:0] sw_d1, sw_d2, sw_d3;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sw_d1 <= 8'd0; sw_d2 <= 8'd0; sw_d3 <= 8'd0;
        end else begin
            sw_d1 <= sws_8bits; sw_d2 <= sw_d1; sw_d3 <= sw_d2;
        end
    end
    wire sw7_posedge = sw_d2[7] & ~sw_d3[7];
    wire sw6_crush   = sw_d2[6];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            irq_out <= 1'b0; irq_cause <= 2'b00;
        end else begin
            if (irq_clr)          begin irq_out <= 1'b0; irq_cause <= 2'b00; end
            if (sw7_posedge)      begin irq_out <= 1'b1; irq_cause[0] <= 1'b1; end
            if (accel_done_pulse) begin irq_out <= 1'b1; irq_cause[1] <= 1'b1; end
        end
    end

    assign gate_actual_open = gate_open_cmd | sw6_crush; // 硬體防砸互鎖
    assign leds_8bits       = {4'b0, irq_out, irq_cause[1], sw6_crush, gate_actual_open};
endmodule
```

#### `rtl/parking_ip_S00_AXI.v`（[B2] AXI4-Lite Slave 暫存器解碼核心）

```verilog
// 標準 AXI4-Lite awready/wready/bvalid/arready/rvalid 交握沿用 HW2 模板
wire       slv_reg_wren = axi_wready && S_AXI_WVALID && axi_awready && S_AXI_AWVALID;
wire [3:0] wr_idx       = axi_awaddr[5:2];
wire [3:0] rd_idx       = axi_araddr[5:2];

always @(posedge S_AXI_ACLK) begin
    if (!S_AXI_ARESETN) begin
        gate_open_cmd <= 1'b0; img_base_addr <= 32'd0;
        img_meta <= {16'd480, 16'd640};
        start_accel_pulse <= 1'b0; irq_clr_pulse <= 1'b0;
    end else begin
        start_accel_pulse <= 1'b0; irq_clr_pulse <= 1'b0; // 單拍脈衝
        if (slv_reg_wren) begin
            case (wr_idx)
                4'h0: begin start_accel_pulse <= S_AXI_WDATA[0]; gate_open_cmd <= S_AXI_WDATA[1]; end
                4'h2: irq_clr_pulse <= S_AXI_WDATA[0]; // 0x08
                4'h6: img_base_addr <= S_AXI_WDATA;    // 0x18
                4'h7: img_meta      <= S_AXI_WDATA;    // 0x1C
                default: ;
            endcase
        end
    end
end

always @(*) begin
    case (rd_idx)
        4'h0: reg_data_out = {30'd0, gate_open_cmd, 1'b0};
        4'h1: reg_data_out = {24'd0, sws_8bits};
        4'h3: reg_data_out = {28'd0, gate_actual_open, accel_busy, irq_cause};
        4'h4: reg_data_out = {roi_xmax, roi_xmin};
        4'h5: reg_data_out = {roi_ymax, roi_ymin};
        4'h6: reg_data_out = img_base_addr;
        4'h7: reg_data_out = img_meta;
        4'h8: reg_data_out = mem_rd_cnt;
        4'h9: reg_data_out = mem_wr_cnt;
        default: reg_data_out = 32'd0;
    endcase
end
```

#### `rtl/axi_master_reader.v`（[B3] AXI4-Full Master Burst-16 讀取與 `#access` 計數）

```verilog
module axi_master_reader #(parameter integer BURST_LEN = 16)(
    input  wire        clk, rst_n, start,
    input  wire [31:0] base_addr, total_beats,
    output wire        pix_valid,
    output wire [31:0] pix_data,
    input  wire        pix_ready,
    output reg         frame_done,
    output reg  [31:0] mem_rd_cnt, mem_wr_cnt,
    output reg  [31:0] M_AXI_ARADDR,
    output wire [7:0]  M_AXI_ARLEN,
    output wire [2:0]  M_AXI_ARSIZE,
    output wire [1:0]  M_AXI_ARBURST,
    output reg         M_AXI_ARVALID,
    input  wire        M_AXI_ARREADY,
    input  wire [31:0] M_AXI_RDATA,
    input  wire        M_AXI_RLAST, M_AXI_RVALID,
    output wire        M_AXI_RREADY
);
    localparam S_IDLE = 2'd0, S_SEND_AR = 2'd1, S_WAIT_R = 2'd2, S_DONE = 2'd3;
    reg [1:0]  state;
    reg [31:0] beats_left;

    assign M_AXI_ARLEN   = BURST_LEN - 1; // 15 -> 16 beats / burst
    assign M_AXI_ARSIZE  = 3'b010;        // 4 Bytes / beat
    assign M_AXI_ARBURST = 2'b01;         // INCR
    assign M_AXI_RREADY  = (state == S_WAIT_R) && pix_ready;
    assign pix_valid     = (state == S_WAIT_R) && M_AXI_RVALID;
    assign pix_data      = M_AXI_RDATA;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE; M_AXI_ARVALID <= 1'b0; frame_done <= 1'b0;
            mem_rd_cnt <= 32'd0; mem_wr_cnt <= 32'd0;
        end else begin
            frame_done <= 1'b0;
            case (state)
                S_IDLE: if (start) begin
                    M_AXI_ARADDR <= base_addr; beats_left <= total_beats;
                    mem_rd_cnt <= 32'd0; M_AXI_ARVALID <= 1'b1; state <= S_SEND_AR;
                end
                S_SEND_AR: if (M_AXI_ARVALID && M_AXI_ARREADY) begin
                    M_AXI_ARVALID <= 1'b0; state <= S_WAIT_R;
                end
                S_WAIT_R: if (M_AXI_RVALID && M_AXI_RREADY) begin
                    mem_rd_cnt <= mem_rd_cnt + 1'b1;
                    if (M_AXI_RLAST) begin
                        if (beats_left <= BURST_LEN) state <= S_DONE;
                        else begin
                            beats_left <= beats_left - BURST_LEN;
                            M_AXI_ARADDR <= M_AXI_ARADDR + (BURST_LEN * 4);
                            M_AXI_ARVALID <= 1'b1; state <= S_SEND_AR;
                        end
                    end
                end
                S_DONE: begin frame_done <= 1'b1; state <= S_IDLE; end
            endcase
        end
    end
endmodule
```

#### `rtl/plate_roi_accel.v`（[B4] 車牌 ROI 定位管線核心）

```verilog
module plate_roi_accel #(
    parameter integer EDGE_TH = 80,
    parameter integer ROW_TH  = 25
)(
    input  wire        clk, rst_n, start, pix_valid, frame_done_in,
    input  wire [15:0] img_w, img_h,
    input  wire [23:0] rgb_in,
    output reg         accel_busy, accel_done_pulse,
    output reg  [15:0] roi_xmin, roi_xmax, roi_ymin, roi_ymax
);
    // Stage 1: 定點數 RGB2Gray
    wire [7:0] gray = (rgb_in*8'd77 + rgb_in[15:8]*8'd150 + rgb_in[7:0]*8'd29) >> 8;

    // Stage 2: 2-Line Buffer (BRAM) + 3x3 滑動視窗 -> Sobel |Gx| (實作時補齊行緩衝)
    wire signed [10:0] gx     = (p02 + (p12 << 1) + p22) - (p00 + (p10 << 1) + p20);
    wire        [10:0] abs_gx = gx[10] ? -gx : gx;
    wire               is_edge = (abs_gx > EDGE_TH);

    // Stage 3: 列邊緣投影統計與邊界框更新
    reg [15:0] x_cnt, y_cnt, row_edge_sum, row_xmin, row_xmax;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            accel_busy <= 1'b0; accel_done_pulse <= 1'b0;
            roi_xmin <= 16'hFFFF; roi_xmax <= 0; roi_ymin <= 16'hFFFF; roi_ymax <= 0;
        end else begin
            accel_done_pulse <= 1'b0;
            if (start) begin
                accel_busy <= 1'b1; x_cnt <= 0; y_cnt <= 0;
                row_edge_sum <= 0; row_xmin <= 16'hFFFF; row_xmax <= 0;
                roi_xmin <= 16'hFFFF; roi_xmax <= 0; roi_ymin <= 16'hFFFF; roi_ymax <= 0;
            end else if (accel_busy && pix_valid) begin
                if (is_edge) begin
                    row_edge_sum <= row_edge_sum + 1'b1;
                    if (x_cnt < row_xmin) row_xmin <= x_cnt;
                    if (x_cnt > row_xmax) row_xmax <= x_cnt;
                end
                if (x_cnt == img_w - 1) begin
                    if (row_edge_sum >= ROW_TH) begin
                        if (y_cnt < roi_ymin)    roi_ymin <= y_cnt;
                        if (y_cnt > roi_ymax)    roi_ymax <= y_cnt;
                        if (row_xmin < roi_xmin) roi_xmin <= row_xmin;
                        if (row_xmax > roi_xmax) roi_xmax <= row_xmax;
                    end
                    x_cnt <= 0; y_cnt <= y_cnt + 1'b1;
                    row_edge_sum <= 0; row_xmin <= 16'hFFFF; row_xmax <= 0;
                end else x_cnt <= x_cnt + 1'b1;
            end
            if (frame_done_in && accel_busy) begin
                accel_busy <= 1'b0; accel_done_pulse <= 1'b1;
            end
        end
    end
endmodule
```

---

### 6.3 `constraints/` — 實體腳位約束骨架

#### `constraints/pin_constraints.xdc`

```xdc
# 註：以下 LED / SW 腳位為沿用前次作業紀錄之參考值，實作前請依實體開發板原理圖最終確認
set_property IOSTANDARD LVCMOS33 [get_ports {leds_8bits[*]}]
set_property PACKAGE_PIN T22 [get_ports {leds_8bits[0]}]
set_property PACKAGE_PIN T21 [get_ports {leds_8bits[1]}]
set_property PACKAGE_PIN U22 [get_ports {leds_8bits[2]}]
set_property PACKAGE_PIN U21 [get_ports {leds_8bits[3]}]
set_property PACKAGE_PIN V22 [get_ports {leds_8bits[4]}]
set_property PACKAGE_PIN W22 [get_ports {leds_8bits[5]}]
set_property PACKAGE_PIN U19 [get_ports {leds_8bits[6]}]
set_property PACKAGE_PIN U14 [get_ports {leds_8bits[7]}]

set_property IOSTANDARD LVCMOS33 [get_ports {sws_8bits[*]}]
set_property PACKAGE_PIN F22 [get_ports {sws_8bits[0]}]
set_property PACKAGE_PIN G22 [get_ports {sws_8bits[1]}]
set_property PACKAGE_PIN H22 [get_ports {sws_8bits[2]}]
set_property PACKAGE_PIN F21 [get_ports {sws_8bits[3]}]
# sws_8bits[4..7] 將於整合階段補齊並與開發板手冊核對
```

---

### 6.4 `tb/` — RTL 模擬測試台骨架

#### `tb/tb_parking_ip.v`

```verilog
`timescale 1ns/1ps
module tb_parking_ip;
    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk; // 100 MHz

    reg  [7:0]  sws = 8'd0;
    wire [7:0]  leds;
    wire        irq_out;
    reg  [31:0] fake_ddr [0:307199]; // 640*480 模擬記憶體

    // TODO: 例化 parking_ip_v1_0 與 AXI4-Lite/Full BFM 模型
    initial begin
        $readmemh("test_plate.hex", fake_ddr); // 讀取 golden_model.py 產出之測試圖
        #50 rst_n = 1;

        // Case 1: 測試 SW7 進場觸發中斷
        #20 sws[7] = 1'b1; #20 sws[7] = 1'b0;
        // -> 確認 irq_out == 1，接著 AXI-Lite 寫 0x08[0]=1 清中斷

        // Case 2: 測試 SW6 防砸車互鎖（軟體關閘時仍強制開閘）
        #20 sws[6] = 1'b1;
        #20 if (leds[0] !== 1'b1) $display("[FAIL] Crush protection failed!");
        else                      $display("[PASS] Crush protection active.");

        // Case 3 & 4: 寫 0x18/0x1C/0x00[0]=1 啟動 B3+B4，等待完成中斷並比對 ROI 與 0x20 讀次數
        // 期待：mem_rd_cnt == 307200, ROI 與 Golden 誤差 <= 2 px
        #1000 $finish;
    end
endmodule
```

---

### 6.5 `driver/` — Linux 核心驅動骨架（B5）

#### `driver/parking_drv.c`（沿用 HW4 動態映射 GIC SPI `#61` 與 `miscdevice`）

```c
#include <linux/module.h>
#include <linux/fs.h>
#include <linux/miscdevice.h>
#include <linux/uaccess.h>
#include <linux/io.h>
#include <linux/interrupt.h>
#include <linux/wait.h>
#include <linux/of.h>
#include <linux/of_irq.h>

#define BASE_ADDR       0x43C00000
#define MAP_SIZE        0x1000
#define HW_SPI_IRQ_ID   61
#define REG_CTRL        0x00
#define REG_IRQ_CLR     0x08
#define REG_STATUS      0x0C
#define REG_ROI_X       0x10
#define REG_ROI_Y       0x14
#define REG_IMG_BASE    0x18
#define REG_IMG_META    0x1C
#define REG_RD_CNT      0x20
#define REG_WR_CNT      0x24

struct parking_evt { u32 status, roi_x, roi_y, rd_cnt, wr_cnt; };
struct parking_cmd { u32 ctrl, img_base, img_meta; };

static void __iomem *base;
static int linux_irq = -1;
static DECLARE_WAIT_QUEUE_HEAD(irq_wq);
static atomic_t irq_flag = ATOMIC_INIT(0);

static irqreturn_t parking_isr(int irq, void *dev_id) {
    iowrite32(0x01, base + REG_IRQ_CLR);
    atomic_set(&irq_flag, 1);
    wake_up_interruptible(&irq_wq);
    return IRQ_HANDLED;
}

static ssize_t parking_read(struct file *f, char __user *buf, size_t len, loff_t *off) {
    struct parking_evt evt;
    if (wait_event_interruptible(irq_wq, atomic_read(&irq_flag) != 0))
        return -ERESTARTSYS;
    atomic_set(&irq_flag, 0);
    evt.status = ioread32(base + REG_STATUS);
    evt.roi_x  = ioread32(base + REG_ROI_X);
    evt.roi_y  = ioread32(base + REG_ROI_Y);
    evt.rd_cnt = ioread32(base + REG_RD_CNT);
    evt.wr_cnt = ioread32(base + REG_WR_CNT);
    return copy_to_user(buf, &evt, sizeof(evt)) ? -EFAULT : sizeof(evt);
}

static ssize_t parking_write(struct file *f, const char __user *buf, size_t len, loff_t *off) {
    struct parking_cmd cmd;
    if (copy_from_user(&cmd, buf, sizeof(cmd))) return -EFAULT;
    if (cmd.img_base) iowrite32(cmd.img_base, base + REG_IMG_BASE);
    if (cmd.img_meta) iowrite32(cmd.img_meta, base + REG_IMG_META);
    iowrite32(cmd.ctrl, base + REG_CTRL);
    return sizeof(cmd);
}

static int map_hw_spi_irq(unsigned int hwirq) {
    struct device_node *np = of_find_compatible_node(NULL, NULL, "arm,cortex-a9-gic");
    struct of_phandle_args oirq;
    int irq = 0;
    if (np) {
        oirq.np = np; oirq.args_count = 3;
        oirq.args[0] = 0; oirq.args[1] = hwirq - 32; oirq.args[2] = IRQ_TYPE_EDGE_RISING;
        irq = irq_create_of_mapping(&oirq);
        of_node_put(np);
    }
    return irq;
}

static const struct file_operations fops = {
    .owner = THIS_MODULE, .read = parking_read, .write = parking_write,
};
static struct miscdevice dev = {
    .minor = MISC_DYNAMIC_MINOR, .name = "parking_io", .fops = &fops, .mode = 0666,
};
// __init: ioremap() -> map_hw_spi_irq(61) -> request_irq() -> misc_register(&dev)
// __exit: misc_deregister() -> free_irq() -> iounmap()
MODULE_LICENSE("GPL");
```

#### `driver/Makefile`

```makefile
obj-m := parking_drv.o

# 於 PetaLinux Docker 容器內執行：
# make -C "$KDIR" M="$PWD" ARCH=arm CROSS_COMPILE="$REAL_PREFIX" modules
```

---

### 6.6 `app/` — 黃金模型、邊緣主程式（B6）與軟體對照組

#### `app/golden_model.py`（轉 `.hex` 與產出標準 ROI 座標）

```python
import cv2, numpy as np

def run_golden(img_path, hex_out="test_plate.hex", edge_th=80, row_th=25):
    bgr = cv2.imread(img_path)
    bgr = cv2.resize(bgr, (640, 480))
    rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)

    # 1. 輸出 32-bit 0x00RRGGBB 格式 .hex 供 Testbench $readmemh 載入
    with open(hex_out, "w") as f:
        for r, g, b in rgb.reshape(-1, 3):
            f.write(f"00{r:02x}{g:02x}{b:02x}\n")

    # 2. 與 RTL B4 完全一致的定點 RGB2Gray + Sobel |Gx| + 列投影
    gray = ((rgb[:,:,0].astype(np.uint32)*77 +
             rgb[:,:,1].astype(np.uint32)*150 +
             rgb[:,:,2].astype(np.uint32)*29) >> 8).astype(np.int32)
    gx = np.abs(cv2.Sobel(gray.astype(np.float32), cv2.CV_32F, 1, 0, ksize=3))
    edges = gx > edge_th

    row_sum = edges.sum(axis=1)
    cand_y = np.where(row_sum >= row_th)[0]
    if len(cand_y) == 0:
        return None
    cand_x = np.where(edges[cand_y, :].any(axis=0))[0]
    return int(cand_x.min()), int(cand_x.max()), int(cand_y.min()), int(cand_y.max())

if __name__ == "__main__":
    print("Golden ROI (xmin, xmax, ymin, ymax):", run_golden("sample_plate.jpg"))
```

#### `app/edge_app.c`（[B6] 雙執行緒主控程式）

```c
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <pthread.h>

#define GAS_URL      "[https://script.google.com/macros/s/YOUR_DEPLOY_ID/exec](https://script.google.com/macros/s/YOUR_DEPLOY_ID/exec)"
#define IMG_DDR_PHYS 0x10000000U

struct parking_evt { uint32_t status, roi_x, roi_y, rd_cnt, wr_cnt; };
struct parking_cmd { uint32_t ctrl, img_base, img_meta; };

static int dev_fd;
static pthread_mutex_t dev_lock = PTHREAD_MUTEX_INITIALIZER;

static void set_gate(int open_flag) {
    struct parking_cmd cmd = { .ctrl = open_flag ? 0x02 : 0x00, .img_base = 0, .img_meta = 0 };
    pthread_mutex_lock(&dev_lock);
    write(dev_fd, &cmd, sizeof(cmd));
    pthread_mutex_unlock(&dev_lock);
}

static void upload_to_gsheet(const char *plate, const char *status, long ms) {
    char cmd[512];
    snprintf(cmd, sizeof(cmd),
        "curl -s -L -k -H \"Content-Type: application/json\" "
        "-d '{\"plate\":\"%s\",\"status\":\"%s\",\"latency_ms\":%ld}' \"%s\" > /dev/null",
        plate, status, ms, GAS_URL);
    system(cmd);
}

static void *poll_remote_thread(void *arg) {
    char buf[128];
    while (1) {
        FILE *fp = popen("curl -s -L -k \"" GAS_URL "\"", "r");
        if (fp) {
            if (fgets(buf, sizeof(buf), fp) && strstr(buf, "OPEN")) {
                set_gate(1); sleep(3); set_gate(0);
            }
            pclose(fp);
        }
        sleep(2);
    }
    return NULL;
}

int main(void) {
    dev_fd = open("/dev/parking_io", O_RDWR);
    if (dev_fd < 0) return 1;

    pthread_t th;
    pthread_create(&th, NULL, poll_remote_thread, NULL);

    struct parking_evt evt;
    while (read(dev_fd, &evt, sizeof(evt)) == sizeof(evt)) {
        if (evt.status & 0x01) { // SW7 進場 -> 啟動 PL 定位
            struct parking_cmd start = { .ctrl = 0x01, .img_base = IMG_DDR_PHYS,
                                         .img_meta = (480U << 16) | 640U };
            pthread_mutex_lock(&dev_lock);
            write(dev_fd, &start, sizeof(start));
            pthread_mutex_unlock(&dev_lock);
        }
        if (evt.status & 0x02) { // B4 完成 -> 讀 ROI / OCR / 上傳 / 開閘
            uint16_t xmin = evt.roi_x & 0xFFFF, xmax = evt.roi_x >> 16;
            uint16_t ymin = evt.roi_y & 0xFFFF, ymax = evt.roi_y >> 16;
            printf("[PL DONE] ROI=(%u,%u)-(%u,%u) mem_rd=%u\n",
                   xmin, ymin, xmax, ymax, evt.rd_cnt);
            // TODO: mmap DDR3 裁切 ROI 並執行字元模板比對取得 plate_str
            upload_to_gsheet("ABC-1234", "IN", 145);
            set_gate(1); sleep(3); set_gate(0);
        }
    }
    close(dev_fd);
    return 0;
}
```

#### `app/sw_baseline.c`（純 ARM 軟體對照組 — 量測加速倍率）

```c
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>

#define W 640
#define H 480

int main(void) {
    uint32_t *rgb  = calloc(W * H, sizeof(uint32_t));
    uint8_t  *gray = calloc(W * H, sizeof(uint8_t));
    struct timespec t0, t1;

    // TODO: 載入測試影像進 rgb[]
    clock_gettime(CLOCK_MONOTONIC, &t0);

    for (int i = 0; i < W * H; i++) {
        uint8_t r = (rgb[i] >> 16) & 0xFF, g = (rgb[i] >> 8) & 0xFF, b = rgb[i] & 0xFF;
        gray[i] = (uint8_t)((r * 77 + g * 150 + b * 29) >> 8);
    }
    // Sobel |Gx| 與列投影掃描計算 ymin/ymax/xmin/xmax (略)

    clock_gettime(CLOCK_MONOTONIC, &t1);
    double ms = (t1.tv_sec - t0.tv_sec) * 1000.0 + (t1.tv_nsec - t0.tv_nsec) / 1e6;
    printf("[SW Baseline] 640x480 latency = %.3f ms\n", ms);
    free(rgb); free(gray);
    return 0;
}
```

---

### 6.7 `cloud/` — Google 試算表雲端腳本（B7）

#### `cloud/apps_script.gs`

```javascript
function doPost(e) {
  var sheet = SpreadsheetApp.getActiveSpreadsheet().getActiveSheet();
  var d = JSON.parse(e.postData.contents);
  sheet.appendRow([new Date(), d.plate || "UNKNOWN", d.status || "IN", d.latency_ms || 0]);
  return ContentService.createTextOutput(JSON.stringify({ result: "success", plate: d.plate }))
                       .setMimeType(ContentService.MimeType.JSON);
}

function doGet(e) {
  var sheet = SpreadsheetApp.getActiveSpreadsheet().getActiveSheet();
  var cmd = sheet.getRange("F1").getValue().toString().trim().toUpperCase();
  if (cmd === "OPEN") {
    sheet.getRange("F1").setValue("CLOSE"); // 讀後重置避免重複開閘
  }
  return ContentService.createTextOutput(
    JSON.stringify({ remote_gate_cmd: cmd === "OPEN" ? "OPEN" : "CLOSE" })
  ).setMimeType(ContentService.MimeType.JSON);
}
```

---

## 7. 驗證與測試報告 (Verification: Expected v.s. Measured)

| 測試項目 | 測試條件 | 期待結果 | 實測結果 | 狀態 |
| :--- | :--- | :--- | :--- | :---: |
| **RTL 雙來源中斷** | 模擬 `SW7` 上升緣 / `accel_done_pulse` | `irq_out` 拉高；寫 `0x08[0]=1` 清零 | `[待模擬填入]` | `[ ]` |
| **RTL 防砸硬體互鎖** | `gate_open_cmd=0`、`SW6=1` | `gate_actual_open` 強制維持 `1` | `[待模擬填入]` | `[ ]` |
| **RTL B4 ROI 座標** | 載入 `golden_model.py` `.hex` | 座標誤差 `≤ 2 px` | `[待模擬填入]` | `[ ]` |
| **RTL B3 `#access`** | 單張 `640 × 480`（Burst-16） | `REG_RD_CNT == 307,200`、`REG_WR_CNT == 0` | `[待模擬填入]` | `[ ]` |
| **USB 網卡與雲端** | `udhcpc` + `curl -L -k` | 成功寫入 Google 試算表 `A:D` | `[待實測]` | `[ ]` |
| **遠端 `F1` 開閘** | `F1` 填 `OPEN` | `≤ 3 s` 現場 LED 亮起並重置 `CLOSE` | `[待實測]` | `[ ]` |

---

## 8. 效能、功耗、面積與記憶體存取分析 (Bonus: PPA & Memory Access)

| 評估指標 | 純 ARM 軟體對照 (`sw_baseline.c`) | 本專案軟硬體協同 (PS + PL) | 備註 |
| :--- | :---: | :---: | :--- |
| **單張定位耗時 (ms)** | `[待實測]` | `[待實測]`（目標 ≤ 15 ms） | 計算加速倍率 |
| **DDR 讀取拍數 (`0x20`)** | 多次掃描原圖與中間陣列 | 預期 `307,200` beats（`19,200` bursts） | Burst-16 單次掃描 |
| **DDR 寫入拍數 (`0x24`)** | 寫回灰階與邊緣圖 | `0` beats | 免寫回中間影像 |
| **Vivado Area / Power** | — | LUT / FF / BRAM `[待填入]`（上限 ≤ 80%） | Power `[x.xx] W` |
