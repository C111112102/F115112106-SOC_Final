# Zynq-7020 智慧停車場車牌辨識與雲端資料管理系統

> **Project:** Zynq-7020 Smart Parking Lot License Plate Recognition and Cloud Database System  
> **Platform:** Xilinx Zynq-7020 SoC  
> **Document status:** System specification draft  
> **注意：** 本文件中的暫定參數僅供系統規劃。開發板型號、攝影機介面、網路介面、軟體版本及效能數值，須經實際硬體確認與測試後才能定案。

---

## 1. 專案概述（Project Overview）

本專案以 Xilinx Zynq-7020 SoC 為核心，建立智慧停車場車牌辨識與網路資料管理系統。系統透過攝影機擷取車輛影像，執行影像前處理、車牌區域偵測及 OCR（Optical Character Recognition）文字辨識，再將車牌、事件類型、時間及辨識分數等資料，透過網路傳送至遠端 API 與資料庫，供管理者透過網頁查詢。

系統採用 PS（Processing System）與 PL（Programmable Logic）協同設計。PS 的 ARM Cortex-A9 執行 Embedded Linux，負責應用程式、影像辨識流程、時間管理及網路傳輸；PL 可實作影像前處理等硬體加速功能，並透過 AXI 介面與 PS 溝通。

### 1.1 系統目標

1. 擷取停車場入口或出口的車輛影像。
2. 偵測影像中的車牌區域。
3. 將車牌影像轉換為車牌文字。
4. 記錄車輛進場或離場事件及時間。
5. 將辨識資料透過網路上傳至遠端資料庫。
6. 提供網頁查詢車輛紀錄。
7. 處理低信心辨識、重複偵測及網路中斷等情況。

### 1.2 系統範圍與第一階段目標

第一階段以「車牌辨識 → 產生事件資料 → 網路上傳 → 資料庫寫入 → 網頁查詢」為主要驗收流程。

車輛離場辨識、停車時間計算、多攝影機整合、車牌影像雲端保存及進階硬體加速，列為後續擴充功能。若只有入口攝影機，系統只能確認進場事件，不能單靠入口影像推定離場時間。

---

## 2. 系統整體架構（System Architecture）

```text
                         ┌────────────────────┐
                         │       Camera       │
                         │   車輛影像擷取      │
                         └─────────┬──────────┘
                                   │ Image Data
                                   ▼
┌─────────────────────────────────────────────────────────────┐
│                       Zynq-7020 SoC                          │
│                                                             │
│  ┌──────────────────────────┐   AXI   ┌───────────────────┐ │
│  │           PL             │◄────────►│        PS         │ │
│  │   Programmable Logic     │          │ ARM Cortex-A9     │ │
│  │                          │          │ Embedded Linux   │ │
│  │  - Image Input           │          │                   │ │
│  │  - RGB to Gray (optional)│          │ - Camera Control  │ │
│  │  - Sobel (optional)      │          │ - OpenCV          │ │
│  │  - Image Acceleration    │          │ - Plate Detection │ │
│  │                          │          │ - OCR             │ │
│  └──────────────────────────┘          │ - Timestamp       │ │
│                                        │ - JSON Packaging  │ │
│  ┌──────────────────────────┐          │ - HTTP/HTTPS      │ │
│  │       DDR Memory         │◄────────►│ - Error Handling  │ │
│  │ Linux / Image Buffer     │          └─────────┬─────────┘ │
│  └──────────────────────────┘                    │           │
└──────────────────────────────────────────────────┼───────────┘
                                                   │ Ethernet
                                                   ▼
                                      ┌────────────────────────┐
                                      │ Router / Internet      │
                                      └───────────┬────────────┘
                                                  │ HTTPS
                                                  ▼
                                      ┌────────────────────────┐
                                      │ API Server             │
                                      │ Authentication / API   │
                                      └───────────┬────────────┘
                                                  │
                                                  ▼
                                      ┌────────────────────────┐
                                      │ Cloud Database         │
                                      │ parking_events         │
                                      └───────────┬────────────┘
                                                  │ Query
                                                  ▼
                                      ┌────────────────────────┐
                                      │ Web Management UI      │
                                      │ 車輛紀錄查詢            │
                                      └────────────────────────┘
```

### 2.1 PS 與 PL 工作分配

| 區域 | 執行平台 | 工作內容 | 狀態 |
|---|---|---|---|
| Linux 系統 | PS | 作業系統、程序管理、檔案系統 | 必要 |
| 攝影機控制 | PS 或 PL | 依攝影機介面與驅動程式決定 | 待確認 |
| RGB 灰階轉換 | PS 或 PL | 影像前處理 | 可先用 PS 驗證，後續可移至 PL |
| Sobel 邊緣偵測 | PS 或 PL | 邊緣特徵擷取 | 可選硬體加速 |
| 車牌偵測 | PS | 車牌位置定位 | 第一階段建議 |
| OCR | PS | 車牌字元辨識 | 第一階段建議 |
| 時間與事件管理 | PS | 事件時間、去重與資料封裝 | 必要 |
| 網路上傳 | PS | TCP/IP、HTTPS、API Client | 必要 |
| 資料庫與網頁 | 遠端伺服器 | 資料儲存與查詢 | 必要 |

