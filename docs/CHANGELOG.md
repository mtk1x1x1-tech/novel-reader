# 改版紀錄（CHANGELOG）

> **維護規則（專案鐵律）：任何更動都應該寫文件。**
> 功能、修復、重構、CI、文件調整——每次 commit 都要在本檔對應版本下補一條；
> 還沒 bump 版本的變更先記在「未发布」區塊，bump 時再歸入該版。
> 交接時以本檔＋git log 為準，不靠記憶。

格式參考 [Keep a Changelog](https://keepachangelog.com/zh-TW/1.1.0/)，版本號對應 `pubspec.yaml`。

---

## 未發布

（暫無）

---

## 1.11.0+13（2026-12-26）— 中價值七項

- **排版自訂**：行距、段距、左右邊距、字體（預設／宋體），閱讀器內設定面板即改即見，SharedPreferences 持久化。
- **音量鍵翻頁／藍牙翻頁器**：
  - Android：`MainActivity` 攔截音量鍵、耳機／藍牙媒體鍵、PageUp/Down，經 `novel_reader/keys` channel 送 Flutter；設定開關控制（關閉時音量鍵照常調音量）。
  - iOS：`MPRemoteCommandCenter` next/previous 處理藍牙／耳機鍵（iOS 音量鍵無法可靠攔截）。
  - 新增 `lib/services/hardware_keys.dart` 統一介面。
- **下一章預抓**：章節載入成功後 idle 2 秒預抓下一章存 DB，失敗靜默忽略。
- **搜尋體驗**：搜尋歷史（最多 20 筆，chip 點選重搜）、結果標「★ 已收藏」、跨源同書合併（書名＋作者相同合為一筆）＋其他書源 chip 一鍵換源。
- **離線容量管理**：設定頁與下載頁顯示已下載內容總佔用（bytes／章數／本數）；一鍵清除已下載內容（保留目錄、閱讀進度、書籤，下次開章重新下載）。DB 新增 `offlineUsage()`、`clearAllDownloadedChapters()` 等。
- **更新失敗提示**：書架掃描個別書失敗不再全吞——前景 SnackBar「N 本無法更新」，背景檢查失敗 → 系統通知。
- **檢查新版本**：設定頁手動打 GitHub Releases API 比對版本，有新版開下載頁（`url_launcher`）；無遙測；API 回非 JSON 時退回 HTML 解析。
- **CI／Release**（`d3d7a07`、`ed030dc`）：
  - push main 自動建立 GitHub Release：tag 取 `pubspec.yaml` 版本（`vX.Y.Z`），Android 傳 `app-release.apk`、iOS 傳 `novel-reader.ipa`，說明自動帶 `appBuildNote`。
  - Release 規則（新版 push 必須有對應 Release）記入 `docs/github-ci.md` §3-1。

---

## 1.10.0+12（2026-12-25）— 高價值四項

- **多書籤＋段落級閱讀進度**（`ecb46f8`）：DB v5、同步 v2；書籤可多個、進度記到段落＋段內偏移（換字級／主題／螢幕寬度不跑位）。
- **TTS 補完**（`2e060a5`）：跨章自動續聽、睡眠計時（15／30／60 分或唸完本章）、背景／鎖屏續播；Android doze channel＋`WAKE_LOCK`、iOS `UIBackgroundModes: audio`。
- **目錄抽屜**（`dc4173a`）：閱讀器內側拉目錄、快速跳章、章／段進度條。
- **69書吧簡轉繁**（`4fd6b15`）：簡體內容離線轉繁體（台灣用語，例：軟件→軟體），OpenCC 字典內建（`hant.dart`、`opencc_data.dart`）。

---

## 1.9.2+11（2026-12-24 前後）

- **探索頁「全部書源」多源搜尋**（`007f133`）：平行搜全部書源、先到先顯示、逐源獨立錯誤標註（CF 驗證不互相蓋台）。
- **重構去同質化**（淨減 296 行）：`HttpService._send()`、`SyncService._runBusy()`、CF 判定收斂單一函式、`bootstrap.dart` 服務組裝、背景檢查收斂 `LibraryService`、services 層字串下沉 `S.*`、TTS 抽成 `TtsController`。
- **CI**：iOS runner 改 `macos-26-intel`（workmanager_apple 需 Xcode 26 SDK；arm64 池容量不足改 Intel）；runner 直接打包 `.ipa` artifact。

---

## 1.9.1（2026-12-23 前後）

- 修復：更新版本後同步帳號密碼消失——啟動時預載、未載入前不寫入、Android 不再自動清空加密儲存、密碼寫入回讀確認。

---

## 待實機驗證（持續更新）

- TTS：朗讀播放／暫停／換章／換聲、跨章自動續聽、睡眠計時、背景／鎖屏續播。
- 音量鍵翻頁（Android 實機）、藍牙翻頁器／耳機媒體鍵（Android＋iOS）。
- 檢查新版本（手機端打 GitHub API）。
