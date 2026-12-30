# Changelog

## 未發布

### v2.2.2-test3

- 修正 OPPO / ColorOS 顯示「解析失敗：unresolved package」：系統應用更新器 `com.oplus.sau` 會提交未填套件名稱的 staged APK 交易，舊版無法分辨而停止處理，期間不會攔截 ART 更新。現在以 `installFlags` 判斷：沒有 `INSTALL_APEX`（`0x20000`）的交易只能安裝 APK，不可能是 ART，計入非 ART 更新。
- 未具名且帶有 `INSTALL_APEX`、旗標缺失、格式不明或被折行截斷的已提交交易仍停止處理。既有機型的 47 份快照解析結果不變。
- 162 項隔離測試通過。OPPO CPH2237 / Android 13（Kitsune Magisk）以唯讀檢查比對同一狀態：v2.2.1 解析失敗，修正版辨識為原廠 ART 341913000、4 批非 ART 更新待重啟。
- 同機安裝並重開機：4 批交易待處理時安裝預檢通過；開機後第 2 次查詢成功，背景監控正常，ART 仍為出廠 341913000。以一般重開機後，OPPO 的 4 批交易仍為 ready、未套用，因此舊版重開機後同樣會解析失敗。尚未在此機觸發 ART 更新。

### v2.2.2-test2

- 模組列表改用單行摘要：ART 版本與來源、本次開機攔截批數、最近成功時間。其他待重啟批次與未具名草稿分開提示。
- Action 與唯讀狀態查詢新增最近成功背景檢查、本次開機及跨開機累計、最近 5 批取消時間、交易 ID、同批項目數與驗證結果。沿用舊統計中的有效紀錄，不推算已遺失的資料。
- 取消複查原父交易和子項目；指令回應不明、交易仍在、已套用、ART 身分變更或查詢失敗均不報成功。保留套件分項查詢的逾時及權限錯誤，辨識已結束的 Orphaned Child Session。

### v2.2.2-test1

- 拒絕安裝於 `ro.apex.updatable` 不是 `true` 的 flattened APEX ROM（Mi A2、紅米 Note 8T 等），明確說明 ART 只隨系統 OTA 更新、本模組不需要；不再顯示誤導的解析失敗。已安裝的背景服務在此類 ROM 顯示「不支援」後結束。
- 查詢改為 `dumpsys package installs` 加上 ART APEX 的套件查詢，不再取整份 `dumpsys package`；NOTHING A142、Redmi K30 5G 實機比對解析結果與整份快照相同。
- 安裝與取消流程沿用剛取得的快照，移除兩次重複查詢；背景服務持有鎖時安裝等待最多約 20 秒，不直接失敗。
- 修正背景監控在 ready 非 ART 交易存在時，或 `list staged-sessions` 回傳 1 時（AOSP 行為，A55、NOTHING、K30 皆是），每 30 秒都完整查詢的問題；改為 ready 集合改變時才提早查詢。
- 已失敗／完成的孤兒交易不再阻擋安裝與處理（Redmi K30 5G 實例）；進行中的孤兒交易仍停止處理。
- 從 2.1.x 升級時重新啟用舊版停用的 modulemetadata overlay；移除在 post-fs-data 階段執行、實際無效的 `uninstall.sh`。
- 136 項隔離測試通過。實機（測試版 `v2.2.2-test1`）：
  - Mi 11 Lite / Android 13 同機比較：舊版每次掃描 8–15 秒，新版 0.23–0.35 秒；安裝時遇到背景服務持鎖，等待後完成（舊版會直接失敗）。觸發 Google Play 系統更新（94 MB）後，ART 交易出現 5 秒內偵測、8 秒內確認取消；按 Play「立即重新啟動」後 ART 仍為出廠 331711080。
  - NOTHING A142 / Android 16（KernelSU）：觸發 Google Play 系統更新（110 MB，含 `com.google.android.art`），父交易 ready 後 30 秒內偵測並取消，3 秒確認完成；重開機後 ART 仍為出廠 360910040。
  - Redmi K30 5G / Android 12（Magisk）：原本因孤兒交易無法安裝，現可安裝；兩個 ready 非 ART 交易不再造成每 30 秒完整查詢。
  - 安裝耗時：Redmi K30 5G 2 秒、NOTHING A142 3 秒；Mi 11 Lite 因等待舊版服務釋放操作鎖為 15 秒。

## 2.2.1