**設計原則：** 第一階段先在 PS/Linux 完成可運作的端到端流程，再評估哪些影像運算值得移至 PL。不得在尚未完成 RTL 與量測前，宣稱 PL 已提供特定加速效果。

---

## 3. 硬體平台規格（Hardware Specification）

### 3.1 SoC 主要元件

| 名稱 | 全名 | 定義／用途 |
|---|---|---|
| Zynq-7020 | Zynq-7000 SoC device | 整合 ARM 處理系統與 FPGA 可程式化邏輯 |
| PS | Processing System | Zynq 內的處理系統 |
| PL | Programmable Logic | Zynq 內的可程式化邏輯 |
| ARM Cortex-A9 | ARM processor core | 執行 Linux 與使用者應用程式 |
| DDR | Double Data Rate memory | 儲存 Linux、程式及影像資料 |
| SD Card | Secure Digital Card | 可作為開機媒介及儲存裝置，依板卡設計決定 |
| UART | Universal Asynchronous Receiver/Transmitter | 串列終端輸出，用於 Linux console 與除錯 |
| Ethernet MAC/PHY | Ethernet controller / Physical Layer | 提供有線網路連線，需確認開發板是否具備相應 PHY 與接頭 |
| AXI | Advanced eXtensible Interface | PS、PL IP 與記憶體控制器之間的介面協定 |
| AXI4-Lite | AXI4-Lite interface | 適合控制暫存器讀寫 |
| AXI4-Stream | AXI4-Stream interface | 適合連續串流資料傳輸 |
| AXI DMA | AXI Direct Memory Access | 在串流介面與記憶體間搬移資料，可依設計需求使用 |
| IRQ | Interrupt Request | 硬體或周邊向處理器提出中斷請求 |

### 3.2 開發板待確認項目

| 項目 | 必須確認的內容 |
|---|---|
| 開發板型號 | 例如 PYNQ-Z2、ZedBoard、ALINX AX7020 或其他板卡 |
| FPGA Part | 實際 Zynq device 型號與封裝 |
| DDR | 容量、資料寬度、時脈與接線 |
| SD | 是否支援 SD 開機及 SDIO 介面 |
| Ethernet | 10/100/1000 Mbps 能力、PHY 型號、RJ45 接頭及驅動 |
| Camera | USB、MIPI CSI-2、DVP 或其他介面 |
| UART | UART 控制器、板上 USB-UART 晶片及 console 接腳 |
| Boot Mode | SD、QSPI、JTAG 或其他支援模式 |

不得只因 SoC 型號為 Zynq-7020，就假設開發板一定有 RJ45、特定攝影機接頭或相同 DDR 配置。

---

## 4. Embedded Linux 系統規格（Linux System Specification）

### 4.1 Linux 系統架構

PS 的 ARM Cortex-A9 執行 Embedded Linux。Linux 負責硬體資源管理、驅動程式、網路協定堆疊及使用者應用程式。

建議使用 AMD/Xilinx PetaLinux 工具建立系統映像；也可依課程環境使用其他相容的嵌入式 Linux 建置方式。

```text
┌─────────────────────────────────────────────┐
│               User Applications             │
│  parking_app / OpenCV / OCR / HTTP Client   │
├─────────────────────────────────────────────┤
│              User Space Libraries           │
│       libc / OpenCV / TLS / Network API     │
├─────────────────────────────────────────────┤
│                 Linux Kernel                │
│  Process / Memory / Network / V4L2 / Driver │
├─────────────────────────────────────────────┤
│              Device Tree                    │
│     描述 CPU、DDR、UART、Ethernet、PL IP     │
├─────────────────────────────────────────────┤
│          Bootloader and Boot Image          │
│              FSBL / U-Boot                  │
├─────────────────────────────────────────────┤
│             Zynq-7020 Hardware              │
│                 PS + PL                     │
└─────────────────────────────────────────────┘
```

### 4.2 Linux 開機元件定義

