# 追小說（novel-reader）

[![Flutter](https://img.shields.io/badge/Flutter-3.47+-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-3.13+-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS-green)](https://github.com/mtk1x1x1-tech/novel-reader/releases)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **專為台灣使用者設計的繁體小說閱讀器**，支援 Android 與 iOS 雙平台。內建主流台灣書源，提供搜尋、離線下載、TTS 朗讀、書單管理、加密雲端同步等完整功能。

> 🌐 **同名網頁版**：另有 PWA 網頁版，原始碼在 `D:\LAB\小說\web`，已部署於 docker01（<http://192.168.10.210:8790/>）。部署與維運見 `../交接說明.md`，功能說明見 `../web/README.md`。

---

## ✨ 主要功能

| 功能 | 說明 |
|------|------|
| 🔍 **多書源搜尋** | 內建 `twkan.com`、`m.xsw.tw`、`tw.zhswx.com`、`69shuba.com` 四大書源，支援關鍵字搜尋、排行榜、貼網址直接開書；`69shuba.com` 簡體內容自動離線轉繁體（台灣用語，例：軟件→軟體） |
| 📖 **沉浸式閱讀** | 字級縮放、多種護眼配色主題、段落級閱讀進度（換字級／主題不跑位）、多書籤（長按段落加入）、閱讀器內目錄抽屜快速跳章、章／段進度條、螢幕常亮 |
| 📚 **TTS 朗讀** | 事件驅動架構，支援選擇語音引擎、調整語速、從任意段落開始、整章唸完自動接下一章、睡眠計時（15／30／60 分鐘或唸完本章停止）、背景／鎖屏續播 |
| ⬇️ **智慧離線下載** | 併發 2 線程、自動節流防封鎖、斷點續傳、Cloudflare 驗證處理、**僅 Wi-Fi 下載模式**、批次全書/選章下載 |
| 🗂️ **書架管理** | 多重排序（最近閱讀、加入時間、書名、更新時間）、**書單（資料夾）＋ 標籤**雙重分類、關鍵字篩選、新章節紅點提醒 |
| 🔄 **加密雲端同步** | 書庫、閱讀進度、書籤、書單、標籤、書源設定 **AES-256-GCM 加密**後上傳至你自己的 WebDAV（支援 Nextcloud、OneDrive、Google Drive 等），或手動匯出/匯入加密備份檔 |
| 🩹 **內建修復工具** | 一鍵重置 iOS WebView（解決驗證碼轉圈、載入失敗等問題） |

---

## 🚀 快速開始

### 下載安裝
- **Android**：前往 [Releases](https://github.com/mtk1x1x1-tech/novel-reader/releases) 下載最新 `app-release.apk`
- **iOS**：下載 `novel-reader.ipa` 使用 [Sideloadly](https://sideloadly.io/) 或 [TrollStore](https://github.com/opa334/TrollStore) 側載

### 從原始碼建置

**前置需求**
- Flutter SDK 3.47.7（與 CI 相同版本；Dart 3.13.5+）
- Android Studio / Xcode（iOS 建置需 macOS）

**Android APK**
```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
# 產出：build/app/outputs/flutter-apk/app-release.apk
```

**iOS IPA**
```bash
flutter pub get
flutter test
flutter build ipa --release
# 或使用 xcross 於 Windows 交叉編譯（需額外工具鏈設定）
```

---

## 📦 專案結構

```
lib/
├── main.dart                 # 進入點：服務裝配＋三頁主畫面（書架／探索／下載）
├── app_info.dart             # App 版本資訊（「關於」頁顯示；CI 檢查與 pubspec 一致）
├── l10n/strings.dart         # 繁中字串（S.*）
├── models/                   # Book／ChapterRef／SourceDef／CustomRule／SyncPayload
├── services/                 # HttpService、WebFetcher、CfSolver、AppDatabase、
│                             # LibraryService、DownloadManager、SyncService（加密＋WebDAV）、
│                             # SettingsService、CoverDiskCache、BackgroundChecker
├── sources/                  # 4 個內建書源（twkan／xsw／zhswx／shuba）＋
│                             # 宣告式／自訂引擎＋清洗解析工具＋hant.dart 簡轉繁（OpenCC 字典）
└── ui/                       # 書架／搜尋／下載／閱讀器＋子頁面＋共用元件
```

---

## 🔐 隱私與安全

- **零遙測**：完全離線可用，無任何使用者行為追蹤
- **本地加密**：同步資料在本地以 AES-256-GCM 加密後才上傳，伺服器無法解密
- **自架資料**：WebDAV 伺服器由你自己掌控（Nextcloud、自架、雲端硬碟皆可）
- **無廣告、無內購、無帳號系統**

---

## 🤝 貢獻指南

歡迎 Issue 與 PR！

**開發守則：任何更動都應該寫文件。** 每次變更同步更新：
1. 本 README（功能表、專案結構、建置說明有變時）
2. `docs/CHANGELOG.md`（該版本補一條；未 bump 版本的變更記「未發布」區塊）

**提交前檢查清單**
- [ ] `flutter analyze` → 0 issues
- [ ] `flutter test` → 全部通過
- [ ] 新增字串已加入 `lib/l10n/strings.dart`
- [ ] **任何更動都已寫入 `docs/CHANGELOG.md`**（功能／修復／重構／CI／文件都要補一條）

---

## 📄 授權條款

MIT License — 詳見 [LICENSE](LICENSE)

---

## 🙏 致謝

- [flutter_inappwebview](https://github.com/pichillilorenzo/flutter_inappwebview) — 功能強大的 WebView
- [flutter_tts](https://github.com/dlintosh/flutter_tts) — 跨平台 TTS
- [sqflite](https://github.com/tekartik/sqflite) — 本地資料庫
- 所有測試與回饋的使用者

---

> **免責聲明**：本專案僅供個人學習與研究使用，請遵守各網站服務條款，勿用於商業用途或大量爬蟲。書源解析器僅示範技術實作，請支持正版小說。