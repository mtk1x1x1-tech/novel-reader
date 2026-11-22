/// App 版本資訊。
///
/// 每次交付新版時更新這裡 —— 手機上「設定 → 關於 → 版本」會直接顯示，
/// 用來確認目前裝的是哪一版、有沒有更新成功。
const String appVersion = '1.8.0';

/// 這一版的建置日期（同一天可能出多版，用備註分辨）
const String appBuildStamp = '2026-11-03';

/// 這一版包含的內容（一眼看出和舊版的差別）
const String appBuildNote = '書單（資料夾）＋標籤＋篩選；書源失效可重新綁定；'
    '僅 Wi-Fi 下載；封面磁碟快取（重開秒開）；xsw 間歇性斷線自動重試；'
    'iOS 驗證轉圈修復（設定 → 修復網頁元件）；iOS 頂部誤觸修正；'
    '刪除的書可重新加入';

String get appVersionText => '$appVersion（$appBuildStamp）';