| 元件 | 全名／定義 | 功能 |
|---|---|---|
| BootROM | Boot Read-Only Memory | 晶片內部初始開機程式，依 Boot Mode 載入後續映像 |
| FSBL | First Stage Boot Loader | 初始化必要硬體並載入後續開機元件 |
| U-Boot | Universal Boot Loader | 載入 Linux Kernel、Device Tree 及開機參數 |
| Linux Kernel | Linux 核心 | 管理處理器、記憶體、驅動程式、程序及網路 |
| Device Tree | Hardware Description | 描述硬體設備、位址、中斷及連線關係 |
| Root File System | 根檔案系統 | 提供 `/bin`、`/etc`、`/lib`、`/dev` 等系統目錄 |
| Kernel Module | 核心模組 | 可載入或卸載的核心功能或驅動程式 |
| User Space | 使用者空間 | 執行車牌辨識、資料處理及網路上傳程式 |
| BOOT.BIN | Boot image | 常見包含 FSBL、FPGA bitstream（若需要）及 U-Boot 等開機元件 |
| image.ub | Linux image container | PetaLinux 常見的核心、Device Tree 與 RootFS 封裝映像，實際依設定而定 |

### 4.3 建置流程

1. 確認開發板型號及官方 BSP。
2. 安裝與 Vivado 版本相容的 PetaLinux 工具及必要主機套件。
3. 在 Vivado 建立硬體設計並產生 XSA。
4. 建立 PetaLinux 專案或由 BSP 建立專案。
5. 匯入 XSA 硬體描述。
6. 設定 Kernel、Device Tree、RootFS 與開機媒介。
7. 編譯 PetaLinux 系統。
8. 產生開機映像並依板卡流程寫入 SD Card 或其他開機媒介。
9. 設定開發板 Boot Mode。
10. 透過 UART console 觀察開機訊息並登入 Linux。
11. 測試網路、儲存裝置及攝影機驅動。
12. 部署車牌辨識與資料上傳應用程式。

### 4.4 Linux 驗收項目

| 測試編號 | 測試內容 | 驗收方式 |
|---|---|---|
| LNX-01 | Linux 開機 | 可進入 login prompt 或 shell |
| LNX-02 | CPU 識別 | 可讀取 `/proc/cpuinfo` |
| LNX-03 | 記憶體 | 可讀取 `/proc/meminfo` |
| LNX-04 | 儲存裝置 | 可確認 SD 或其他儲存裝置掛載狀態 |
| LNX-05 | UART Console | 可輸入命令並取得輸出 |
| LNX-06 | Ethernet | 網路介面可啟用並取得 IP |
| LNX-07 | 網路連線 | 可依網路環境測試 Gateway、DNS 或 API |
| LNX-08 | PL IP（若使用） | Linux 可存取對應驅動或 UIO 裝置 |

---

## 5. 影像輸入規格（Image Input Specification）

### 5.1 影像參數

| 參數 | 符號 | 定義 | 單位 | 初始值／狀態 |
|---|---|---|---|---|
| Image Width | `IMG_W` | 影像水平像素數 | pixel | 640，暫定 |
| Image Height | `IMG_H` | 影像垂直像素數 | pixel | 480，暫定 |
| Frame Rate | `FPS` | 每秒影像張數 | frame/s | 30，暫定 |
| Color Depth | `BPP` | 每像素位元數 | bit/pixel | 24，RGB888 暫定 |
| Color Format | — | 像素色彩格式 | — | RGB888，待確認 |
| Frame Index | `frame_id` | 影格序號 | count | 從 0 或 1 遞增 |
| Pixel Coordinate | `(x,y)` | 像素座標 | pixel | `0≤x<IMG_W`、`0≤y<IMG_H` |

### 5.2 RGB888 定義

| 變數 | 意義 | 位元數 | 數值範圍 |
|---|---|---:|---|
| `R` | Red，紅色分量 | 8 | 0～255 |
| `G` | Green，綠色分量 | 8 | 0～255 |
| `B` | Blue，藍色分量 | 8 | 0～255 |

RGB888 每個像素使用 24 bits。未壓縮單張影像大小：

`Image Size (bytes) = IMG_W × IMG_H × 3`

以 640 × 480 為例，單張影像資料量為 921,600 bytes，不包含緩衝區對齊、傳輸協定及其他額外資料。

---

## 6. 影像前處理規格（Image Pre-processing）

第一階段可先在 PS/Linux 使用軟體函式庫完成，待功能正確後再將適合的運算移至 PL。

### 6.1 灰階轉換（Grayscale Conversion）

目的：將 RGB 彩色影像轉為單通道灰階影像，以降低後續處理資料量。

`Gray(x,y) = 0.299R + 0.587G + 0.114B`

| 變數 | 定義 | 範圍 |
|---|---|---|
| `R` | 紅色分量 | 0～255 |
| `G` | 綠色分量 | 0～255 |
| `B` | 藍色分量 | 0～255 |
| `Gray` | 灰階值 | 0～255 |

若在 RTL 實作，須另外定義定點數係數、乘法器位寬、累加器位寬及四捨五入／截位方式。

### 6.2 Sobel 邊緣偵測（Optional）

目的：計算影像亮度梯度，提供車牌候選區域分析所需的邊緣資訊。

