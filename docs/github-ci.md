# 用 GitHub 編譯（Android + iOS）

> **如果 GitHub 帳號被停用（push 時出現
> `remote: Your account is suspended` 或 `403`）**
>
> 這是帳號層級的問題，跟程式與 repo 無關。處理方式：
> 1. 先申訴：<https://support.github.com> → 選「Appeal a suspension」，
>    附上帳號 `mtk2x2` 與 repo 網址；同時檢查註冊信箱有沒有 GitHub 的通知信（通常會寫原因）
> 2. 常見原因：帳號被系統判定異常活動、需要身分驗證、付款問題、或是新帳號大量推送
> 3. **不要急著另開新帳號**（可能被視為規避而一起停用）；先申訴
>
> 在等待期間，iOS／Android 都可以改用 **Codemagic**（見下方第 7 節），
> 或用「單檔備份」把整個 repo 帶去 GitLab／Bitbucket：
> `git bundle create D:\LAB\novel-reader-backup.bundle --all`（已產生一份）

這份文件說明如何用 **GitHub Actions 的 macOS runner 編譯 iOS**（不需要自己有 Mac），
以及 Android APK 的自動建置。所有設定都放在 `.github/workflows/`。

---

## 1. 先講結論：能做到什麼、不能做什麼

| 目標 | 可行？ | 說明 |
|---|---|---|
| 在 GitHub 上**編譯 iOS**（產出 `.app`／`.ipa`）| ✅ | macOS runner 內建 Xcode，`flutter build ios` 可以直接跑 |
| 產出**未簽章** `.app`（zip）| ✅ | 用 Sideloadly / AltStore 搭配自己的 Apple ID 簽名後安裝 |
| 直接上 **TestFlight** | ✅（需付費開發者）| 需要發佈憑證＋描述檔＋App Store Connect API Key（見下方 secrets）|
| 產出**可安裝到你的 iPhone** 的檔案，而不經過任何簽章 | ❌ | iOS 的安全模型要求簽章，這步一定要有 Apple ID（免費或付費）|

**免費 Apple ID**：可以用 Sideloadly/AltStore 安裝 **未簽章 `.app`**，
但憑證 **7 天要重簽一次**，而且簽名這一步需要一台電腦（Windows 也可以，用 Sideloadly）。
**付費開發者（$99/年）**：可用 TestFlight，裝一次就好、自動更新，多台裝置都行 → 長期最省事。

---

## 2. 一次性設定

### 2-1. 建立 repo 並推上去（**一定要 private**）

```bash
cd D:\LAB\novel_reader
git init                     # 若還沒初始化
git add -A
git commit -m "init: 追小說 App"
git branch -M main
git remote add origin https://github.com/<你的帳號>/novel-reader.git
git push -u origin main
```

> ⚠️ 這個 repo 會包含原始碼；**簽章金鑰不會**被包含（`.gitignore` 已排除
> `android/key.properties`、`*.jks`、`build/`、`ios/Pods/`）。
> 請務必設成 **Private**：內容含書源設定與個人閱讀習慣的程式碼。

### 2-2. Android 簽章 Secrets（可選，建議設）

到 GitHub repo → **Settings → Secrets and variables → Actions → New repository secret**：

