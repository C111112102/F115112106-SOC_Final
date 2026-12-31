# 基於 Zynq-7020 SoC 之智慧停車場車牌辨識、雲端試算表同步與遠端監控系統

> 本報告依據 **PS / PL 軟硬體分層架構**、**「A 方塊」模組規格範本（inputs / outputs / param / method）** 以及 **軟硬體效能基準比較架構（Cold Read / Warm Cache）** 編寫，並完整對齊課程要求之 AXI Wrapper（Master / Slave）、RTL Modules、Linux Kernel Driver（IRQ）與 PPA / Memory `#access` 驗證流程。

---

## 目錄

1. [專案總覽與 PS / PL 軟硬體分層架構](#1-專案總覽與-ps--pl-軟硬體分層架構)
2. [工程需求規格書 (Specifications)](#2-工程需求規格書-specifications)
3. [系統分層拆解與「A 方塊」規格卡 (Analysis / Breakdown)](#3-系統分層拆解與a-方塊規格卡-analysis--breakdown)
4. [詳細設計：暫存器、FSM、流程圖與 API 契約 (Design)](#4-詳細設計暫存器fsm流程圖與-api-契約-design)
5. [專案目錄、建置部署與核心程式碼骨架 (Code Structure)](#5-專案目錄建置部署與核心程式碼骨架-code-structure)
6. [驗證與測試報告 (Verification: Expected vs. Measured)](#6-驗證與測試報告-verification-expected-vs-measured)
7. [Bonus：PS vs. PL 效能分析、PPA 與 Memory `#access`](#7-bonusps-vs-pl-效能分析ppa-與-memory-access)
8. [開源授權合規表與系統限制 / 後續擴充](#8-開源授權合規表與系統限制--後續擴充)

---

## 1. 專案總覽與 PS / PL 軟硬體分層架構

### 1.1 專案簡介與團隊分工

本專案基於 **Xilinx Zynq-7020 SoC（xc7z020clg484-1）**，採軟硬體協同設計（HW/SW Co-design）實作智慧停車場入口車牌定位辨識、硬體防砸安全互鎖、本地離線快取、Google 試算表雲端同步與遠端強制開閘功能。開發流程承襲課程 **HW2（自訂 AXI IP 與中斷）→ HW3（PetaLinux 2018.3 分離式開機）→ HW4（`.ko` 核心模組與 `/dev` 裝置檔）** 基礎，將核心影像定位運算卸載至 PL 端，並在 PS 端保留純軟體對照組以進行量化加速比驗證。

| 組員 | 學號 | 主要負責分層與交付項目 |
| :--- | :--- | :--- |
| [組員 1] | [學號] | PL 硬體層（B1～B4 RTL、Vivado Block Design、XDC 約束、xsim Testbench） |
| [組員 2] | [學號] | PS 核心驅動層與系統整合（B5 `parking_drv.ko`、USB 網卡/DMA 協調、SD 部署） |
| [組員 3] | [學號] | PS 應用與雲端層（B6 `edge_app.c`、`sw_baseline.c`、`golden_model.py`、B7 Apps Script） |

### 1.2 PS / PL 軟硬體分層總圖

下圖依 **軟體堆疊（PS）↔ 匯流排／Hard IP 交界 ↔ 硬體電路（PL Soft IP / 實體介面）** 分層繪製：

```mermaid
flowchart TB
    subgraph CLOUD["外部雲端與實體環境"]
        GS["B7 Google Sheets + Apps Script<br/>(doPost 寫入 / doGet 讀取 F1 控制格)"]
        SW_HW["入口地感 SW7 (J20) / 防砸 SW6 (H20)<br/>3.3V LVCMOS33"]
        LED_HW["閘門輸出 LED0 (M15)<br/>3.3V LVCMOS33"]
        SD_CARD["SD 卡 (FAT32)<br/>測試影像 / BOOT.BIN / image.ub / SQLite"]
    end

    subgraph PS_SW["PS 軟體端 (ARM Cortex-A9 / PetaLinux 2018.3 / Kernel 4.14)"]
        direction TB
        subgraph PS_APP["1. 應用流程層 (User Space)"]
            APP["B6 edge_app.c<br/>自訂主流程 FSM + 多執行緒<br/>(OCR 模板比對 / 開閘計時 / 輪詢)"]
            SW_BASE["sw_baseline.c (對照組)<br/>純 ARM 軟體灰階/Sobel/投影<br/>(正確性與效能比較基準)"]
        end
        subgraph PS_SVC["2. 服務與檔案系統層"]
            NET_SVC["HTTPS JSON 用戶端 (curl)<br/>+ SQLite 離線續傳佇列"]
            VFS["Linux VFS 檔案系統<br/>(Page Cache：Cold Read / Warm Cache)"]
        end
        subgraph PS_DRV["3. Linux 核心驅動層 (Kernel Space)"]
            USB_DRV["USB Host Driver + USB 網卡驅動<br/>(Wi-Fi: cfg80211/mac80211 + rtl8xxxu / rt2800usb<br/>或有線備援: asix / r8152)"]
            ETH_DRV["Ethernet Driver (eth0 備援)"]
            P_DRV["B5 parking_drv.ko (/dev/parking_io)<br/>含 IP 控制、IRQ #61 ISR 與 LED/SW GPIO"]
        end
    end

    subgraph PS_HW["Zynq-7020 PS 硬體周邊與匯流排交界 (Hard IP)"]
        DDR_CTRL["DDR3 Controller (AXI_S)<br/>連續影像緩衝區 (reserved-memory / dma_alloc_coherent)"]
        USB_HIP["USB Host Controller<br/>(Zynq Hard IP)"]
        ETH_HIP["Ethernet MAC Controller<br/>(Zynq Hard IP)"]
    end

    subgraph PL_HW["PL 硬體端 (FPGA Soft IP：parking_ip_v1_0)"]
        direction TB
        B1["B1 sensor_gate_ctrl<br/>LED + SW GPIO AXI<br/>2-FF 同步 / SW7 去彈跳 / IRQ 鎖存 / 硬體防砸互鎖"]
        B2["B2 parking_ip_S00_AXI<br/>AXI-S (AXI4-Lite Slave)<br/>0x43C0_0000 暫存器映射"]
        B3["B3 axi_master_reader<br/>AXI-M (AXI4-Full Master)<br/>Burst-16 / 64B + #access 計數 + 錯誤偵測"]
        B4["B4 plate_roi_accel<br/>車牌 ROI 定位加速器<br/>RGB2Gray -> Sobel |Gx| -> 投影框選"]
    end

    APP --> NET_SVC
    APP --> VFS
    APP --> P_DRV
    SW_BASE --> VFS

    NET_SVC --> USB_DRV
    NET_SVC -.備援.-> ETH_DRV
    VFS <--> SD_CARD

    USB_DRV <--> USB_HIP
    ETH_DRV <--> ETH_HIP
    USB_HIP -- "HTTPS POST/GET" --> GS
    ETH_HIP -. "HTTPS 備援" .-> GS

    P_DRV <-- "M_AXI_GP0 (AXI4-Lite)" --> B2
    B1 -- "IRQ_F2P[0] (SPI #61)" --> P_DRV

    SW_HW --> B1
    B1 --> LED_HW
    B2 <--> B1
    B2 <--> B3
    B2 <--> B4
    B3 <-- "S_AXI_HP0 (AXI4-Full Burst-16)" --> DDR_CTRL
    B3 -- "RGB888 像素串流" --> B4
    B4 -- "done_irq 單拍脈衝" --> B1
```

> **精準硬體歸屬註記**：為清晰對應「軟體堆疊 vs. 實體硬體」分層，本架構將 `USB Host`、`Ethernet MAC` 與 `DDR3 Controller` 獨立標示於 **PS Hard IP 區**。嚴格依 Zynq-7020 矽晶片架構，這三者屬於 **PS 端內建固定硬體周邊（Hard IP）**，並不佔用 PL 邏輯資源（LUT / FF / BRAM）；除非額外透過 EMIO 腳位繞經 PL。真正燒錄於 FPGA 的自訂 Soft IP 為 `parking_ip_v1_0`（B1～B4）。

### 1.3 教學示範分層 vs. 本專案模組映射表

| 分層位置 | 白板示範概念 | 本專案對應模組 | 職責與介面差異說明 |
| :--- | :--- | :--- | :--- |
| **PS — 應用層** | `app 流程`（`FSM 自己`、`CRC32 對照組`） | `B6 edge_app.c` + `sw_baseline.c` | 自訂停車場事件狀態機，並以純 ARM C 實作相同灰階／Sobel／投影演算法作為效能與正確性對照組 |
| **PS — 服務／FS** | `Samba`（`eth driver`、`file sys`） | `HTTPS JSON (curl)` + `SQLite` + `Linux VFS` | 以雲端試算表取代區網 Samba 共享，並以本地 SQLite 與 SD 卡檔案系統達成斷網續傳與測試圖讀取 |
| **PS — USB 驅動** | `USB host drv`（`host driver`） | Linux `USB Host` + USB 網卡驅動 | 預設可透過板載 `eth0` 或外掛 USB 網卡 `.ko` 維持 HW3 `image.ub` 免重編；若採內建驅動之 150Mbps 2.4GHz Wireless-N USB Wi-Fi 網卡（`wlan0`），則需於 PetaLinux Kernel 4.14 開啟 `cfg80211`/`mac80211` 與 `rtl8xxxu`/`rt2800usb` 並重建 `image.ub` |
| **PS — IP 驅動** | `CRC32 driver (Linux)` | `B5 parking_drv.ko`（`/dev/parking_io`） | 透過 `ioremap(0x43C00000)` 映射暫存器、綁定 `IRQ #61` 與 `wait_queue` 喚醒上層（ISR 先讀 `0x0C` 鎖存來源再寫 `0x08` 清除） |
| **PS — GPIO 驅動** | `LED + SW GPIO drv.` | 整合於 `B5 parking_drv.ko`（承接 HW4 `blink.ko`） | 透過暫存器 `0x00`／`0x04` 讀取地感／防砸開關與下達開關閘指令 |
| **PL — Soft IP** | `CRC32 (soft IP)`（`AXI-S` + `AXI-M`） | `parking_ip_v1_0`（`B2` `AXI-S` + `B3` `AXI-M` + `B4`） | `AXI-S` 接收 CPU 設定與回報 ROI／計數；`AXI-M` 主動透過 `S_AXI_HP0` Burst 讀取 DDR3 影像 |
| **PL — GPIO IP** | `LED + SW GPIO AXI` | `B1 sensor_gate_ctrl`（內嵌於 `parking_ip_v1_0`） | 加上 2-FF 同步、`SW7` 計數去彈跳、單次上升緣中斷鎖存與硬體防砸互鎖（`gate_open_cmd \| sw6_crush`） |
| **硬體 — DDR/外設** | `DDR controller (AXI_S)` / `USB host` / `ethernet (Zynq hard IP)` | Zynq PS `DDR3 Controller`、`USB Host`、`GEM (eth0)` | PS 內建硬體控制器；DDR3 透過 `reserved-memory`（`0x1000_0000`）或 `dma_alloc_coherent()` 配置連續非快取緩衝區供 `AXI-M` 讀取 |

---

## 2. 工程需求規格書 (Specifications)

為確保專題在兩週內如期完成並保有工業級設計視野，需求切分為 **Phase 1（本期末 MVP 必達範圍）** 與 **Phase 2（後續擴充／限制說明）**。

### 2.1 功能需求 (Functional Requirements, FR)

| 編號 | 名稱 | Phase 1（本期末 MVP 必達） | Phase 2（後續擴充） | 主要負責層 |
| :--- | :--- | :--- | :--- | :--- |
| **FR-01** | 進場感測與單次中斷 | 以 `SW7` 模擬入口地感；經 2-FF 同步、去彈跳計數與上升緣偵測後拉高 `IRQ #61`，車輛持續停在線上僅觸發 **1 次** | 實體地感線圈／紅外線經光耦合 12V/24V 轉 3.3V，支援雙向 IN / OUT | PL (B1) + PS (B5) |
| **FR-02** | 車牌影像加速定位 | PL 端 `AXI-M` 主動讀取 SD 卡載入 DDR3 之 `640×480` 測試圖，單次管線完成灰階、Sobel `\|Gx\|` 與投影框選輸出 ROI，並支援 AXI 讀取異常偵測回報 | 接 UVC / MIPI-CSI 攝影機即時取像，支援多車與複雜夜間逆光背景 | PL (B3, B4) |
| **FR-03** | 車牌字元辨識 (OCR) | PS 端依 PL 回傳之 ROI 座標裁切小圖，採二值化模板比對輸出標準車牌字串（如 `ABC-1234`） | 輕量 CNN / CRNN 邊緣推論並輸出字元信心度 | PS (B6) |
| **FR-04** | 閘門開關與硬體防砸互鎖 | `LED0` 模擬柵欄機；硬體直接執行 `gate_actual_open = gate_open_cmd \| sw6_crush`，當 `SW6=1` 時軟體或 Linux 當機皆強制維持開閘 | 經繼電器模組驅動實體柵欄馬達 | PL (B1) + PS (B5, B6) |
| **FR-05** | 雲端同步與斷線續傳 | 先寫入本地 SQLite（`synced=0`），再由背景執行緒透過網路 HTTPS POST 至 Google Sheets，收到成功回應才改為 `synced=1` | 支援 MQTTS、≥10,000 筆快取與辨識快照影像上傳 | PS (B6) + Cloud (B7) |
| **FR-06** | 遠端監控與手動開閘 | Google Sheets（或備援 Flask 單頁）顯示紀錄與剩餘車位；`F1` 控制格設為 `OPEN` 後 Zynq 輪詢讀回並自動重置為 `CLOSE` | 多出入口管理儀表板、權限登入與黑名單告警 | PS (B6) + Cloud (B7) |

### 2.2 效能需求 (Performance Requirements, PR)

| 編號 | 指標 | 目標規格 | 驗證方式 |
| :--- | :--- | :--- | :--- |
| **PR-01** | PL 單幀 ROI 定位耗時（`640×480`） | **≤ 15 ms**（100 MHz 時脈下理論 307,200 拍約 3.07 ms，不含匯流排等待） | 硬體時間戳／`clock_gettime` 對照 `sw_baseline.c` |
| **PR-02** | 端到端本地處理至開閘延遲 | **≤ 0.5 s**（SW7 觸發 → PL 定位 → OCR → LED0 點亮） | 板端程式計時紀錄 |
| **PR-03** | 雲端同步上傳延遲 | **≤ 2 s**（網路正常狀況） | POST 發送至收到 HTTP 200 計時 |
| **PR-04** | 遠端開閘響應延遲 | **≤ 3 s**（配合 2 秒輪詢週期） | 修改雲端 `F1` 為 `OPEN` 至 LED0 亮起計時 |
| **PR-05** | 定位與辨識準確率（標準測試集） | 車牌定位率 **≥ 95%**、整牌辨識率 **≥ 90%**（ROI 座標誤差 ≤ 2 px） | `golden_model.py` + `tb_parking_ip.v` + 測試圖集 |

### 2.3 介面與資安需求 (IR / SR)

| 介面類別 | 規格與位址／路徑 | 用途 |
| :--- | :--- | :--- |
| **AXI4-Lite Slave (`AXI-S`)** | `M_AXI_GP0`，基底 `0x43C0_0000`（`ADDR_WIDTH=6`，`0x00`～`0x28`） | CPU 讀寫控制命令、感測狀態、中斷清除、ROI 座標、門檻與計數器 |
| **AXI4-Full Master (`AXI-M`)** | `S_AXI_HP0` 連接 `DDR3 Controller`，32-bit 資料寬度、Burst-16（64B） | PL 主動搬運 DDR3 影像像素並統計 `#access` 與 `RRESP` 狀態 |
| **硬體中斷** | `IRQ_F2P[0]` → GIC `SPI ID #61`（上升緣觸發） | SW7 進場或 B4 運算完成時通知 PS 核心 ISR |
| **Linux 裝置節點** | `/dev/parking_io`（`parking_drv.ko`，權限 `0666`） | 隔離 Kernel/User Space，提供 `open` / `read`（阻塞等待）/ `write` |
| **外部網路與雲端** | USB 網卡（`wlan0` / `eth1`，備援板載 `eth0`）+ HTTPS JSON（UTF-8） | `POST` 上傳紀錄、`GET` 查詢 `F1` 開閘指令（Google Apps Script Webhook） |
| **控制安全 (SR-01)** | 本地安全不依賴網路 | 斷網或伺服器異常時現場辨識與 B1 防砸互鎖仍獨立正常運作；TLS 1.2+ 憑證驗證與稽核日誌列 Phase 2 |

### 2.4 驗證腳本與限制 (VR / CR)

- **VR-01 自動化驗證規劃**：
  - **演算法與 RTL 層**：`app/golden_model.py` 匯出標準 `.hex` 像素與 ROI 答案 → `tb/tb_parking_ip.v` 自動驗證去彈跳、防砸互鎖、ROI 誤差、`mem_rd_cnt` 與 `RRESP != OKAY` 錯誤旗標。
  - **Linux 與系統層**：測試腳本驗證 `/dev/parking_io` 讀寫與 `/proc/interrupts` 計數、確認 `evt.status` 能正確區分 `SW7` 與 `done`、拔網路線觸發 2 次進場後復線補傳、遠端開閘復位與 Cold Read / Warm Cache 基準量測。
- **CR-01 硬體資源限制**：Zynq-7020 PL 端 Slice LUTs（53,200）與 BRAM Tile（140）使用率皆需 **≤ 80%**。
- **CR-02 影像、記憶體與腳位限制**：
  - 影像固定為 4-Byte 對齊 RGB（`0x00RRGGBB`），`640×480` 單幀共 `1,228,800 Bytes`（`1.17 MiB`）；測試車牌水平傾角建議 ≤ ±30°。
  - DDR3 影像緩衝區（如 `0x1000_0000`）須於 Device Tree 以 `reserved-memory`（`no-map`）保留，或直接改由驅動端 `dma_alloc_coherent()` 動態取得實體位址，避免被 Linux OS 配置覆蓋。
  - **腳位核對提醒**：筆記本曾紀錄兩組板卡腳位（早期 ZedBoard `T22~U14 / F22~M15`，與後續修正高科大開發板 `LED0=M15`、`SW6=H20`、`SW7=J20`），本報告採後者（`LVCMOS33`），合成前須與實體板卡電路圖再次確認。

---

## 3. 系統分層拆解與「A 方塊」規格卡 (Analysis / Breakdown)

> **工程規範說明**：本節僅負責「功能切分與方塊介面規格」，運算量、Memory `#access` 與 PPA 效能評估統一置於 **第 7 節**（設計後分析）。

### 3.1 迭代式設計紀錄 (Spec → Breakdown v1 → Design → Breakdown v2)

- **Breakdown v1**：僅切分基礎影像定位與 GPIO 中斷，未將「資料搬移」與「暫存器控制」分離，也未訂定門檻參數暫存器。
- **Design 回溯修正（定稿為 v2）**：
  1. **控制面／資料面解耦**：拆分出 `B2`（AXI-S Slave）與 `B3`（AXI-M Master），避免高頻 Burst 搬運阻塞控制讀寫，並獨立統計 `mem_rd_cnt` 與 `axi_err`。
  2. **硬體安全與去彈跳完善**：將 `B1` 防砸邏輯獨立於 Linux 與影像管線之外；`SW7` 加入參數化去彈跳計數器，`SW6` 僅做 2-FF 同步不延遲以確保立即防砸。
  3. **擴充位址寬度與門檻對齊**：`C_S00_AXI_ADDR_WIDTH` 由 `4` 擴增為 `6`，ROI 拆為 `0x10`/`0x14` 避免 `640×480` 座標溢位，並補齊 `0x28 REG_THRESH`（定義 Sobel 飽和截斷至 8-bit `0～255`，與 OpenCV `convertScaleAbs` 一致）。
  4. **消除中斷與執行緒競態**：修正 `B5` ISR 為「先讀 `0x0C` 鎖存來源，再寫 `0x08` 清除」；修正 `B6` 讀寫鎖分離，避免阻塞式 `read()` 鎖死遠端開閘 `write()`。

### 3.2 各層「A 方塊」規格卡（External Interface vs. Internal Spec）

#### 【PL 硬體層】`parking_ip_v1_0`（Soft IP）

**B1 — `sensor_gate_ctrl`（感測去彈跳、中斷鎖存與硬體防砸互鎖 / LED+SW GPIO AXI）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : clk, rst_n, sws_8bits[7:0],           │
│          accel_done_pulse, gate_open_cmd,      │
│          irq_clr                               │
│ outputs: irq_out (IRQ_F2P[0]), irq_cause[1:0], │
│          gate_actual_open, leds_8bits[7:0]     │
├─────────────────── 內部規格 ───────────────────┤
│ param  : DEBOUNCE_CYC = 2_000_000 (20ms@100MHz,│
│          模擬可覆寫調小), SW7=地感[7], SW6=[6] │
│ method : 1) 2-FF 同步消除亞穩態 + SW7 計數去彈 │
│             跳與上升緣偵測 (SW6 不延遲保即時)  │
│          2) 雙來源中斷鎖存(寫 0x08 清除；新    │
│             事件優先於清除，防同拍遺失)        │
│          3) 硬體組合互鎖：open | sw6_crush     │
└────────────────────────────────────────────────┘
```

**B2 — `parking_ip_S00_AXI`（AXI-S：AXI4-Lite Slave Wrapper）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : S_AXI_ACLK, S_AXI_ARESETN, AW/W/AR    │
│          通道、B1/B3/B4 狀態與計數/ROI 回報    │
│ outputs: S_AXI_B/R 通道、start_accel_pulse,    │
│          irq_clr_pulse, gate_open_cmd,         │
│          img_base, img_meta, thresh_cfg        │
├─────────────────── 內部規格 ───────────────────┤
│ param  : C_S00_AXI_DATA_WIDTH = 32,            │
│          C_S00_AXI_ADDR_WIDTH = 6 (0x00~0x3F), │
│          Base Addr = 0x43C0_0000               │
│ method : 以 awaddr[5:2] / araddr[5:2] 解碼     │
│          0x00~0x28 共 11 個暫存器；start 與    │
│          irq_clr 實作為單拍自清除脈衝          │
└────────────────────────────────────────────────┘
```

**B3 — `axi_master_reader`（AXI-M：AXI4-Full Master DMA Wrapper）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : clk, rst_n, start, base_addr[31:0],   │
│          total_beats[31:0], pix_ready,         │
│          M_AXI_ARREADY, M_AXI_RDATA[31:0],     │
│          M_AXI_RRESP[1:0], M_AXI_RLAST,        │
│          M_AXI_RVALID                          │
│ outputs: M_AXI_ARADDR/LEN/SIZE/BURST/ARVALID,  │
│          M_AXI_RREADY, pix_valid, pix_data,    │
│          frame_done, axi_err, mem_rd_cnt,      │
│          mem_wr_cnt                            │
├─────────────────── 內部規格 ───────────────────┤
│ param  : BURST_LEN = 16 (最大 ARLEN = 15),     │
│          ARSIZE = 3'b010 (4B/beat, 64B/burst), │
│          ARBURST = 2'b01 (INCR)                │
│ method : total_beats 由頂層於 start 時鎖存     │
│          img_w * img_h；每拍 RVALID&&RREADY    │
│          累加 mem_rd_cnt 並逐拍檢查 RRESP；    │
│          發 AR 前截斷避免跨 4KB 邊界且支援尾段 │
│          動態 ARLEN；純讀串流 mem_wr_cnt = 0   │
└────────────────────────────────────────────────┘
```

**B4 — `plate_roi_accel`（車牌 ROI 定位核心加速器）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : clk, rst_n, start, img_w[15:0],       │
│          img_h[15:0], pix_valid, rgb_in[23:0], │
│          frame_done_in, edge_th[7:0],          │
│          row_th[15:0]                          │
│ outputs: accel_busy, accel_done_pulse,         │
│          roi_xmin/xmax/ymin/ymax [15:0]        │
├─────────────────── 內部規格 ───────────────────┤
│ param  : EDGE_TH (預設 80，0~255，由 0x28 調), │
│          ROW_TH (預設 25，由 0x28 調整),       │
│          Max Width = 1280 (預設 640×480)       │
│ method : 單次管線掃描 (Single-pass Streaming)：│
│          1) 定點灰階：(R*77+G*150+B*29)>>8     │
│          2) 2 條 BRAM Line Buffer + 3×3 Sobel   │
│             垂直梯度 |Gx| 飽和截斷至 8-bit     │
│             (0~255，對齊 OpenCV) 後二值化      │
│          3) 逐列統計邊緣點數，>=ROW_TH 則更新  │
│             X/Y min/max，整幀結束鎖存並發脈衝  │
└────────────────────────────────────────────────┘
```

#### 【PS 核心驅動層】Kernel Space

**B5 — `parking_drv.ko`（字元裝置驅動：IP 控制 + IRQ + GPIO）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : IRQ_F2P[0] (SPI #61)、User Space      │
│          write(parking_cmd)、AXI 0x04~0x24     │
│ outputs: /dev/parking_io、read(parking_evt)、  │
│          AXI 0x00/0x08/0x18/0x1C/0x28 寫入     │
├─────────────────── 內部規格 ───────────────────┤
│ param  : BASE_ADDR = 0x43C0_0000,              │
│          MAP_SIZE = 0x1000, mode = 0666,       │
│          DMA_BUF: dma_alloc_coherent 動態配置  │
│          (或 DT reserved-memory: 0x1000_0000)  │
│ method : 1) ioremap + of_irq 動態映射 SPI #61  │
│          2) ISR 先讀 0x0C 並於 spinlock 下累加 │
│             至 pending_status，再寫 0x08 清除  │
│             並喚醒 wait_queue (防遺失來源)     │
│          3) read() 阻塞等待不持有 write_lock， │
│             確保 write() 不受阻塞且即時可達    │
└────────────────────────────────────────────────┘
```

**網路與 USB 驅動子層（Kernel 內建 / 模組）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : 板載 RJ45 / USB Wi-Fi 或有線網卡封包  │
│ outputs: eth0 (預設免重編) / wlan0 / eth1 介面 │
├─────────────────── 內部規格 ───────────────────┤
│ param  : 150Mbps 2.4GHz Wireless-N (Wi-Fi 4)   │
│          cfg80211/mac80211 + rtl8xxxu/rt2800usb│
│          (外掛 .ko 或重編 image.ub；備援 eth0) │
│ method : 透過 Zynq PS USB Host / GEM Hard IP   │
│          提供 TCP/IP 連網能力給 curl 與遠端網頁│
└────────────────────────────────────────────────┘
```

#### 【PS 應用與雲端層】User Space + Cloud

**B6 — `edge_app.c`（邊緣主控流程 + 多執行緒 + 離線快取）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : /dev/parking_io (evt)、SD 測試影像、  │
│          雲端 GET {"remote_gate_cmd"}          │
│ outputs: /dev/parking_io (cmd)、本地 SQLite、  │
│          HTTPS POST JSON (plate/status/ms)     │
├─────────────────── 內部規格 ───────────────────┤
│ param  : IMG_W=640, IMG_H=480,                 │
│          GATE_OPEN_SEC=3, POLL_INTERVAL_SEC=2, │
│          GAS_URL (Apps Script Webhook)         │
│ method : 三執行緒解耦 (write_mutex 僅保護寫入  │
│          指令，不跨阻塞 read() 避免死鎖)：     │
│          T1：自訂 FSM (等IRQ->啟PL->OCR->寫DB  │
│              ->開閘3秒->關閘)                  │
│          T2：背景掃描 SQLite synced=0 自動補傳 │
│          T3：每 2s 輪詢雲端 F1 控制格遠端開閘  │
└────────────────────────────────────────────────┘
```

**對照組 — `sw_baseline.c`（純 ARM 軟體基準）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : SD 測試影像檔 (320×240 / 640×480 /    │
│          1280×720)、drop_caches 模式旗標       │
│ outputs: roi_xmin/xmax/ymin/ymax、             │
│          CalcTime / TotalTime / CPU% 峰值      │
├─────────────────── 內部規格 ───────────────────┤
│ param  : 與 B4 完全一致之定點權重、Sobel 飽和  │
│          截斷 (0~255) 與 EDGE_TH / ROW_TH 門檻 │
│ method : 純 CPU 迴圈執行 RGB2Gray、Sobel |Gx|  │
│          與逐列投影；使用 CLOCK_MONOTONIC 量測 │
│          純運算與含 I/O 總時間，作為加速比基準 │
└────────────────────────────────────────────────┘
```

**B7 — Google Sheets + Apps Script（免架站雲端後端）**
```text
┌─────────────────── 外部介面 ───────────────────┐
│ inputs : HTTPS POST JSON、瀏覽器檢視與修改 F1  │
│ outputs: HTTPS JSON 回應 (result /             │
│          remote_gate_cmd)、試算表紀錄列 A:D    │
├─────────────────── 內部規格 ───────────────────┤
│ param  : 欄位 A1=時間戳記 B1=車牌 C1=狀態      │
│          D1=辨識耗時(ms)；F1=OPEN/CLOSE 控制格 │
│ method : doPost(e) appendRow 新增紀錄；        │
│          doGet(e) 讀取 F1，若為 OPEN 立即重置  │
│          回 CLOSE 避免重複觸發開閘             │
└────────────────────────────────────────────────┘
```

### 3.3 訊號與物理資料對照表（電氣型態 vs. 物理意義）

| 連線路徑 | 介面／型態 | 實際物理資料與單位說明 |
| :--- | :--- | :--- |
| **`SW7 / SW6` → `B1`** | `LVCMOS33` 3.3V 非同步電位 | 車輛存在布林狀態：`0 V`＝無車／淨空；`3.3 V`＝`SW7(J20)` 壓線（去彈跳確認）或 `SW6(H20)` 遮擋（立即防砸） |
| **`B1` → `LED0`** | `LVCMOS33` 3.3V 驅動輸出 | 柵欄致動狀態：`0 V`＝落閘；`3.3 V`＝開閘（`gate_open_cmd \| sw6_crush`） |
| **`B1` → `B5`** | `IRQ_F2P[0]`（1-bit 高位準鎖存） | 事件通知訊號（不帶數值），觸發 ARM 停下手邊工作；ISR 先讀 `0x0C` 後寫 `0x08[0]=1` 拉回 `0` |
| **`B4` → `B1`** | 1-bit 同步單拍脈衝（100 MHz 下 `10 ns`） | 單幀影像定位完成且 ROI 座標已穩定鎖存 |
| **`DDR3` ↔ `B3`** | 32-bit `S_AXI_HP0` Burst-16（64B） | 原始影像區塊：1 Word = 1 像素（`0x00RRGGBB`），`640×480` 共 `307,200` Words |
| **`B3` → `B4`** | 24-bit `RGB888` 同步串流 | 紅／綠／藍亮度取樣值（`0` 最暗～`255` 最亮），搭 `pix_valid` / `frame_done` |
| **`B4` → `B2`** | 4×16-bit 無號整數 | 影像像素平面座標（`X`: 0～639，`Y`: 0～479，左上角為原點） |
| **`B2` ↔ `B5`** | 32-bit `M_AXI_GP0`（`0x43C0_0000`） | 控制位元、狀態旗標（含 `axi_err`）、ROI、DDR 基底位址、門檻與 `#access` 讀寫計數 |
| **`B5` ↔ `B6`** | RAM 內 C `struct`（`copy_to/from_user`） | `parking_evt`（20 Bytes）與 `parking_cmd`（16 Bytes） |
| **`B6` ↔ `B7`** | UTF-8 JSON over HTTPS | 業務紀錄字串、耗時（`ms`）與遠端開關閘命令（`"OPEN"` / `"CLOSE"`） |

---

## 4. 詳細設計：暫存器、FSM、流程圖與 API 契約 (Design)

### 4.1 統一暫存器映射表（`C_S00_AXI_ADDR_WIDTH = 6`，基底 `0x43C0_0000`）

| Offset | 名稱 | R/W | 欄位定義與用途說明 |
| :--- | :--- | :--- | :--- |
| **`0x00`** | `REG_CTRL` | R/W | `bit[0]`：`start_accel`（單拍脈衝啟動 B3/B4）；`bit[1]`：`gate_open_cmd`（1=開閘、0=關閘） |
| **`0x04`** | `REG_SENSOR_SW` | R | `bit[7:0]`：`sws_8bits`（`bit[7]`=SW7 入口地感，`bit[6]`=SW6 閘下防砸） |
| **`0x08`** | `REG_IRQ_CLR` | W | `bit[0]`：寫 `1` 產生單拍清除脈衝，降回 `irq_out` 與 `irq_cause` |
| **`0x0C`** | `REG_STATUS` | R | `bit[0]`：`irq_sw7`；`bit[1]`：`irq_done`；`bit[2]`：`accel_busy`；`bit[3]`：`gate_actual_open`；`bit[4]`：`axi_err`（B3 偵測 `RRESP != OKAY` 鎖存，下次 `start` 清除） |
| **`0x10`** | `REG_ROI_X` | R | `[15:0]`：`X_min`；`[31:16]`：`X_max`（水平邊界，單位 px） |
| **`0x14`** | `REG_ROI_Y` | R | `[15:0]`：`Y_min`；`[31:16]`：`Y_max`（垂直邊界，單位 px） |
| **`0x18`** | `REG_IMG_BASE` | R/W | DDR3 原始影像實體起始位址（需 **64-Byte 對齊**；位於 `reserved-memory` 或由 `dma_alloc_coherent()` 取得） |
| **`0x1C`** | `REG_IMG_META` | R/W | `[15:0]`：`img_width`（預設 `640`）；`[31:16]`：`img_height`（預設 `480`）；頂層於 `start` 時鎖存 `total_beats = W × H` |
| **`0x20`** | `REG_RD_CNT` | R | Memory `#access`：B3 讀取 DDR3 總拍數（`RVALID && RREADY`） |
| **`0x24`** | `REG_WR_CNT` | R | Memory `#access`：B3 寫回 DDR3 總拍數（純讀串流架構固定為 `0`） |
| **`0x28`** | `REG_THRESH` | R/W | `[7:0]`：`edge_th`（預設 `80`，`0～255`，對應 Sobel `\|Gx\|` 飽和截斷後強度）；`[23:8]`：`row_th`（預設 `25`）；`[31:24]`：保留為 `0` |

> `0x00`～`0x08` 沿用 HW2/HW4 暫存器習慣；`0x28` 為 v2 補齊之可調門檻暫存器（未寫入時保留預設值 `80` / `25`）。

### 4.2 FSM 狀態機設計

#### （1）PL 端 B3 `AXI-M` Master FSM（Burst-16 讀取 DDR3）

```mermaid
flowchart TD
    START([開始]) --> S_IDLE[S_IDLE]
    S_IDLE -->|"start_pulse == 1<br/>鎖存 img_base / total_beats / rd_cnt=0 / err_flag=0"| S_CFG_LATCH
    S_CFG_LATCH -->|"計算 cur_beats (尾段與 4KB 邊界截斷)<br/>araddr, arlen=cur_beats-1, arsize=2, arburst=INCR"| S_AR_REQ
    S_AR_REQ -->|"!(arvalid && arready)"| S_AR_REQ
    S_AR_REQ -->|"arvalid && arready<br/>arvalid=0, rready=1"| S_R_BURST
    S_R_BURST -->|"rvalid && rready && !rlast<br/>送 RGB888 至 B4, rd_cnt++<br/>若 rresp != OKAY 則逐拍鎖存 err_flag=1"| S_R_BURST
    S_R_BURST -->|"rvalid && rready && rlast<br/>若 rresp != OKAY 亦鎖存 err_flag=1<br/>addr += cur_beats*4, beats_left -= cur_beats"| S_CHECK_DONE
    S_CHECK_DONE -->|"err_flag == 1"| S_ERROR
    S_CHECK_DONE -->|"err_flag == 0 && beats_left > 0"| S_AR_REQ
    S_CHECK_DONE -->|"err_flag == 0 && beats_left == 0"| S_DONE_IRQ
    S_DONE_IRQ -->|"發單拍 frame_done"| S_IDLE
    S_ERROR -->|"維持 REG_STATUS[4]=1 並發異常通知脈衝"| S_IDLE
```

#### （2）PS 端 B6 `edge_app.c` 主流程 FSM（執行緒 `T1`，對應白板「`FSM 自己`」）

```mermaid
stateDiagram-v2
    [*] --> A_WAIT_IRQ
    A_WAIT_IRQ --> A_TRIG_PL : read() 回傳 evt.status & 0x01 (irq_sw7)<br/>寫入 img_base/meta/thresh + start=1
    A_TRIG_PL --> A_WAIT_DONE : 阻塞等待 read()
    A_WAIT_DONE --> A_ERR_ABORT : read() 回傳 evt.status & 0x10 (axi_err)
    A_ERR_ABORT --> A_WAIT_IRQ : 記錄異常日誌，不開閘
    A_WAIT_DONE --> A_OCR_CROP : read() 回傳 evt.status & 0x02 (irq_done)<br/>讀取 ROI (0x10/0x14) 與 rd_cnt (0x20)
    A_OCR_CROP --> A_LOG_SQLITE : mmap DDR3 裁切 ROI<br/>字元模板比對產出車牌字串
    A_LOG_SQLITE --> A_OPEN_GATE : 本地寫入 SQLite (synced=0)<br/>不等待網路以免卡閘門
    A_OPEN_GATE --> A_WAIT_CLOSE : write() ctrl=0x02 (LED0 亮)
    A_WAIT_CLOSE --> A_WAIT_IRQ : 放行 3 秒後 write() ctrl=0x00<br/>(實際落閘仍受 PL 防砸 SW6 保護)
```

### 4.3 端到端資料與控制流程 (AoV Flowchart)

```mermaid
flowchart LR
    N0["SW7 壓線 (3.3V 上升緣)"] --> N1["B1 2-FF 同步、去彈跳並鎖存 IRQ #61"]
    N1 --> N2["B5 ISR 先讀 0x0C 鎖存，再寫 0x08 清中斷並喚醒 T1"]
    N2 --> N3["T1 (B6) 寫 0x18/0x1C/0x28 與 0x00[0]=1"]
    N3 --> N4["B3 走 S_AXI_HP0 Burst-16 讀 DDR3"]
    N4 --> N5["B4 單次管線計算 ROI 並發 done_irq"]
    N5 --> N6["T1 (B6) 讀 ROI 座標 → 裁切 OCR"]
    N6 --> N7["寫入本地 SQLite (synced=0)"]
    N6 --> N8["寫 0x00[1]=1 開閘 (B1 防砸互鎖)"]
    N7 -. "非同步掃描" .-> N9["T2：USB/eth0 POST 補傳"]
    N9 --> N10["B7 Google Sheets"]
    N10 -. "每 2 秒 GET F1=OPEN" .-> N11["T3：寫 0x00[1]=1 遠端開閘 (B1 防砸)"]
```

### 4.4 API 契約定義（供人工維護與 AI 精準產碼）

| 介面邊界 | 函式／結構／URL 契約 | 說明 |
| :--- | :--- | :--- |
| **B5 ↔ B6** | `struct parking_evt { uint32_t status, roi_x, roi_y, rd_cnt, wr_cnt; };` | 20 Bytes，`read()` 阻塞返回；`status` 為 ISR 預先鎖存之 bitmask（`[0]`=SW7、`[1]`=done、`[4]`=axi_err） |
| **B5 ↔ B6** | `struct parking_cmd { uint32_t ctrl, img_base, img_meta, thresh_cfg; };` | 16 Bytes，`write()` 先更新非零之 BASE/META/THRESH，最後寫入 `ctrl (0x00)` |
| **B6 → B7 (POST)** | `{"plate":"ABC-1234","status":"IN","latency_ms":145}` | 回傳 `{"result":"success","plate":"ABC-1234"}` |
| **B6 ← B7 (GET)** | `GET <GAS_URL>` | 回傳 `{"remote_gate_cmd":"OPEN" \| "CLOSE"}`（讀後自動重置 `F1`） |
| **OpenCV Golden 對 PL** | `cv2.cvtColor` → `(77R+150G+29B)>>8`；`cv2.convertScaleAbs(cv2.Sobel(dx=1,ksize=3))` → `min(abs((p02+2p12+p22)-(p00+2p10+p20)), 255)` | 飽和截斷至 `0～255`，與 `0x28 edge_th[7:0]` 精準對齊（容許 ±2 px 誤差） |

---

## 5. 專案目錄、建置部署與核心程式碼骨架 (Code Structure)

### 5.1 目錄架構（13 個核心檔案，標示 PS / PL 所屬分層）

```text
zynq7020-smart-parking/
├── rtl/                                # [PL Soft IP 層]
│   ├── parking_ip_v1_0.v               # 頂層包裝 (連接 B1~B4、W*H 乘法鎖存與 AXI 埠)
│   ├── sensor_gate_ctrl.v              # B1：去彈跳、IRQ #61 鎖存、硬體防砸互鎖
│   ├── parking_ip_S00_AXI.v            # B2：AXI-S (AXI4-Lite Slave 0x00~0x28)
│   ├── axi_master_reader.v             # B3：AXI-M (AXI4-Full Master Burst-16)
│   └── plate_roi_accel.v               # B4：RGB2Gray + Sobel |Gx| (飽和 8-bit) + 投影 ROI
├── constraints/                        # [PL 腳位約束]
│   └── pin_constraints.xdc             # LED0(M15)、SW6(H20)、SW7(J20) LVCMOS33
├── tb/                                 # [RTL 模擬驗證]
│   └── tb_parking_ip.v                 # 讀 .hex 測試圖驗證去彈跳、ROI、防砸、異常與 mem_rd_cnt
├── driver/                             # [PS Kernel 驅動層]
│   ├── parking_drv.c                   # B5：/dev/parking_io + IRQ #61 + 0x00~0x28
│   └── Makefile                        # PetaLinux 2018.3 Docker 交叉編譯設定
├── app/                                # [PS 應用層 & 基準驗證]
│   ├── edge_app.c                      # B6：主流程 FSM + SQLite + HTTPS 多執行緒
│   ├── sw_baseline.c                   # 對照組：純 ARM 軟體運算 + Cold/Warm 計時
│   └── golden_model.py                 # Python OpenCV 產生 .hex 與標準 ROI 答案
├── cloud/                              # [雲端服務層]
│   └── apps_script.gs                  # B7：Google Sheets doPost / doGet 腳本
└── docs/                               # 模擬波形、Block Design、PPA 報表與架構圖
```

### 5.2 核心程式碼骨架節錄

#### PL 端 `sensor_gate_ctrl.v`（B1：去彈跳 + GPIO + 防砸互鎖）
```verilog
module sensor_gate_ctrl #(
    parameter integer DEBOUNCE_CYC = 2_000_000  // 預設 20 ms @ 100 MHz；模擬可覆寫調小
)(
    input  wire       clk, rst_n,
    input  wire [7:0] sws_8bits,
    input  wire       accel_done_pulse,
    input  wire       gate_open_cmd,
    input  wire       irq_clr,
    output reg        irq_out,
    output reg  [1:0] irq_cause,         // [0]: SW7 觸發, [1]: B4 完成/異常通知
    output wire       gate_actual_open,
    output wire [7:0] leds_8bits
);
    // 1) 2-FF 同步消除亞穩態
    reg [7:0] sw_d1, sw_d2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin sw_d1 <= 8'b0; sw_d2 <= 8'b0; end
        else        begin sw_d1 <= sws_8bits; sw_d2 <= sw_d1; end
    end

    // 2) SW7 參數化計數去彈跳與上升緣偵測（車輛停留不重複觸發）
    localparam integer DB_W = (DEBOUNCE_CYC > 1) ? $clog2(DEBOUNCE_CYC) : 1;
    reg [DB_W-1:0] db_cnt;
    reg            sw7_stable, sw7_stable_d1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            db_cnt        <= {DB_W{1'b0}};
            sw7_stable    <= 1'b0;
            sw7_stable_d1 <= 1'b0;
        end else begin
            sw7_stable_d1 <= sw7_stable;
            if (sw_d2[7] == sw7_stable) begin
                db_cnt <= {DB_W{1'b0}};
            end else if (db_cnt == DEBOUNCE_CYC - 1) begin
                sw7_stable <= sw_d2[7];
                db_cnt     <= {DB_W{1'b0}};
            end else begin
                db_cnt <= db_cnt + 1'b1;
            end
        end
    end

    wire sw7_posedge = sw7_stable & ~sw7_stable_d1;
    wire sw6_crush   = sw_d2[6];  // 防砸感測僅經 2-FF 同步，不加延遲確保立即保開

    // 3) 中斷鎖存：irq_clr 置前、新事件置後，確保同拍有新事件時不會被吃掉
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            irq_out <= 1'b0; irq_cause <= 2'b00;
        end else begin
            if (irq_clr)          begin irq_out <= 1'b0; irq_cause <= 2'b00; end
            if (sw7_posedge)      begin irq_out <= 1'b1; irq_cause[0] <= 1'b1; end
            if (accel_done_pulse) begin irq_out <= 1'b1; irq_cause[1] <= 1'b1; end
        end
    end

    // -----------------------------------------------------------------
    // 硬體防砸互鎖與 LED 狀態輸出 (對應高科大 Zynq-7020 開發板腳位)
    //   leds_8bits[0] (M15 / LED0) : gate_actual_open (閘門實際開關狀態)
    //   leds_8bits[1] (L15 / LED1) : sw6_crush        (防砸感測觸發指示)
    //   leds_8bits[2] (P16 / LED2) : irq_cause[1]     (B4 影像定位完成)
    //   leds_8bits[3] (J16 / LED3) : irq_out          (硬體中斷 IRQ #61)
    //   leds_8bits[7:4]            : 保留 (預設 0)
    // -----------------------------------------------------------------
    assign gate_actual_open = gate_open_cmd | sw6_crush;
    assign leds_8bits       = {4'b0, irq_out, irq_cause[1], sw6_crush, gate_actual_open};
endmodule
```

#### PL 端 `parking_ip_S00_AXI.v`（B2：AXI-S 暫存器解碼核心）
```verilog
wire       slv_reg_wren = axi_wready && S_AXI_WVALID && axi_awready && S_AXI_AWVALID;
wire [3:0] wr_idx       = axi_awaddr[5:2]; // C_S00_AXI_ADDR_WIDTH = 6
wire [3:0] rd_idx       = axi_araddr[5:2];

always @(posedge S_AXI_ACLK) begin
    if (!S_AXI_ARESETN) begin
        gate_open_cmd <= 1'b0; img_base_addr <= 32'h1000_0000;
        img_meta <= {16'd480, 16'd640}; thresh_cfg <= {8'd0, 16'd25, 8'd80};
        start_accel_pulse <= 1'b0; irq_clr_pulse <= 1'b0;
    end else begin
        start_accel_pulse <= 1'b0;
        irq_clr_pulse     <= 1'b0;
        if (slv_reg_wren) begin
            case (wr_idx)
                4'h0: begin start_accel_pulse <= S_AXI_WDATA[0]; gate_open_cmd <= S_AXI_WDATA[1]; end
                4'h2: irq_clr_pulse <= S_AXI_WDATA[0]; // 0x08
                4'h6: img_base_addr <= S_AXI_WDATA;    // 0x18 (64B 對齊)
                4'h7: img_meta      <= S_AXI_WDATA;    // 0x1C [15:0]=W,=H
                4'hA: thresh_cfg    <= S_AXI_WDATA;    // 0x28 [7:0]=edge_th(0~255), [23:8]=row_th
                default: ;
            endcase
        end
    end
end
```

#### PL 端 `axi_master_reader.v`（B3：AXI-M Burst-16 讀取、4KB 邊界保護與逐拍錯誤偵測）
```verilog
// 狀態定義對齊 4.2 FSM：S_IDLE, S_CFG_LATCH, S_AR_REQ, S_R_BURST, S_CHECK_DONE, S_DONE_IRQ, S_ERROR
wire [12:0] beats_to_4k = (13'd4096 - {1'b0, cur_addr[11:0]}) >> 2;
wire [31:0] max_burst   = (beats_left < BURST_LEN) ? beats_left : BURST_LEN;
wire [7:0]  next_beats  = (max_burst < {19'd0, beats_to_4k}) ? max_burst[7:0] : beats_to_4k[7:0];

assign M_AXI_ARLEN   = cur_beats - 8'd1; // 正常為 15 (16 Beats)，尾段或跨 4KB 邊界時動態截斷
assign M_AXI_ARSIZE  = 3'b010;           // 4 Bytes / beat
assign M_AXI_ARBURST = 2'b01;            // INCR
assign M_AXI_RREADY  = (state == S_R_BURST) && pix_ready;
assign pix_valid     = (state == S_R_BURST) && M_AXI_RVALID;
assign pix_data      = M_AXI_RDATA;

// 在 S_R_BURST 逐拍統計與錯誤偵測（非僅檢查 RLAST）：
// if (M_AXI_RVALID && M_AXI_RREADY) begin
//     mem_rd_cnt <= mem_rd_cnt + 1'b1;
//     if (M_AXI_RRESP != 2'b00) err_flag <= 1'b1;
// end
// (未用之 AXI 寫通道 AW/W/B 請於頂層 Tie-off；mem_wr_cnt 固定輸出 32'd0)
```

#### PS 端 `parking_drv.c`（B5：核心驅動節錄 — 先讀狀態再清中斷 + 讀寫鎖分離）
```c
#define BASE_ADDR     0x43C00000
#define REG_CTRL      0x00
#define REG_IRQ_CLR   0x08
#define REG_STATUS    0x0C
#define REG_ROI_X     0x10
#define REG_ROI_Y     0x14
#define REG_IMG_BASE  0x18
#define REG_IMG_META  0x1C
#define REG_RD_CNT    0x20
#define REG_WR_CNT    0x24
#define REG_THRESH    0x28

static DEFINE_SPINLOCK(irq_lock);
static DEFINE_MUTEX(write_lock);
static u32 pending_status = 0;

static irqreturn_t parking_isr(int irq, void *dev_id) {
    unsigned long flags;
    u32 st;

    /* 1) 先讀取硬體狀態，避免先寫 0x08 把 irq_cause 清成 0 */
    st = ioread32(base + REG_STATUS);

    /* 2) 在 spinlock 保護下以 bitmask 累加鎖存，防止連續中斷覆蓋 */
    spin_lock_irqsave(&irq_lock, flags);
    pending_status |= (st & 0x13U); /* bit[0]=SW7, bit[1]=done, bit[4]=axi_err */
    atomic_set(&irq_flag, 1);
    spin_unlock_irqrestore(&irq_lock, flags);

    /* 3) 最後才寫入 0x08 清除硬體中斷線並喚醒等待中的 read() */
    iowrite32(0x01, base + REG_IRQ_CLR);
    wake_up_interruptible(&irq_wq);
    return IRQ_HANDLED;
}

/* read():  wait_event_interruptible(irq_wq, atomic_read(&irq_flag) != 0);
 *          不持有 write_lock（避免阻塞 T3 遠端開閘）；於 spin_lock_irqsave 下
 *          原子取出 evt.status = pending_status 並歸零 pending_status / irq_flag，
 *          再讀 ROI_X/Y、RD_CNT/WR_CNT 透過 copy_to_user() 回傳。
 * write(): 僅鎖定 write_lock，copy_from_user() 後若 BASE/META/THRESH 非零先更新，
 *          最後才寫入 REG_CTRL (0x00) 啟動加速器或切換閘門。
 * 記憶體:  建議於 probe/init 以 dma_alloc_coherent() 配置連續非快取影像緩衝區，
 *          或確認 Device Tree 已用 reserved-memory (no-map) 保留 0x1000_0000。 */
```

#### 雲端 `apps_script.gs`（B7：Google Sheets Webhook）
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
  if (cmd === "OPEN") sheet.getRange("F1").setValue("CLOSE"); // 讀後重置避免重複開閘
  return ContentService.createTextOutput(JSON.stringify({ remote_gate_cmd: cmd === "OPEN" ? "OPEN" : "CLOSE" }))
                       .setMimeType(ContentService.MimeType.JSON);
}
```

### 5.3 分離式開機與掛載流程（沿用 HW3 / HW4 已驗證環境）

1. **SD 卡（FAT32）檔案清單**：`BOOT.BIN` + `image.ub` + `parking_final.bit.bin`（Vivado `bootgen` 轉出）+ `parking_drv.ko` + `edge_app` + `sw_baseline` + 測試影像集。
   * **預設免重編模式**：使用板載 `eth0` 或外掛 USB 網卡 `.ko` 驅動時，直接沿用 HW3 之 `image.ub`，無須重編核心。
   * **內建 Wi-Fi 驅動模式（選用）**：若選用需核心內建支援之 USB Wi-Fi 網卡，須於 `petalinux-config -c kernel` 啟用 `cfg80211`/`mac80211` 與對應晶片驅動（`rtl8xxxu`/`rt2800usb`），重建並更新 SD 卡內的 `image.ub`。
2. **板端載入指令**：
   ```bash
   # 1) 動態燒錄 PL Bitstream（必須先於 insmod，避免存取未就緒之 0x43C0_0000）
   mkdir -p /lib/firmware
   cp /mnt/parking_final.bit.bin /lib/firmware/
   echo 0 > /sys/class/fpga_manager/fpga0/flags
   echo parking_final.bit.bin > /sys/class/fpga_manager/fpga0/firmware

   # 2) 掛載 Linux 核心驅動並確認裝置檔與中斷
   insmod /mnt/parking_drv.ko
   ls -l /dev/parking_io
   cat /proc/interrupts | grep parking

   # 3) 執行主程式與基準測試
   /mnt/edge_app
   ```

---

## 6. 驗證與測試報告 (Verification: Expected vs. Measured)

| 測試項目 | 對應需求 / 分層 | 預期結果 (Expected) | 實測結果 (Measured) | 狀態 |
| :--- | :--- | :--- | :--- | :--- |
| **V-01 入口地感去彈跳與中斷來源** | FR-01 / B1+B5 | `SW7` 撥上抖動後長停，去彈跳濾除抖動且 `read()` 僅喚醒 **1 次**，`evt.status & 0x01 == 1` | `[待實測]` | ⏳ |
| **V-02 RTL vs. Golden ROI 比對** | FR-02 / B3+B4 | `640×480` 測試圖 ROI 座標誤差 ≤ `2 px`；`mem_rd_cnt = 307,200`、`mem_wr_cnt = 0` | `[待實測]` | ⏳ |
| **V-03 硬體防砸安全互鎖** | FR-04 / B1 | `SW6=1` 時軟體寫 `0x00=0x00`，`LED0` 仍維持點亮；切回 `0` 才熄滅 | `[待實測]` | ⏳ |
| **V-04 OCR 字元辨識測試集** | FR-03 / B6 | 5～10 張標準測試圖整牌辨識率 ≥ `90%` | `[待實測]` | ⏳ |
| **V-05 斷網離線續傳** | FR-05 / B6+B7 | 拔網路線進場 2 次現場正常開閘；插回後 Google Sheets 自動補齊 2 列 | `[待實測]` | ⏳ |
| **V-06 遠端手動強制開閘** | FR-06 / B6+B7 | 試算表 `F1` 改 `OPEN` → ≤ `3 s` 開發板 `LED0` 亮起（含 `T1` 阻塞等車期間仍可即時寫入）且 `F1` 重置為 `CLOSE` | `[待實測]` | ⏳ |
| **V-07 AXI 讀取異常防護** | FR-02 / B3+B5 | `xsim` 注入 `RRESP=2'b10 (SLVERR)` 時，`B3` 進入 `S_ERROR` 且 `REG_STATUS[4]=1`，不卡死 FSM | `[待實測]` | ⏳ |

---

## 7. Bonus：PS vs. PL 效能分析、PPA 與 Memory `#access`

### 7.1 多規模效能對比表（對齊簡報架構：Cold Read / Warm Cache）

> 參考課堂示範的 `1KB / 1MB / 50MB` 多量級比較方式，本專案以三組影像解析度量級進行對比（拍數均為 Burst-16 整數倍），並同時區分 **Cold Read（冷讀取）** 與 **Warm Cache（暖快取）** 兩種 Linux 檔案系統狀態：
> * **Cold Read**：測試前執行 `sync && echo 3 > /proc/sys/vm/drop_caches`，強制走實體 SD/USB I/O，反映真實啟動總延遲。
> * **Warm Cache**：資料已在 Linux Page Cache 中重複執行，排除儲存裝置 I/O 瓶頸，檢視真實運算差距。

| 測試規模（解析度 / 檔案大小） | 快取情境 | 評估指標 | PS 純軟體對照組 (`sw_baseline.c`) | PL 硬體加速 (`parking_ip_v1_0`) | 加速倍率 / 降幅 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **小：`320×240` (0.29 MiB / 4,800 bursts)** | Cold Read | CalcTime / TotalTime / CPU% 峰值 | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` |
| **小：`320×240` (0.29 MiB / 4,800 bursts)** | Warm Cache | CalcTime / TotalTime / CPU% 峰值 | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` |
| **中：`640×480` (1.17 MiB / 19,200 bursts，基準)** | Cold Read | CalcTime / TotalTime / CPU% 峰值 | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` |
| **中：`640×480` (1.17 MiB / 19,200 bursts，基準)** | Warm Cache | CalcTime / TotalTime / CPU% 峰值 | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` |
| **大：`1280×720` (3.52 MiB / 57,600 bursts，選測)** | Cold Read | CalcTime / TotalTime / CPU% 峰值 | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` |
| **大：`1280×720` (3.52 MiB / 57,600 bursts，選測)** | Warm Cache | CalcTime / TotalTime / CPU% 峰值 | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` / `[待實測]` / `[待實測]` | `[待實測]` |

> 量測方法建議：時間使用 C 函式 `clock_gettime(CLOCK_MONOTONIC, ...)` 分段包夾「純運算區段（`CalcTime`）」與「含讀檔＋搬運＋運算區段（`TotalTime`）」；`CPU % 峰值` 可搭配執行期間解析 `/proc/stat` 或 `top -b -d 0.1` 取樣。

### 7.2 Memory `#access` 分析（`640×480` 單幀基準）

| 指標項目 | 理論推算值（`AXI-M` 32-bit, Burst-16） | 硬體暫存器實測值 | 說明 |
| :--- | :--- | :--- | :--- |
| **單幀原始影像總位元組** | `640 × 480 × 4 Bytes = 1,228,800 Bytes` (1.17 MiB) | — | 每像素 4-Byte 對齊（`0x00RRGGBB`） |
| **AXI Read Beats (`0x20 REG_RD_CNT`)** | `307,200` beats | `[待實測]` | 每拍 4 Bytes，單次串流讀完（100 MHz 下純運算約 3.072 ms） |
| **AXI Read Burst 交易次數** | `307,200 ÷ 16 = 19,200` bursts | `[待實測]` | 每次 Burst-16 = 64 Bytes（整除無殘拍且不跨 4KB 邊界） |
| **AXI Write Beats (`0x24 REG_WR_CNT`)** | `0` beats | `[待實測]` | 灰階與邊緣全於 BRAM Line Buffer 內消化，不寫回 DDR3 |

### 7.3 Hard PPA：Area & Power（Vivado Implementation Report）

| 資源／功耗項目 | Zynq-7020 總量上限 | 實測使用量 | 使用率 / 評估 |
| :--- | :--- | :--- | :--- |
| **Slice LUTs** | `53,200` | `[待實測]` | `[待實測]` %（限制 ≤ 80%） |
| **Slice Registers (FF)** | `106,400` | `[待實測]` | `[待實測]` % |
| **Block RAM Tile** | `140` | `[待實測]` | `[待實測]` %（限制 ≤ 80%） |
| **DSP48E1** | `220` | `[待實測]` | `[待實測]` % |
| **Total On-Chip Power** | — | `[待實測]` W | PS 動態 + PL 邏輯功耗 |

---

## 8. 開源授權合規表與系統限制 / 後續擴充

### 8.1 軟體與函式庫授權盤點

| 元件／工具 | 授權類型 | 合規注意事項 |
| :--- | :--- | :--- |
| Linux Kernel 4.14 & `parking_drv.ko` | **GPL-2.0** | 驅動需宣告 `MODULE_LICENSE("GPL")`，衍生核心模組散布時須留意開源義務 |
| SQLite（本地斷網快取） | **Public Domain** | 無著作權限制，可自由嵌入應用層 |
| curl / OpenSSL（HTTPS 傳輸） | **curl (MIT-like) / Apache-2.0** | 保留版權聲明即可 |
| Python OpenCV（僅主機端 Golden Model） | **Apache-2.0** | 未打包進開發板執行環境，僅用於產生測試 `.hex` 與標準答案 |
| 本專案自撰 RTL / App / Apps Script | 自訂（課程專題） | 建議於 Repo 補上 `LICENSE` 檔明確授權 |

### 8.2 系統限制與 Phase 2 擴充規劃

- **DDR3 記憶體保留與快取一致性（Cache Coherency）**：若使用固定位址 `0x1000_0000`，須先於 Device Tree 設定 `reserved-memory`（`no-map`）防止 Linux 配置覆蓋；更標準作法是在 `parking_drv.ko` 呼叫 `dma_alloc_coherent()` 動態取得非快取連續實體位址並寫入 `0x18 REG_IMG_BASE`，確保 PL 不會讀到 CPU 快取前的舊資料。
- **USB Wi-Fi 驅動與連線管理**：預設沿用 HW3 `image.ub` 搭配板載 `eth0` 或外掛 USB 網卡 `.ko` 免重編開機。若採用 150Mbps 2.4GHz Wireless-N (Wi-Fi 4) USB Wi-Fi 網卡並需核心內建驅動，須先確認 `lsusb` 晶片 ID（常見如 Realtek `0bda:8176`/`0bda:8179` 或 Ralink `148f:5370`），於 `petalinux-config -c kernel` 啟用 `cfg80211`/`mac80211` 及對應驅動（`rtl8xxxu` / `rt2800usb`）並重建 `image.ub`。
- **後續擴充項目**：整合 UVC / MIPI-CSI 實體攝影機（`/dev/video*` V4L2 管線）、光耦合繼電器接駁實體柵欄馬達、TLS 1.2+ 憑證驗證（取代除錯階段之 `curl -k`）、Watchdog 與雙向 IN/OUT 車位計數。