水平與垂直方向梯度：

```text
Gx = (P右上 + 2P右 + P右下)
   - (P左上 + 2P左 + P左下)

Gy = (P左下 + 2P下 + P右下)
   - (P左上 + 2P上 + P右上)
```

邊緣強度可使用：

`G = sqrt(Gx² + Gy²)`

或為降低硬體成本採用近似值：

`G_approx = |Gx| + |Gy|`

邊緣判斷：

`G > T_EDGE` 時，輸出邊緣像素。

| 變數／參數 | 定義 |
|---|---|
| `P` | 鄰近像素灰階值 |
| `Gx` | 水平方向梯度 |
| `Gy` | 垂直方向梯度 |
| `G` | 邊緣強度 |
| `T_EDGE` | 邊緣判斷門檻，需透過測試決定 |

---

## 7. 車牌偵測規格（License Plate Detection）

### 7.1 功能

由輸入影像中找出可能包含車牌的矩形區域，輸出車牌 Bounding Box，並將區域影像交給 OCR 模組。

### 7.2 座標與參數

| 參數 | 變數 | 定義 | 單位 |
|---|---|---|---|
| X Position | `plate_x` | 車牌區域左上角 X 座標 | pixel |
| Y Position | `plate_y` | 車牌區域左上角 Y 座標 | pixel |
| Width | `plate_width` | 車牌區域寬度 | pixel |
| Height | `plate_height` | 車牌區域高度 | pixel |
| Aspect Ratio | `plate_ar` | 車牌寬度除以高度 | 無單位 |
| Detection Score | `det_score` | 偵測器輸出的分數 | 依模型定義 |

`plate_ar = plate_width / plate_height`

座標必須符合：

```text
0 <= plate_x < IMG_W
0 <= plate_y < IMG_H
plate_x + plate_width <= IMG_W
plate_y + plate_height <= IMG_H
```

### 7.3 輸出

| 變數 | 型態 | 定義 |
|---|---|---|
| `plate_roi` | Image / Matrix | 擷取的車牌影像 |
| `plate_x` | Integer | 車牌左上角 X 座標 |
| `plate_y` | Integer | 車牌左上角 Y 座標 |
| `plate_width` | Integer | 車牌寬度 |
| `plate_height` | Integer | 車牌高度 |
| `det_score` | Float | 偵測器分數 |

---

## 8. 車牌文字辨識規格（OCR）

### 8.1 功能

OCR 將車牌區域影像轉換為文字，例如輸入車牌影像後輸出 `ABC-1234`。實際可辨識格式須依臺灣車牌類別及所採用 OCR 模型定義。

### 8.2 OCR 參數

| 參數 | 變數 | 定義 |
|---|---|---|
| Plate Image | `plate_roi` | 輸入車牌影像 |
| Plate Number | `plate_number` | 辨識後車牌文字 |
| OCR Confidence | `ocr_confidence` | OCR 引擎提供的信心分數 |
| Confidence Threshold | `T_OCR` | 接受辨識結果的最低分數門檻 |
| Recognition Status | `recognition_status` | 辨識狀態 |

判斷規則：

```text
ocr_confidence >= T_OCR  -> 接受結果
ocr_confidence <  T_OCR  -> 標記低信心／重新辨識／人工確認
```

`ocr_confidence` 是 OCR 引擎定義的分數，不可直接視為校準後的辨識正確機率。`T_OCR` 必須經測試資料調整。

---

## 9. 車輛事件與時間規格（Vehicle Event and Timestamp）

### 9.1 事件類型

| 代碼 | 名稱 | 定義 |
|---|---|---|
| `ENTRY` | Entry Event | 車輛進入停車場 |
| `EXIT` | Exit Event | 車輛離開停車場 |

事件類型可由攝影機位置預先設定，例如入口攝影機固定為 `ENTRY`、出口攝影機固定為 `EXIT`。若同一攝影機需判斷進出方向，必須另行設計並驗證方向判斷演算法。

### 9.2 時間欄位

| 變數 | 定義 |
|---|---|
| `event_time` | 車輛事件實際發生時間 |
| `created_at` | 資料庫建立該筆資料的時間 |
| `timezone` | 時區設定，建議統一儲存 UTC 並於顯示時轉換 |
| `time_sync_status` | 系統時間同步狀態 |

Linux 系統時間應透過 RTC 或網路時間同步機制維持正確。若使用本地時區，需明確標示時區，避免資料庫與網頁時間不一致。

---

## 10. 資料封裝規格（Data Packaging）

### 10.1 JSON 格式

範例：

```json
{
  "plate_number": "ABC-1234",
  "event_type": "ENTRY",
  "event_time": "2026-12-10T10:30:00+08:00",
  "camera_id": "CAM001",
  "ocr_confidence": 0.95
}
```

