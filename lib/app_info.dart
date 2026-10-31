/// App 版本資訊。
///
/// 每次交付新版時更新這裡 —— 手機上「設定 → 關於 → 版本」會直接顯示，
/// 用來確認目前裝的是哪一版、有沒有更新成功。
const String appVersion = '1.7.0';

/// 這一版的建置日期（同一天可能出多版，用備註分辨）
const String appBuildStamp = '2026-10-31';

/// 這一版包含的內容（一眼看出和舊版的差別）
const String appBuildNote = '雲端同步：書庫／閱讀進度／書籤／書源以 AES-256-GCM 加密後'
    '同步到自己的雲端（WebDAV 可自動；也可匯出／匯入檔案手動同步）';

String get appVersionText => '$appVersion（$appBuildStamp）';
