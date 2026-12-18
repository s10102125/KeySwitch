# 版本日誌 / Changelog

本文件由新至舊記錄 LAYR（原名 KeyRelay、KeySwitch）的版本變更。每次發布都須記錄新增、修正、相容性影響及驗證狀態。早期版本依保留的程式及使用說明整理，不代表所有版本仍提供下載或已通過實機驗證。

## v3.5.2 Beta

### 修正
- 修復使用者回報主視窗 Logo 顯示彩色雜訊：主視窗直接載入獨立 PNG，不再從 ICO 轉 Bitmap。
- Windows 桌面、系統匣與安裝程式 ICO 改用傳統未壓縮 32-bit DIB 格式（16–256px），提高 Windows .NET Framework 相容性。
- 安裝程式包含並驗證 PNG 資源；更新與解除安裝處理新檔案。
- 新增 Windows CI 實際 Logo 解碼及像素比對，而非只驗證圖示尺寸。未改動鍵盤管理功能、驅動、設定格式及安全限制。

[官方 Releases](https://github.com/s10102125/KeySwitch/releases) · [備用 ZIP](downloads/LAYR-v3.5.2-Beta.zip?raw=true)

## v3.5.1 Beta

### 品牌更新
- 正式更名為 **LAYR**，使用疊層鍵帽及 L 字負空間設計，新增透明標誌、Wordmark 與高對比多尺寸 Windows ICO。
- 主視窗、Keyboard Studio、系統匣、安裝程式、開始功能表捷徑、解除安裝資訊及官網同步採用新名稱。
- 保留既有 KeySwitch 安裝路徑、排程、互斥鎖、設定檔及 KeyRelay.Profile.1 匯入／匯出格式，以便原使用者直接升級；清理舊版開始功能表程式與移除捷徑。
- 僅品牌與包裝調整；鍵盤屏蔽、自訂快捷鍵及 Fn 安全限制維持 v3.5.0。相容性仍以 HP Victus 15（HPQ8001）為主要開發目標，未完成實機驗證。
- 安裝程式與 ZIP 由 Windows CI 驗證及發布；第三方驅動不會自動安裝，安裝程式未簽章。

[官方 Releases](https://github.com/s10102125/KeySwitch/releases) · [備用 ZIP](downloads/LAYR-v3.5.1-Beta.zip?raw=true)

## v3.5.0 Beta

### 新增
- Keyboard Studio 四分頁：視覺化鍵盤、設定檔、進階快捷鍵、設定與診斷；支援點選、實體按鍵辨識、快捷鍵編輯及反白狀態。
- 最多 20 組設定檔，可新建／複製／切換／刪除、綁定指定 USB／藍牙鍵盤、JSON 安全匯入／匯出。唯一連線匹配才自動切換，否則回預設。
- 最多 24 組進階快捷鍵：Press、Double（420ms）、Hold（650ms）、依前景 EXE 名稱限定、自訂文字、選擇本機 EXE 和最多五個內建動作的序列。
- 明確系統／深色／淺色主題、繁中／英文介面預覽、可關閉的啟動版本檢查、手動更新查詢和去識別診斷。
- 既有截圖、Fn 校正、HPQ8001 屏蔽與設定遷移保留。

### 安全及相容性
- 進階規則預設關閉；拒絕普通打字鍵、重疊全域／應用程式範圍、普通快捷鍵和 Fn 衝突。未達進階手勢條件時不補送原鍵，長按須保持組合鍵按下。
- 設定檔不會自動啟用屏蔽或改變硬體辨識。JSON 匯入不帶啟用狀態、裝置 ID、本機 EXE 路徑或快捷文字；本機快捷文字明文儲存，勿用於密碼。
- EXE 啟動僅透過已驗證未提升權限的 Explorer 桌面，拒絕無法確認的情況；沒有任意腳本、命令列參數或無限巨集。更新檢查不下載或安裝任何檔案。
- 英文為介面預覽，舊版驅動和部分狀態訊息維持繁中；實際 Fn、手勢、應用程式啟動、USB／藍牙及其他品牌硬體需實機驗證。安裝程式未簽章。

### 驗證
- [Windows 發布與驗證流程](https://github.com/s10102125/KeySwitch/actions/runs/50378248429) 通過：進階規則、雙擊／長按時間、前景應用程式範圍、更新資料解析、Studio UI 控制項、設定檔遷移與隔離、Fn 校正、藍牙安全、PNG、PowerShell/C# 編譯及安裝程式資源校驗。EXE、ZIP 與 SHA-256 已上傳。未安裝驅動或註冊實機全域攔截，未實際啟動應用程式。

[官方 Releases](https://github.com/s10102125/KeySwitch/releases) · [備用 ZIP](downloads/KeyRelay-v3.5.0-Beta.zip?raw=true)

## v3.1.0 Beta

### 新增
- 獨立「功能列設定」視窗及系統匣入口：逐組校正 F1–F12 與 Fn 組合，最多 12 組；每列自訂音量、亮度、播放、截圖及應用程式等動作。
- 僅在校正辨識到不同的 F13–F24 或實體多媒體／瀏覽器按鍵時，啟用軟體反轉：單按 F 執行指定動作，Fn 組合送出原 F 鍵。
- 按鍵辨識顯示 VK 代碼；專用短時辨識模式只觀察功能／多媒體鍵，不儲存一般按鍵或連續輸入。辨識期間不攔截按鍵。
- 亮度增加／降低動作（Windows WMI 支援的螢幕）。

### 安全與相容性
- 功能列預設關閉、不需額外驅動、不可重新映射一般打字鍵。拒絕相同／重複輸出、既有單鍵規則衝突；保留 Ctrl／Alt／Shift／Win 組合，忽略注入事件以避免循環。
- 專用背景按鍵訊息執行緒只處理使用者校正的鍵，執行動作移交到 UI；逾時心跳即放行按鍵。支援單獨暫停及獨立緊急恢復命令。
- 保留 USB／藍牙連線限定、既有截圖設定、HP Victus 15／HPQ8001 專用屏蔽範圍。反轉屬全域模擬，不依來源鍵盤隔離；無法處理沒有 Windows 實體按鍵訊號的韌體 Fn。
- HJ-821／其他硬體的實際 Fn 輸出、長按行為、遊戲及亮度介面需實機確認。安裝程式仍未簽章。

### 驗證
- [Windows 發布及驗證流程](https://github.com/s10102125/KeySwitch/actions/runs/50375916368) 通過：功能列校正規則、衝突、注入與修飾鍵安全測試、PowerShell 語法、C# 編譯、藍牙安全、PNG 儲存、安裝程式內嵌資源校驗。EXE、ZIP、SHA-256 已發布；沒有安裝驅動、啟動全域攔截或執行實機測試。

[官方 Releases](https://github.com/s10102125/KeySwitch/releases) · [備用 ZIP](downloads/KeyRelay-v3.1.0-Beta.zip?raw=true)

## v3.0.0 Beta

### 新增
- 品牌改為 KeyRelay（鍵序），新幾何 Logo、黑白中性色介面、獨立快捷鍵管理視窗。
- 最多 16 組自訂快捷鍵，可新增、修改、刪除；支援 Ctrl、Alt、Shift、Win 與安全範圍內的單鍵。
- 按鍵偵測欄可辨識由鍵盤輸出的 F 鍵及部分多媒體事件；Fn 韌體專用按鍵與功能列反轉（Fn Lock）尚未保證／實作。
- 新增截圖複製、PNG 儲存、剪取、多媒體控制、計算機、檔案總管、Windows 設定、鎖定等預設動作。
- 單一 x64 Setup EXE、Windows 已安裝的應用程式登錄、選用驅動安裝／移除捷徑、GitHub Releases 自動發布流程。
- 程式僅在設定欄接收按鍵及註冊明確的全域快捷鍵，不建立全域按鍵紀錄。

### 相容性及安全
- 舊版 Insert 等截圖鍵自動匯入為複製／Win 組合儲存兩條規則，安裝路徑與設定沿用 KeySwitch。
- 禁止未加 Ctrl、Alt 或 Win 的一般文字鍵，以及部分系統保留鍵；衝突規則不影響其他已註冊的快捷鍵。
- 內建鍵盤屏蔽仍只允許 HPQ8001，USB／藍牙檢查不放寬。HP Victus 15 仍為主要驗證裝置。
- Setup 不會自行安裝 Interception；第三方驅動仍須獨立確認。
- 安裝檔未數位簽章。真正 Fn 輸出、全域快捷鍵、藍牙及驅動需實機測試。

### 驗證
- [Windows 自動驗證與打包](https://github.com/s10102125/KeySwitch/actions/runs/50372054779) 通過：快捷鍵規則、藍牙安全、PNG 儲存、C#／PowerShell 編譯及安裝程式內嵌資源校驗。已發布 EXE、ZIP 與 SHA-256；未執行實機安裝、全域註冊或驅動。

[官方 Releases](https://github.com/s10102125/KeySwitch/releases) · [備用 ZIP](downloads/KeyRelay-v3.0.0-Beta.zip?raw=true)

## v2.6.0 Beta

### 新增
- 外接鍵盤選擇支援 USB 與藍牙（Classic／LE；依 Windows 提供的裝置資訊）。
- 以已連線、已配對的 Bluetooth AssociationEndpoint 與鍵盤裝置容器相符作為連線證明；不主動配對或連線。
- 藍牙連線狀態查詢失敗、過期或無法唯一辨識外接硬體時拒絕／解除屏蔽。
- 截圖快捷鍵的指定裝置條件支援藍牙。
- 掃描按鈕改為「斷開後掃描／連接後掃描」，並標記 USB、Bluetooth 分類。

### 驗證
- [Windows 自動測試](https://github.com/s10102125/KeySwitch/actions/runs/50369717705) 已通過：藍牙裝置分類、連線狀態過期、配對但未連線、硬體識別、WinRT API 繫結、PNG 寫入及 C#／PowerShell 檢查。
- 真實藍牙連線及過濾驅動仍需在實機驗證。

### 相容性
- HP Victus 15／HPQ8001 仍是主要支援目標；未放寬內建鍵盤屏蔽限制。
- 一次選擇一個 USB 或藍牙外接鍵盤；切換模式需要重新掃描選擇。
- 藍牙即時狀態與 Interception 的實機相容性尚待驗證；不保證所有 Bluetooth HID 裝置都能匹配。
- 沿用既有設定與單按／Win 組合截圖，保留舊版下載。

[下載 v2.6.0 Beta](downloads/KeySwitch-v2.6.0-HP-Bluetooth-Beta.zip?raw=true)

### 文件
- 在 README 明確標註 HP Victus 15／HPQ8001 為主要開發及回歸驗證目標。
- 將內建鍵盤自動屏蔽與獨立截圖快捷鍵的支援範圍分開說明。
- 建立此版本日誌，並要求每次發布同步更新版本、下載包、相容性及驗證資訊。

## v2.5.0 Beta

### 新增
- 自訂截圖鍵（例如 Insert）搭配 Win，即可將完整螢幕儲存為 PNG。
- 在截圖設定加入「測試儲存」與結果路徑提示。
- 優先使用 Windows 設定的螢幕擷取畫面資料夾；檔名包含時間，避免覆蓋既有圖片。
- 新增 PNG 儲存的自動測試。

### 保留與相容性
- 單按自訂鍵仍複製全螢幕截圖至剪貼簿，保留既有快捷鍵設定。
- Win 組合被占用時顯示提示，不影響已成功註冊的單鍵截圖。
- 屏蔽範圍仍限於 HPQ8001，不擴大至其他品牌或硬體識別碼。
- 截圖可獨立使用，不需安裝鍵盤過濾驅動。

### 驗證
- [Windows 自動檢查](https://github.com/s10102125/KeySwitch/actions/runs/50367728595)：PowerShell 語法、C# 編譯、PNG 寫入均通過。
- HP Victus 15 的實體快捷鍵、USB 插拔及驅動相容性仍待完整實機驗證。

[下載 v2.5.0 Beta](downloads/KeySwitch-v2.5.0-HP-Beta.zip?raw=true)

## v2.4.1 Beta

### 修正
- 修正 HP 裝置路徑的正規表示式解析錯誤，改以不區分大小寫的固定前綴辨識。
- 保留唯一 HPQ8001 與指定 USB 鍵盤的安全檢查，不放寬屏蔽限制。

[下載 v2.4.1 HP Fix](downloads/KeySwitch-v2.4.1-HP-Fix.zip?raw=true)

## v2.4 Beta
- 以 USB／鍵盤裝置通知觸發安全確認，並保留安全掃描備援。
- 新增內建鍵盤實際按鍵訊號驗證；未收到有效驗證訊號時解除過濾。
- 仍限制 HPQ8001，未擴大至其他品牌。

## v2.3.1 Beta
- 將快捷鍵改為直接擷取完整螢幕至剪貼簿，不須進入剪取工具框選。
- 改善驅動回讀診斷。

## v2.3 Beta
- 因部分 HP 筆電無法以 PnPUtil 即時停用內建 PS/2 鍵盤，改為試驗性 Interception 輸入過濾。
- 加入驅動安裝／移除及安全確認程序；不再強制停用 PnP 裝置。

## v2.2
- 將掃描改為 SetupAPI／Configuration Manager 背景工作，減少介面無回應。
- 新增進度條、逾時提示及掃描重複操作保護。
- 保留截圖、系統匣、登入啟動及緊急恢復。

## v2.1
- 因 v2.0 啟動程式在主要 HP 裝置上無法執行，改用 Windows 本機 .NET Framework 編譯器建立啟動程式。
- 加入自訂快捷鍵觸發 Windows 剪取工具，可依 USB 接收器存在與否啟用。

## v2.0
- 嘗試提供可直接開啟的 Windows x64 執行檔。
- 在主要 HP Victus 15 裝置啟動失敗；由 v2.1 的本機編譯方案替代。

## v1.0
- 初始原型：裝置識別、接收器插拔偵測、內建鍵盤切換與恢復。
- 提供系統匣、登入啟動、緊急恢復及安裝／解除安裝命令檔。
- 以 HP Victus 15 與 2.4 GHz USB 無線接收器為主要需求。