### 10.2 欄位定義

| 欄位 | 型態 | 必要性 | 定義 |
|---|---|---|---|
| `plate_number` | String | 必要 | 車牌文字 |
| `event_type` | String / Enum | 必要 | `ENTRY` 或 `EXIT` |
| `event_time` | ISO 8601 String | 必要 | 事件發生時間及時區 |
| `camera_id` | String | 必要 | 攝影機識別碼 |
| `ocr_confidence` | Number | 建議 | OCR 信心分數 |
| `image_url` | String | 可選 | 車牌影像儲存位置；未使用影像儲存時省略 |

---

## 11. 網路通訊規格（Network Communication）

### 11.1 網路架構

```text
Zynq PS/Linux
    |
 Ethernet Interface
    |
Router / Switch
    |
Internet / LAN
    |
HTTPS
    |
API Server
    |
Database
```

### 11.2 網路名詞與參數

| 名稱 | 定義 |
|---|---|
| Ethernet | 乙太網路實體與資料鏈結層技術 |
| MAC Address | 網路介面的媒體存取控制位址 |
| IP Address | IP 網路中的裝置位址 |
| DHCP | Dynamic Host Configuration Protocol，自動取得網路設定 |
| DNS | Domain Name System，將網域名稱解析為 IP |
| TCP | Transmission Control Protocol，提供可靠傳輸 |
| IP | Internet Protocol，負責封包定址與路由 |
| HTTP | Hypertext Transfer Protocol，應用層通訊協定 |
| HTTPS | 透過 TLS 保護的 HTTP 通訊 |
| API | Application Programming Interface，提供程式呼叫的服務介面 |
| REST API | 常以 HTTP 方法與資源路徑提供資料服務的 API 設計方式 |
| HTTP POST | 常用於將新事件資料送至伺服器 |
| HTTP Response | 伺服器回傳的狀態碼與回應內容 |
| Timeout | 等待伺服器回應的最長時間 |
| Retry | 傳輸失敗後重新嘗試 |

### 11.3 建議上傳流程

1. Linux 應用程式取得辨識結果。
2. 檢查車牌文字及信心分數。
3. 建立事件時間與 JSON。
4. 確認網路介面已連線。
5. 透過 HTTPS POST 傳送 JSON 至 API。
6. API 驗證請求及欄位。
7. API 將事件寫入資料庫。
8. API 回傳結果。
9. Linux 應用程式記錄成功或失敗。
10. 失敗資料暫存並依重試政策處理。

### 11.4 HTTP 狀態碼

| 狀態碼 | 意義 | 建議處理 |
|---|---|---|
| 200 OK | 請求成功 | 記錄成功 |
| 201 Created | 成功建立資料 | 記錄成功 |
| 400 Bad Request | 請求格式或欄位錯誤 | 修正資料，不宜盲目重試 |
| 401 Unauthorized | 未通過身分驗證 | 檢查 Token／憑證 |
| 403 Forbidden | 權限不足 | 檢查 API 權限 |
| 404 Not Found | API 路徑不存在 | 檢查 URL |
| 429 Too Many Requests | 請求過於頻繁 | 依伺服器政策延遲重試 |
| 500 Internal Server Error | 伺服器內部錯誤 | 可依重試政策處理 |

### 11.5 網路參數

| 參數 | 變數 | 定義 | 初始值 |
|---|---|---|---|
| API Endpoint | `API_URL` | API 接收資料的完整網址 | 待設定 |
| HTTP Method | `HTTP_METHOD` | HTTP 請求方法 | `POST` |
| Timeout | `T_TIMEOUT` | 等待 API 回應時間 | 5 秒，暫定 |
| Retry Limit | `N_RETRY` | 最大重試次數 | 3 次，暫定 |
| Retry Interval | `T_RETRY` | 重試間隔 | 待測試 |
| Connection Status | `network_status` | 網路連線狀態 | Connected／Disconnected |
| HTTP Status | `http_status` | 伺服器回應狀態碼 | 依回應設定 |

---

## 12. 資料庫規格（Database Specification）

### 12.1 資料表

建議第一階段採用事件紀錄表 `parking_events`，每次進場或離場辨識建立一筆事件。不要將事件紀錄與停車中車輛狀態混為同一欄位。

### 12.2 `parking_events` 欄位定義

| 欄位 | 建議型態 | 定義 | 限制 |
|---|---|---|---|
| `event_id` | BIGINT | 事件唯一編號 | Primary Key |
| `plate_number` | VARCHAR(16) | 車牌文字 | NOT NULL |
| `event_type` | VARCHAR(5) | ENTRY／EXIT | NOT NULL |
| `event_time` | TIMESTAMP WITH TIME ZONE | 事件發生時間 | NOT NULL |
| `camera_id` | VARCHAR(20) | 攝影機識別碼 | NOT NULL |
| `ocr_confidence` | REAL | OCR 信心分數 | 可為 NULL |
| `image_url` | TEXT | 影像存放位置 | 可為 NULL |
| `created_at` | TIMESTAMP WITH TIME ZONE | 資料庫建立時間 | 依資料庫設定 |

