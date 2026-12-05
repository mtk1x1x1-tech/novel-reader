# 追小說（novel-reader）

[![Flutter](https://img.shields.io/badge/Flutter-3.24+-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-3.5+-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS-green)](https://github.com/mtk1x1x1-tech/novel-reader/releases)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> **專為台灣使用者設計的繁體小說閱讀器**，支援 Android 與 iOS 雙平台。內建主流台灣書源，提供搜尋、離線下載、TTS 朗讀、書單管理、加密雲端同步等完整功能。

---

## ✨ 主要功能

| 功能 | 說明 |
|------|------|
| 🔍 **多書源搜尋** | 內建 `twkan.com`、`m.xsw.tw`、`tw.zhswx.com`、`69shuba.com` 四大書源，支援關鍵字搜尋、排行榜、貼網址直接開書 |
| 📖 **沉浸式閱讀** | 字級縮放、多種護眼配色主題、自動記錄閱讀進度、音量鍵翻頁、螢幕常亮、直式/橫式切換 |
| 📚 **TTS 朗讀** | 事件驅動架構，支援選擇語音引擎、調整語速、從任意段落開始、背景播放、計時關閉 |
| ⬇️ **智慧離線下載** | 併發 2 線程、自動節流防封鎖、斷點續傳、Cloudflare 驗證處理、**僅 Wi-Fi 下載模式**、批次全書/選章下載 |
| 🗂️ **書架管理** | 多重排序（最近閱讀、加入時間、書名、更新時間）、**書單（資料夾）＋ 標籤**雙重分類、關鍵字篩選、新章節紅點提醒 |
| 🔄 **加密雲端同步** | 書庫、閱讀進度、書單、標籤、書源設定 **AES-256-GCM 加密**後上傳至你自己的 WebDAV（支援 Nextcloud、OneDrive、Google Drive 等），或手動匯出/匯入加密備份檔 |
| 🩹 **內建修復工具** | 一鍵重置 iOS WebView（解決驗證碼轉圈、載入失敗等問題） |

---

## 📱 螢幕截圖

| 書架 | 閱讀器 | TTS 面板 | 書單/標籤 |
|------|--------|----------|-----------|
| ![書架](docs/screenshots/shelf.png) | ![閱讀器](docs/screenshots/reader.png) | ![TTS](docs/screenshots/tts.png) | ![書單](docs/screenshots/folders.png) |

---

## 🚀 快速開始

### 下載安裝
- **Android**：前往 [Releases](https://github.com/mtk1x1x1-tech/novel-reader/releases) 下載最新 `app-release.apk`
- **iOS**：下載 `novel-reader.ipa` 使用 [Sideloadly](https://sideloadly.io/) 或 [TrollStore](https://github.com/opa334/TrollStore) 側載（需每 7 天重簽，或使用 TrollStore 永久安裝）

### 從原始碼建置

**前置需求**
- Flutter SDK 3.24+ (Dart 3.5+)
- Android Studio / Xcode（iOS 建置需 macOS）

**Android APK**
```bash
# 必須從 ASCII 路徑執行（避免中文路徑編譯錯誤）
cd D:\LAB\novel_reader
flutter pub get
flutter analyze
flutter test
flutter build apk --release
# 產出：build/app/outputs/flutter-apk/app-release.apk
```

**Windows 一鍵出包（含驗證）**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\make_apk.ps1
```

**iOS IPA（Windows 本機交叉編譯，主流程）**
```powershell
# 需已設定 xcross 工具鏈（見 HANDOVER.md）
$env:PATH = 'C:\Users\Mark\AppData\Local\NS Port Builder\tools\llvm-mingw-20261020\bin;D:\LAB\FlutterSDK\flutter-3.47.6\bin;D:\LAB\FlutterSDK\xcross-2.1.3\bin;' + [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User') + ';' + $env:PATH
flutter.bat pub get
flutter.bat test --no-pub
xcross flutter build --release --ipa --no-pub --build-name 1.9.0 --build-number 9
# 產出：build\xcross-ios\novel-reader-windows.ipa
```

> 詳細建置流程、iOS 免 macOS 側載教學、xcross 環境設定請見 [HANDOVER.md](HANDOVER.md)

---

## 📦 專案結構

```
lib/
├── main.dart                 # 程式進入點
├── l10n/                     # 多語系（繁體中文）
├── models/                   # 資料模型
├── services/                 # 核心服務
│   ├── sync_service.dart     # 雲端同步（加密/WebDAV）
│   ├── download_service.dart # 下載管理
│   ├── tts_service.dart      # TTS 朗讀
│   └── source/               # 書源解析器
├── ui/                       # 介面頁面
│   ├── shelf_page.dart       # 書架
│   ├── reader_page.dart      # 閱讀器
│   ├── sync_page.dart        # 同步設定
│   └── ...
└── widgets/                  # 共用元件
```

---

## 🔐 隱私與安全

- **零遙測**：完全離線可用，無任何使用者行為追蹤
- **本地加密**：同步資料在本地以 AES-256-GCM 加密後才上傳，伺服器無法解密
- **自架資料**：WebDAV 伺服器由你自己掌控（Nextcloud、自架、雲端硬碟皆可）
- **無廣告、無內購、無帳號系統**

---

## 🤝 貢獻指南

歡迎 Issue 與 PR！請先閱讀：
- [RULES.md](RULES.md) — 開發環境規範、編碼風格、提交規則
- [HANDOVER.md](HANDOVER.md) — 專案架構、書源擴充、建置流程完整說明

**提交前檢查清單**
- [ ] `flutter analyze` → 0 issues
- [ ] `flutter test` → 全部通過
- [ ] `dart run tool/check_encoding.dart .` → 編碼正確
- [ ] 新增字串已加入 `lib/l10n/strings.dart`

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