# 追小說（novel_reader）

追小說專用 App（Android + iOS）。內建兩個書源，可搜尋、貼網址開書、離線閱讀、批次下載全書章節。

## 內建書源

| 書源 | 網站 | 備註 |
|---|---|---|
| 台灣小說網 | `twkan.com` | 有 Cloudflare 驗證，App 會自動開 WebView 過驗證並沿用 cookie |
| 台灣小說網 xsw | `m.xsw.tw` | 手機版、UTF-8 繁體、無反爬（需包 Certum 中繼憑證資產） |
| 宙斯小說 | `tw.zhswx.com` | UTF-8 繁體、無反爬、憑證鏈完整 |

## 功能

- 🔍 **搜尋書籍**（三個書源）／**貼網址直接開書**／**排行榜瀏覽**（各站熱門/完本/分類榜）
- 📖 **閱讀器**：字級縮放、四種配色、自動記錄進度（章節＋頁內位置）、
  **音量鍵翻章（Android）**、**閱讀時螢幕常亮**
- ⬇️ **批次下載**：併發 4、自動跳過已下載、可暫停／續傳／取消／重試失敗章節
- 🔄 **更新檢查**：
  - 開書架自動掃描（5 分鐘節流）→ 有新章節的書顯示紅色「新 N」徽章（持久化）
  - **背景定時檢查（Android）**：workmanager 週期任務 + 本地通知「《書名》有更新」
    ，頻率可選 1 小時／6 小時／每天；背景遇到 CF 驗證會通知回 App 驗證
  - Cloudflare cookie 與 UA 持久化，重開 App 不必重新驗證
- 🗂️ **書架**：書名/最近閱讀/加入時間/更新時間排序、
  卡片「⋯」選單移除書籍（長按也有）、徽章開書後自動清除
- 🗄️ 本機資料庫（sqflite）保存，離線完全可讀；下載內容純離線自用

## ⚠️ 建置注意事項（本機環境專用）

1. **請用純 ASCII 路徑建置**：`D:\LAB\novel_reader`（這是指向 `D:\LAB\小說\novel_reader` 的 junction）。
   原因：Dart 分析器／LSP 對含中文的路徑會崩潰（FormatException in LSP channel）。
   若 junction 遺失，重建：
   ```powershell
   New-Item -ItemType Junction -Path 'D:\LAB\novel_reader' -Target 'D:\LAB\小說\novel_reader'
   ```

2. **AGP 版本刻意鎖在 8.13.0**（`android/settings.gradle.kts`）。
   原因：AGP 9.x 停用 `getDefaultProguardFile('proguard-android.txt')`，
   而 `flutter_inappwebview_android 1.1.3` 還在用它，用 AGP 9 建置會直接失敗。
   等 flutter_inappwebview 更新後可改回 9.x。

3. **Kotlin 增量編譯已關閉**（`android/gradle.properties` 內 `kotlin.incremental=false`）。
   原因：pub 快取在 C:、專案在 D:，Kotlin 增量編譯器的
   RelocatableFileToPathConverter 不支援跨磁碟機路徑。

## 建置

```powershell
cd D:\LAB\novel_reader

# 分析（應為 No issues found）
flutter analyze

# 測試
flutter test

# Android release APK（產出 build\app\outputs\flutter-apk\app-release.apk）
flutter build apk --release

# 若要給特定架構更小的包
flutter build apk --split-per-abi
```

## 簽章（正式 release 金鑰）

- 金鑰庫：`android/app/novel-reader.jks`，簽署資訊在 `android/key.properties`
  （**含密碼，僅供本機使用，切勿外流或上傳**）
- 簽署者：`CN=Zhui XiaoShuo, OU=Personal, O=NovelLab, L=Taipei, C=TW`
- 用途：debug 簽署的側載 APK 常被手機防毒/Play Protect 誤報，
  正式金鑰簽署可大幅降低誤報，且之後更新可用同一身份覆蓋安裝
- 之後所有 release 版都會自動用這把金鑰簽署（`android/app/build.gradle.kts` 已設定）

## TLS 憑證鏈修正（m.xsw.tw）

m.xsw.tw 的伺服器**只送葉憑證、缺中繼憑證**（Certum DV TLS G2 R39 CA）。
瀏覽器會自動透過 AIA 補抓所以看不出問題，但 Android 上的 Dart/BoringSSL
不做 AIA → `HandshakeException(CERTIFICATE_VERIFY_FAILED)`。

解法：把中繼憑證包進 `assets/certs/certum_dv_tls_g2_r39_ca.pem`，
`main.dart` 啟動時加入 `SecurityContext` 信任庫。
（若未來該站換憑證機構，需更新這個資產）

## 安裝到 Android 手機

1. 把 `build\app\outputs\flutter-apk\app-release.apk` 傳到手機
2. 點開安裝（需允許「安裝未知來源應用程式」）
3. 開 App → 探索 → 搜尋或貼網址 → 加入書架 → 批次下載

## iOS 建置

需要 macOS + Xcode：

```bash
cd novel_reader/ios
pod install
# 用 Xcode 開 Runner.xcworkspace，或
flutter build ipa
```

## 專案結構

```
lib/
├── main.dart                  # App 進入點、Provider 註冊
├── models/models.dart         # Book / ChapterRef / ChapterContent / DownloadState
├── sources/
│   ├── novel_source.dart      # 書源抽象介面
│   ├── twkan_source.dart      # twkan.com（UTF-8 + Cloudflare）
│   ├── xsw_source.dart        # m.xsw.tw（UTF-8 繁體、分頁目錄、增量追更）
│   ├── clean.dart             # 內文清潔（廣告／浮水印／花俏Unicode過濾）
│   └── source_registry.dart   # 書源登錄檔 + 貼網址判別
├── services/
│   ├── http_service.dart      # cookie 管理、UA、CF challenge 偵測
│   ├── cf_solver.dart         # WebView 過 Cloudflare 驗證、橋接 cookie
│   ├── db.dart                # sqflite：books / chapters(+content)
│   ├── library_service.dart   # 書架、閱讀進度
│   ├── download_manager.dart  # 批次下載佇列（併發4、暫停續傳）
│   └── settings.dart          # 閱讀器設定
└── ui/
    ├── bookshelf_page.dart    # 書架
    ├── search_page.dart       # 搜尋 + 貼網址
    ├── book_detail_page.dart  # 詳情 + 目錄 + 批次下載 + 檢查更新
    ├── reader_page.dart       # 閱讀器
    ├── downloads_page.dart    # 下載管理
    ├── guards.dart            # CF 驗證自動導流 helper
    └── widgets.dart           # 封面圖（走 cookie 的 CoverImage）
```