實際資料型態需依 Firebase、Supabase、MySQL 或其他平台調整；上述是關聯式資料庫的建議欄位設計。

### 12.3 後續停車紀錄配對

若未來需要計算停車時間，可額外建立 `parking_sessions`：

| 欄位 | 定義 |
|---|---|
| `session_id` | 停車紀錄唯一編號 |
| `plate_number` | 車牌 |
| `entry_time` | 進場時間 |
| `exit_time` | 離場時間，可為 NULL |
| `status` | PARKED／COMPLETED 等狀態 |

停車時間：

`parking_duration = exit_time - entry_time`

必須先定義同一車牌重複進場、缺少離場事件及辨識錯誤的處理方式。

---

## 13. 系統變數總表（System Variables）

### 13.1 影像處理變數

| 變數 | 型態 | 定義 |
|---|---|---|
| `image_width` | Integer | 影像寬度 |
| `image_height` | Integer | 影像高度 |
| `frame_rate` | Float | 影像擷取速率 |
| `frame_id` | Integer | 影格序號 |
| `rgb_data` | Buffer / Matrix | RGB 影像資料 |
| `gray_data` | Buffer / Matrix | 灰階影像資料 |
| `edge_data` | Buffer / Matrix | 邊緣影像資料 |
| `threshold` | Integer | 影像處理門檻值 |

### 13.2 車牌辨識變數

| 變數 | 型態 | 定義 |
|---|---|---|
| `plate_roi` | Image / Matrix | 車牌區域影像 |
| `plate_number` | String | 車牌文字 |
| `plate_x` | Integer | 車牌左上角 X 座標 |
| `plate_y` | Integer | 車牌左上角 Y 座標 |
| `plate_width` | Integer | 車牌寬度 |
| `plate_height` | Integer | 車牌高度 |
| `det_score` | Float | 車牌偵測分數 |
| `ocr_confidence` | Float | OCR 信心分數 |
| `recognition_status` | Enum | SUCCESS／LOW_CONFIDENCE／FAILED |

### 13.3 事件及時間變數

| 變數 | 型態 | 定義 |
|---|---|---|
| `event_id` | String / Integer | 事件識別碼 |
| `event_type` | Enum | ENTRY／EXIT |
| `event_time` | Datetime | 事件發生時間 |
| `camera_id` | String | 攝影機識別碼 |
| `last_plate_number` | String | 前次辨識車牌 |
| `last_event_time` | Datetime | 前次事件時間 |

### 13.4 網路及資料庫變數

| 變數 | 型態 | 定義 |
|---|---|---|
| `api_url` | String | API 位址 |
| `json_payload` | String / Buffer | JSON 資料 |
| `http_status` | Integer | HTTP 回應狀態碼 |
| `upload_status` | Enum | PENDING／SUCCESS／FAILED |
| `retry_count` | Integer | 已重試次數 |
| `network_status` | Boolean / Enum | 網路連線狀態 |
| `server_response` | String / Buffer | 伺服器回應內容 |

---

## 14. 系統參數總表（System Parameters）

| 參數 | 符號 | 定義 | 初始設定 |
|---|---|---|---|
| Image Width | `IMG_W` | 影像寬度 | 640 pixel，暫定 |
| Image Height | `IMG_H` | 影像高度 | 480 pixel，暫定 |
| Frame Rate | `FPS` | 每秒影格數 | 30 FPS，暫定 |
| Color Format | `COLOR_FMT` | 影像格式 | RGB888，待確認 |
| Edge Threshold | `T_EDGE` | Sobel 邊緣門檻 | 待測試 |
| OCR Threshold | `T_OCR` | OCR 接受門檻 | 待測試 |
| Duplicate Interval | `T_DUP` | 重複事件抑制時間 | 待測試 |
| API Timeout | `T_TIMEOUT` | API 等待時間 | 5 秒，暫定 |
| Retry Limit | `N_RETRY` | 最大重試次數 | 3 次，暫定 |
| Retry Interval | `T_RETRY` | 重試間隔 | 待測試 |
| Buffer Size | `BUF_SIZE` | 影像／資料緩衝區容量 | 依實作決定 |
| API Endpoint | `API_URL` | API 完整網址 | 待設定 |
| Camera ID | `CAMERA_ID` | 攝影機識別碼 | `CAM001`，範例 |

所有暫定值均須透過實際設備與測試資料確認，不應直接當成最終驗收標準。

---

## 15. 重複辨識與資料可靠性（Duplicate Handling and Reliability）

### 15.1 重複事件抑制

