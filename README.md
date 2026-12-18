# KeySwitch

**Windows 11 鍵盤自動切換與一鍵全螢幕截圖工具**

KeySwitch 是針對 HP Victus 15（HPQ8001 內建 PS/2 鍵盤）與 2.4 GHz USB 無線鍵盤接收器開發的桌面工具。希望在使用外接鍵盤時避免誤觸筆電鍵盤，並於拔除接收器後恢復內建鍵盤。

**目前版本：v2.5.0 Beta** · Windows 11（x64） · 繁體中文

> ⚠️ 實驗性版本：尚未確認實機完整相容性。鍵盤屏蔽需使用第三方 Interception 1.0.1 驅動，可能與 Windows 11 或遊戲反作弊不相容。請先儲存工作、備妥鼠標或觸控板；若遇到故障，停止測試並依說明移除驅動。不要關閉 Windows 安全保護或繞過反作弊機制。

## 下載

**[下載 KeySwitch v2.5.0 Beta（ZIP）](downloads/KeySwitch-v2.5.0-HP-Beta.zip?raw=true)**

[完整繁中使用說明](src/使用說明.txt) · [下載檔 SHA-256](downloads/SHA256SUMS.txt)

## 功能

| 功能 | 說明 |
| --- | --- |
| 裝置識別 | 分別辨識 HPQ8001 與指定 USB 鍵盤 |
| 自動切換 | 啟用後，以 USB 插拔事件觸發安全確認 |
| 輸入屏蔽 | 只嘗試過濾已確認的 HP 內建鍵盤，不強制停用 PnP 裝置 |
| 緊急恢復 | 系統匣暫停、退出與獨立恢復命令 |
| 全螢幕截圖 | 自選按鍵，一鍵擷取完整桌面到剪貼簿；Win + 同一按鍵直接儲存 PNG |
| 背景執行 | Windows 登入後可啟動工具；Beta 屏蔽須手動啟用 |

截圖功能獨立於鍵盤過濾驅動。單按自訂鍵（例如 Insert）複製至剪貼簿；Win + 同一按鍵直接儲存至 Windows 的螢幕擷取畫面資料夾（通常在圖片庫內）。不會由本程式上傳；若資料夾由 OneDrive 管理，可能隨 Windows 設定同步。

若 Win 組合已被系統或其他程式占用，工具會顯示提示並保留單鍵截圖。

## 如何使用

1. 下載 ZIP 並完整解壓縮。
2. 若曾安裝舊版，先從系統匣選「恢復並離開」。
3. 執行 `Install.cmd`，接受管理員權限提示。工具使用 Windows 內建 .NET Framework 編譯器建立啟動程式。
4. 若要測試內建鍵盤屏蔽，請先閱讀 [驅動風險及安裝流程](src/使用說明.txt)，再決定是否執行 `DriverSetup.cmd`。已安裝驅動者不必重新安裝。
5. 拔除接收器後掃描，插回再掃描，選擇正確的內建與外接鍵盤；先驗證外接鍵盤可用，再啟用屏蔽。
6. 若畫面要求驗證，15 秒內按下並放開內建鍵盤的一個英文字母。拔除 USB 接收器並確認內建鍵盤恢復。

只需要截圖？安裝完成後直接開啟「截圖設定」，選擇按鍵並套用即可。

## 安全與復原

- 若輸入屏蔽異常，先拔除接收器，或用滑鼠點選「緊急恢復／暫停」。
- 主視窗沒有反應時，可執行 `Emergency-Recover.cmd`。
- 如驅動本身造成鍵盤／滑鼠異常，請重新啟動 Windows；需要移除時，先退出 KeySwitch，再使用 `DriverRemove.cmd`，完成後再次重新開機。
- Interception 驅動存在重複插拔／休眠後裝置失效的已知限制。緊急恢復不能保證解除核心驅動故障。

## 版本紀錄

| 版本 | 變更 |
| --- | --- |
| 2.5.0 | Win + 自訂截圖鍵直接儲存 PNG，保留原快捷鍵設定，新增測試儲存 |
| 2.4.1 | 改用不區分大小寫的固定前綴辨識 HP 裝置，修復裝置路徑正規表示式錯誤 |
| 2.4 | USB 插拔事件、實際按鍵訊號驗證及安全掃描備援 |
| 2.3.1 | 一鍵全螢幕截圖到剪貼簿、驅動回讀診斷 |
| 2.3 | HPQ8001 專用輸入屏蔽 Beta |

## 開發

- `src/`：完整 C#、PowerShell 與 Windows 安裝命令。
- `downloads/`：最新版安裝 ZIP 與檔案校驗碼。
- `tests/`：Windows 語法、編譯與 PNG 儲存檢查；不會安裝驅動、啟動工具或更改系統設定。

## 參考

- [LaptopKeyboardAutoToggle](https://github.com/tanim913/LaptopKeyboardAutoToggle) — USB 事件架構參考，KeySwitch 獨立實作。
- [Interception 1.0.1](https://github.com/oblitum/Interception/releases/tag/v1.0.1) — 第三方驅動來源，未包含在本專案下載包。
- [Interception 已知限制](https://github.com/evilC/AutoHotInterception#known-issues)

如遇到問題，可在 Issues 描述 Windows 版本、硬體型號與錯誤訊息。請遮蔽個人資料及不必要的完整裝置序號。
