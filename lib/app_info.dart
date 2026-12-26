/// App 版本資訊。
///
/// 每次交付新版時更新這裡 —— 手機上「設定 → 關於 → 版本」會直接顯示，
/// 用來確認目前裝的是哪一版、有沒有更新成功。
const String appVersion = '1.11.0';

/// 這一版的建置日期（同一天可能出多版，用備註分辨）
const String appBuildStamp = '2026-12-26';

/// 這一版包含的內容（一眼看出和舊版的差別）
const String appBuildNote = '排版自訂、音量鍵／藍牙翻頁、下一章預抓；搜尋歷史、已收藏、跨源合併換源；離線容量、更新失敗提示、檢查新版本；'
    'TTS 跨章自動續聽、睡眠計時、背景／鎖屏續播；'
    '閱讀器內目錄抽屜＋章／段進度條；'
    '69書吧簡體內容離線轉繁體（台灣用語）';

String get appVersionText => '$appVersion（$appBuildStamp）';