攝影機連續擷取影格時，同一車輛可能被多次辨識。系統應避免將同一通行事件重複上傳。

建議初步判斷條件：

1. 本次與前次車牌文字相同。
2. 事件類型相同。
3. 兩次事件時間差小於 `T_DUP`。

`delta_t = current_event_time - previous_event_time`

若 `delta_t < T_DUP`，則先視為可能重複事件，不建立新紀錄。`T_DUP` 必須依車輛通過攝影機的實際時間調整，避免將短時間內真正再次通行的事件錯誤合併。

### 15.2 離線暫存與重試

若網路中斷，已完成辨識的事件不可直接遺失。應先寫入本機待上傳佇列，網路恢復後再上傳。

建議每筆待上傳資料具有唯一 `event_uuid`，API／資料庫端以此識別重送資料，降低因逾時重試造成重複寫入的風險。

---

## 16. 效能需求（Performance Requirements）

| 指標 | 定義 | 目標 |
|---|---|---|
| Image Resolution | 輸入影像解析度 | 依攝影機確認 |
| Capture FPS | 影像擷取速率 | 暫定 30 FPS |
| Plate Detection Accuracy | 車牌偵測效能 | 建立測試集後訂定 |
| OCR Exact Match Rate | 完整車牌字串完全正確比例 | 建立測試集後訂定 |
| Recognition Latency | 從影像取得至產生辨識結果的時間 | 實測後訂定 |
| Upload Latency | 從送出請求至收到 API 回應的時間 | 實測後訂定 |
| Upload Success Rate | 成功寫入事件數／應上傳事件數 | 實測後訂定 |
| Duplicate Event Rate | 重複事件數／總事件數 | 實測後訂定 |
| Offline Data Loss | 網路中斷期間遺失的待上傳事件數 | 目標為 0 |

### 16.1 評估公式

`OCR Exact Match Rate = 完整車牌字串完全正確筆數 / 有效測試筆數 × 100%`

`Upload Success Rate = 成功寫入資料庫筆數 / 應上傳事件筆數 × 100%`

`Upload Latency = API Response Time - Request Start Time`

效能測試需記錄測試樣本數、光照、車牌角度、車速、距離及網路環境，避免只以單次成功結果宣稱系統準確率。

---

## 17. 錯誤處理規格（Error Handling）

| 錯誤代碼 | 錯誤情況 | 處理方式 |
|---|---|---|
| E001 | 攝影機無法啟動 | 檢查介面、驅動及連線，記錄錯誤 |
| E002 | 無法取得影格 | 重新初始化擷取流程 |
| E003 | 未偵測到車牌 | 忽略該影格或等待下一影格 |
| E004 | OCR 失敗 | 標記辨識失敗，不上傳未確認車牌 |
| E005 | OCR 信心分數過低 | 重新辨識或標記人工確認 |
| E006 | 網路中斷 | 將事件寫入本機佇列 |
| E007 | API 驗證失敗 | 檢查 Token／憑證及權限 |
| E008 | API 格式錯誤 | 記錄錯誤並修正資料 |
| E009 | 資料庫寫入失敗 | 保留待上傳資料並依政策重試 |
| E010 | 重複事件 | 依去重規則忽略或標記 |

---

## 18. 資訊安全與隱私（Security and Privacy）

1. 裝置與 API 之間優先使用 HTTPS/TLS。
2. API 必須驗證裝置身分及請求權限。
3. 不可將資料庫密碼、API Secret 或存取 Token 寫入公開 GitHub repository。
4. 機密設定應透過部署時的環境變數或受保護設定檔提供。
5. 限制資料庫及網頁查詢權限。
6. 車牌及影像屬可識別車輛的資料，應依適用法規與專案需求設定存取權限及保存期限。
7. 本機暫存資料應限制檔案權限，並定義清除政策。

---

## 19. 驗證與測試計畫（Verification and Testing）

| 編號 | 測試項目 | 測試方法 | 預期結果 |
|---|---|---|---|
| T01 | Linux 開機 | SD／指定開機媒介啟動 | 成功進入 Linux |
| T02 | 網路介面 | 檢查介面及 IP | 取得有效網路設定 |
| T03 | 攝影機擷取 | 取得連續影格 | 影像格式及解析度符合設定 |
| T04 | 灰階轉換 | 輸入測試影像 | 灰階輸出正確 |
| T05 | Sobel | 使用測試影像比對 | 邊緣輸出符合參考結果 |
| T06 | 車牌偵測 | 使用標註測試影像 | 輸出車牌區域 |
| T07 | OCR | 使用已知車牌影像 | 輸出辨識字串及分數 |
| T08 | 時間紀錄 | 比對系統時間 | 時區與時間正確 |
| T09 | JSON 封裝 | 檢查輸出資料 | 欄位及格式正確 |
| T10 | API 上傳 | 發送測試事件 | API 回傳預期狀態 |
| T11 | 資料庫寫入 | 查詢資料表 | 欄位內容正確 |
| T12 | 網頁查詢 | 以車牌或日期查詢 | 顯示正確事件 |
| T13 | 重複事件 | 重複送入相同事件 | 不產生非預期重複資料 |
| T14 | 網路中斷 | 上傳期間中斷網路 | 資料保留，恢復後可重送 |
| T15 | PL 加速（若實作） | 比較 PS-only 與 PS+PL | 量測延遲、FPS 與資源使用率 |