| Secret | 內容 | 怎麼產生 |
|---|---|---|
| `ANDROID_KEYSTORE_BASE64` | 金鑰檔的 base64 | `certutil -encode novel-reader.jks out.txt`（Windows）後把內容去掉頭尾註解行；或 Git Bash：`base64 -w0 novel-reader.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | store 密碼 | 你原本的密碼 |
| `ANDROID_KEY_ALIAS` | `novel-reader` | 你原本的 alias |
| `ANDROID_KEY_PASSWORD` | key 密碼 | 你原本的密碼 |

沒設定也**可以**跑（會用臨時金鑰建置，僅供測試安裝，無法覆蓋你手機上的正式版本）。

### 2-3. iOS Secrets（只有要上 TestFlight 才需要）

| Secret | 內容 |
|---|---|
| `IOS_TEAM_ID` | Apple Developer 帳號的 Team ID（10 碼）|
| `IOS_DIST_CERT_P12` | 發佈憑證 `.p12` 的 base64 |
| `IOS_DIST_CERT_PASSWORD` | 匯出 `.p12` 時設的密碼 |
| `IOS_PROVISIONING_PROFILE` | App Store 描述檔 `.mobileprovision` 的 base64 |
| `APPSTORE_API_KEY_ID` / `APPSTORE_API_ISSUER_ID` / `APPSTORE_API_KEY_P8` | App Store Connect → Users and Access → Integrations → App Store Connect API 產生的金鑰（`AuthKey_XXX.p8` 的內容）|

---

## 3. 三條 workflow

| Workflow | 時機 | 產物 |
|---|---|---|
| **CI (analyze + test)** | 每次 push / PR | 只做品質關卡（`flutter analyze`＋`flutter test`），不產檔 |
| **Android APK** | push 到 main（動到 lib/android/pubspec）或手動 | `novel-reader-apk`（`app-release.apk`）|
| **iOS build** | push 到 main（動到 lib/ios/pubspec）或手動 | `iOS-unsigned-app`（`Runner-unsigned.zip`）；有簽章 secrets 時再加 `iOS-ipa` 並上傳 TestFlight |

產物在這裡下載：repo → **Actions** → 選一次執行 → 頁面下方 **Artifacts**。

---

## 4. 在 iPhone 上安裝

### A. 免費路線（未簽章 `.app` + Sideloadly）
1. 下載 Actions 的 `iOS-unsigned-app`，解壓得到 `Runner.app`
2. 把 `Runner.app` 打包成 zip，用電腦上的 **Sideloadly**（Windows 可用）選擇該 zip、輸入你的 Apple ID → 安裝到 iPhone
3. 手機設定 → 一般 → VPN與裝置管理 → 信任你的開發者憑證
4. **7 天後要再簽一次**（免費帳號限制）

### B. TestFlight（付費，推薦）
1. 設好上面 2-3 的 Secrets → 跑 **iOS build** → 簽章那條會自動上傳
2. 到 App Store Connect → TestFlight → 加入自己為測試者 → iPhone 裝 TestFlight 安裝

---

## 5. 已知注意事項（第一次跑 CI 很可能要迭代）

- 我們**沒有 Mac**，所以 iOS 的 `xcodebuild` 第一次是由 CI 執行；
  workflow 已包含 `flutter analyze`／`flutter test`，建置錯誤會直接顯示在 log。
- `ios/Podfile` 已補上（原本缺，缺它 `pod install` 會失敗）。
- Xcode 專案的 `DEVELOPMENT_TEAM` 由 CI 從 `IOS_TEAM_ID` 寫入（`sed`）。
- iOS 特有功能仍建議實機驗證：Cloudflare 驗證頁（WebView）、TTS 語音、通知、
  背景整理、檔案選擇（匯出／匯入同步檔）、Keychain（同步密碼）。
- 之後要加 **iCloud 自動同步**：只需新增一個 `ICloudBackend`（實作既有的
  `SyncBackend`）＋一小段 Swift 通道，同步引擎完全不用改。

---

## 6. 其他 Git 服務與 CI（GitHub 不能用的時候）

| 服務 | 免費方案能不能編 iOS | 備註 |
|---|---|---|
| **Codemagic** | ✅ **每月 500 分鐘 macOS** | Flutter 專用 CI，最推薦；可連 GitLab／Bitbucket／GitHub，也能直接上傳 zip |
| GitHub Actions | ✅（macOS runner 免費額度較少）| 目前帳號被停用中 |
| GitLab.com | ❌ 免費方案沒有 macOS runner | 只有 Linux runner → 可編 Android，iOS 要自備 runner |
| Bitbucket Pipelines | ❌ 沒有 macOS runner | 同上 |
| 自架 Gitea + 自己的 Mac | ✅ | 有 Mac 再說 |

### 用 Codemagic 編 iOS（不需要 GitHub）

1. 到 <https://codemagic.io> 註冊（可用 Google／GitLab／Bitbucket 登入）
2. **Add application** → 選 repo；或直接把專案壓縮成 zip 上傳
3. 設定檔模式選 **`codemagic.yaml`**（專案裡已備好 `codemagic.yaml`）
4. 執行 **`ios-unsigned`** workflow → 下載 `Runner-unsigned.zip` → 用 Sideloadly 安裝
5. 有付費開發者帳號的話，在 Codemagic 後台建立 App Store Connect 整合，
   再把 `codemagic.yaml` 裡 `integrations.app_store_connect` 的名稱改成你設的名稱，
   執行 **`ios-testflight`** 就會自動上傳 TestFlight

### 把 repo 帶去別的服務

```bash
# 從備份檔在新位置還原（例如 GitLab）
git clone D:\LAB\novel-reader-backup.bundle novel-reader
cd novel-reader
git remote set-url origin https://gitlab.com/<帳號>/novel-reader.git
git push -u origin main
```

## 7. 版本號

App 版本顯示在 `lib/app_info.dart`（設定 → 關於）。
每次交付前更新 `appVersion` / `appBuildStamp` / `appBuildNote`，
這樣在任何裝置上都能確認裝到哪一版（含 CI 產物）。
