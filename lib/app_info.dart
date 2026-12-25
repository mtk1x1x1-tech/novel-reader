/// App 版本資訊。
///
/// 每次交付新版時更新這裡 —— 手機上「設定 → 關於 → 版本」會直接顯示，
/// 用來確認目前裝的是哪一版、有沒有更新成功。
const String appVersion = '1.9.1';

/// 這一版的建置日期（同一天可能出多版，用備註分辨）
const String appBuildStamp = '2026-12-06';

/// 這一版包含的內容（一眼看出和舊版的差別）
const String appBuildNote = '修復更新版本後同步帳號密碼消失：'
    '啟動時預載、未載入前不寫入；'
    'Android 不再自動清空加密儲存；'
    '密碼寫入回讀確認';

String get appVersionText => '$appVersion（$appBuildStamp）';