- 背景監控首次成功掃描前，前兩次 PackageManager 查詢失敗顯示「等待系統服務」，仍每 30 秒重試；第三次起顯示「無法確認狀態」。成功掃描後不再使用啟動等待提示，真正解析錯誤與其他錯誤立即回報。
- 查詢失敗仍不執行 ART 變更；保存最近一次原始 stderr、stdout 查詢錯誤與退出碼至僅 root 可讀且有大小限制的 `query-error.log`。安裝、Action、`--once` 不隱藏錯誤，唯讀檢查不寫入紀錄。
- 啟動重試修改通過 127 項隔離回歸測試，包含實際 `service.sh` 迴圈的模擬；尚未進行此修改的裝置開機驗證。
- 修正 NOTHING Android 16 安裝預檢：明確尚未提交且未就緒、套件名稱為 null 的交易保留追蹤，不再阻擋其他已辨識 ART 交易的取消。
- 未辨識交易仍計入忙碌狀態並阻止 ART 解除，細節僅保留於診斷 log，不顯示於模組描述及 Action／狀態摘要；已提交、已就緒、欄位缺失或父子關係錯誤仍停止處理。
- 114 項隔離測試通過；NOTHING A142 實測安裝時取消一批 ART 更新，保留未辨識交易與其他三批非 ART 更新。重啟後確認原廠 ART 未變更、背景監控持續執行且取消統計按開機重置。
- 正式版本為 `v2.2.1` / `versionCode=223`，更新 Release ZIP 與線上更新資訊，可從 2.2.0 及先前測試版升級。

## 2.2.0

### 監控與取消

- 預設監控取消 ART 交易；增加 monitor_only 與 disable_auto_restore 開關。
- 共用嚴格解析器，支援新舊 session 欄位、驗證父子連結，查詢失敗不再當成沒有更新。
- 取消後重新查詢確認，限制同一 session 的重試次數。
- 安裝時先處理既有交易；等待解除重開機期間仍會取消新進來的 ART 更新。

### 系統解除與手動備援

- 已套用更新先備份，透過限定版本的系統解除介面處理；持久化等待重啟與驗證結果。
- 修正解除後 Factory 從壓縮容器切換為解壓映像時的誤判；核對 `original_apex` 內容雜湊後才確認還原，保留來源、版本與讀取失敗防護。
- 最後刪檔備援僅在 Action 通過前置檢查、備份雜湊比對及兩次按鍵確認後執行。
- 安裝、服務與 Action 共用操作鎖；停用旗標與衝突檢查涵蓋寫入入口。
- 開機早期不處理 APEX；背景服務不直接刪 ART 或 sessions，也不自動重開機。

### 相容性修正

- 修正 Note20 大型 Mainline 交易的子 ID 清單換行解析，包含數字中途折行；保留分隔符、重複 ID、截斷與父子關係驗證。
- 支援三星內建 ART 的 `_compressed.apex` 精確檔名；維持系統目錄、路徑、版本與交易安全檢查。
- 保留與出廠同版本的資料分區 ART 副本，不自動解除或提供刪檔備援，但仍攔截後續更新。版本相同不當成還原內容驗證成功。
- 支援三星 Active Session / Active Child Session 與 Finalized session 區段，維持父子連結驗證與非 ART 交易排除。
- 明確設定 dumpsys 逾時並拒絕 stdout 內的逾時輸出。
- 修正 Kitsune Action 繼承不存在的 TMPDIR 時只顯示「停止」：改用可用暫存路徑，並補齊初始化失敗原因。

### 狀態與統計

- 模組列表與 Action 改用易讀狀態，顯示本次開機成功取消次數與最後成功取消時間；兩者重開機後重置，只記錄已確認成功的取消。
- 新增唯讀 `service.sh --status` 摘要；成功統計採原子儲存，同筆交易去重，統計讀寫失敗不阻止原有 ART 保護。

### 驗證範圍

- 98 項隔離回歸測試通過，涵蓋交易解析、取消、解除、還原驗證、統計與手動備援防護。
- Samsung A55 已驗證待更新攔截、重開機、一般 Action 與已套用 ART 的系統解除回復；Note20 已驗證大型多套件交易解析與 ART 待更新攔截，其他三批非 ART 交易保留。
- 使用者回報三台裝置測試未發現問題；手動刪檔備援與其他 ROM 仍需獨立驗證。
- 正式版本為 `v2.2.0` / `versionCode=222`；更新 GitHub Release 與線上更新資訊，支援從 2.1.2 及先前測試版升級。

## 2.2.0-test1

- 以 PackageInstaller staged session guard 取代 raw APEX 檔案與 session 目錄刪除。
- 每 30 秒查詢 ready parent session，並每 5 分鐘完整掃描包含 ART 的 Mainline train。
- 測試版預設為 monitor-only；建立 `enable_session_abandon` 後才會取消父層 train。
- 不再停用 modulemetadata overlay，並等待 PackageManager 實際可用後再查詢。
- 新增 ART 未更新、等待重開機套用、已安裝更新三態判斷，歷史 applied session 不會誤判目前 Active 狀態。

## 2.1.2

- 安裝時拒絕與 `ART_Uninstall`、`ART_fix` 同時啟用。
- 開機時若偵測到衝突模組，在任何 APEX session 清理或 ART 移除前停止處理。
- 新增 Magisk `updateJson` 線上更新支援。
