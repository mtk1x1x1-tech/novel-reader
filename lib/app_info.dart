/// App 版本資訊。
///
/// 每次交付新版時更新這裡 —— 手機上「設定 → 關於 → 版本」會直接顯示，
/// 用來確認目前裝的是哪一版、有沒有更新成功。
const String appVersion = '1.9.2';

/// 這一版的建置日期（同一天可能出多版，用備註分辨）
const String appBuildStamp = '2026-12-26';

/// 這一版包含的內容（一眼看出和舊版的差別）
const String appBuildNote = '多源搜尋：一次關鍵字搜全部書源，'
    '結果依書源分組、先到先顯示；'
    '書源浮水印清理收斂（站方字串移出全域）';

String get appVersionText => '$appVersion（$appBuildStamp）';
