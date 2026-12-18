# 版本日誌 / Changelog

本文件由新至舊記錄 KeyRelay（原名 KeySwitch）的版本變更。每次發布都須記錄新增、修正、相容性影響及驗證狀態。早期版本依保留的程式及使用說明整理，不代表所有版本仍提供下載或已通過實機驗證。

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