---

## 20. 專案檔案架構（Proposed Repository Structure）

```text
F115112106-SOC_Final/
├── README.md
├── zynq_7020.md
├── vivado/
│   ├── block_design/
│   ├── rtl/
│   ├── constraints/
│   └── testbench/
├── linux/
│   ├── petalinux/
│   ├── device_tree/
│   ├── drivers/
│   └── rootfs_config/
├── software/
│   ├── camera/
│   ├── image_processing/
│   ├── plate_detection/
│   ├── ocr/
│   ├── network/
│   └── parking_app/
├── server/
│   ├── api/
│   └── database/
├── web/
│   └── dashboard/
├── test/
│   ├── images/
│   ├── expected_results/
│   └── test_reports/
└── docs/
    ├── system_architecture.md
    ├── register_map.md
    └── test_plan.md
```

此為建議目錄，不代表上述程式與硬體檔案已經完成。

---

## 21. 待確認事項（Open Issues）

| 編號 | 項目 | 待確認內容 | 影響範圍 |
|---|---|---|---|
| OI-01 | 開發板 | Zynq-7020 板卡完整型號 | BSP、DDR、Ethernet、SD、UART |
| OI-02 | Vivado | 使用版本 | XSA、PetaLinux 相容性 |
| OI-03 | PetaLinux | 使用版本及安裝環境 | Kernel、RootFS、BSP |
| OI-04 | Camera | 型號、介面、解析度、影格率 | Driver、影像輸入 |
| OI-05 | Network | Ethernet／Wi-Fi 及板上硬體 | Linux 網路設定 |
| OI-06 | OS Boot | SD／QSPI／其他開機方式 | Boot image |
| OI-07 | OCR | OCR 引擎、模型、語言及 ARM 相容性 | 辨識效能 |
| OI-08 | Database | Firebase／Supabase／MySQL 等 | API 與資料格式 |
| OI-09 | API | API Server、URL、驗證方式 | 網路上傳 |
| OI-10 | Camera Event | 入口、出口或雙向攝影機 | ENTRY／EXIT 判斷 |
| OI-11 | PL Acceleration | 是否實作 RGB2Gray／Sobel IP | AXI、DMA、Driver |
| OI-12 | Performance | OCR 正確率、延遲、FPS 目標 | 驗收標準 |

---

## 22. 開發階段規劃（Development Roadmap）

### Phase 1：Embedded Linux Bring-up
- 確認開發板與 BSP。
- 建立 PetaLinux 專案。
- 完成 Linux 開機。
- 驗證 UART、SD、DDR 及網路介面。

### Phase 2：Camera and Image Processing
- 確認攝影機驅動。
- 取得影像影格。
- 完成灰階及影像前處理。
- 建立測試影像與參考結果。

### Phase 3：License Plate Recognition
- 完成車牌區域偵測。
- 整合 OCR。
- 驗證車牌字串正確率與處理時間。

### Phase 4：Network and Database
- 建立 API Server。
- 建立資料表。
- Linux 應用程式以 HTTPS 上傳 JSON。
- 驗證資料庫寫入與網頁查詢。

### Phase 5：System Integration
- 整合攝影機、辨識、事件管理及上傳。
- 加入重複事件抑制與離線佇列。
- 執行端到端測試。

### Phase 6：PL Hardware Acceleration（Optional）
- 將適合的影像處理演算法移至 PL。
- 定義 AXI4-Lite 控制暫存器。
- 視資料流需求使用 AXI4-Stream／AXI DMA。
- 比較 PS-only 與 PS+PL 的效能、資源及功耗。

---

## 23. 參考文件（References）

- AMD/Xilinx PetaLinux Tools Documentation: https://docs.amd.com/r/en-US/ug1144-petalinux-tools-reference-guide
- AMD/Xilinx Zynq-7000 SoC Technical Reference Manual: https://docs.amd.com/v/u/en-US/ug585-Zynq-7000-TRM
- AMD/Xilinx Vivado Design Suite Documentation: https://docs.amd.com/
- Linux Kernel Documentation: https://docs.kernel.org/
- OpenCV Documentation: https://docs.opencv.org/

> 版本、命令列參數與支援套件請以實際安裝版本的官方文件為準。
