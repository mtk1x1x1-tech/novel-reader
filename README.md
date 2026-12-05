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

## 🚀 快速開始

### 下載安裝
- **Android**：前往 [Releases](https://github.com/mtk1x1x1-tech/novel-reader/releases) 下載最新 `app-release.apk`
- **iOS**：下載 `novel-reader.ipa` 使用 [Sideloadly](https://sideloadly.io/) 或 [TrollStore](https://github.com/opa334/TrollStore) 側載

### 從原始碼建置

**前置需求**
- Flutter SDK 3.24+ (Dart 3.5+)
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

歡迎 Issue 與 PR！

**提交前檢查清單**
- [ ] `flutter analyze` → 0 issues
- [ ] `flutter test` → 全部通過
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