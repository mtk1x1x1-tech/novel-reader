# 追小說（novel_reader）

台灣繁體小說閱讀器（Android + iOS）。內建書源（twkan.com、m.xsw.tw、tw.zhswx.com、69shuba.com），
可搜尋、貼網址開書、離線閱讀、批次下載、TTS 朗讀、書單／標籤整理、雲端同步（加密 WebDAV）。

> **接手本專案前請先讀：[HANDOVER.md](HANDOVER.md)（完整交接手冊）／[RULES.md](RULES.md)（開發機環境與工作規則）。**

---

## 功能

- 🔍 **搜尋書籍／排行榜／貼網址開書**（內建 4 書源＋可匯入自訂書源設定檔）
- 📖 **閱讀器**：字級縮放、多種配色主題、自動記錄進度、音量鍵翻章、螢幕常亮
- 📚 **TTS 朗讀**（事件驅動、可選語音／語速／從任意段落開始）
- ⬇️ **離線下載**：併發 2、自動節流避免被站方封鎖、暫停／續傳、Cloudflare 互動驗證、**僅 Wi-Fi 模式**
- 🗂️ **書架**：最近閱讀／加入時間／書名／更新時間排序（SQL 直接排）、**書單（資料夾）＋標籤**、篩選、紅點新章徽章
- 🔄 **雲端同步**：書庫／閱讀進度／書單／標籤／書源，AES-256-GCM 加密後放你自己的雲端（WebDAV，或手動檔案同步）；同步後顯示「這次做了什麼」
- 🩹 **內建修復**：設定 →「修復網頁元件」可一鍵重置 iOS 內建瀏覽器（驗證一直轉圈時用）

## 建置

```bash
cd D:\LAB\novel_reader          # ASCII 路徑 junction（不要用中文路徑跑 flutter！）
flutter analyze                # 應為 No issues found
flutter test                   # 15/15
flutter build apk --release    # 產出 build/app/outputs/flutter-apk/app-release.apk
```

Windows 上請從 `D:\LAB\novel_reader` 執行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\tool\make_apk.ps1`。直接在專案建置，不再複製到其他目錄；勿從中文路徑啟動 Flutter。

`D:\LAB\novel_reader` 是實體目錄；舊中文路徑保留為相容 junction。各版 APK 和 IPA 統一放在 `release\<版號>\`。

## iOS

不需要 macOS：Codemagic（免費 macOS 實例）建置未簽章 App → 下載 `Runner-unsigned.zip` → 用 Windows + Sideloadly 免費 Apple ID 側載：

```powershell
Expand-Archive Runner-unsigned.zip  →  得到 Runner.app
New-Item -ItemType Directory Payload -Force; Copy-Item Runner.app Payload\ -Recurse
tar.exe --format zip -cf novel-reader.ipa Payload    # 不要用 Compress-Archive（路徑會用反斜線、Sideloadly/iLoader 不認）
```

詳細步驟與 Notes 見 HANDOVER.md 第 5 節。
