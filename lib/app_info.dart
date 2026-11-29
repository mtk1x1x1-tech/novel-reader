/// App 版本資訊。
///
/// 每次交付新版時更新這裡 —— 手機上「設定 → 關於 → 版本」會直接顯示，
/// 用來確認目前裝的是哪一版、有沒有更新成功。
const String appVersion = '1.9.0';

/// 這一版的建置日期（同一天可能出多版，用備註分辨）
const String appBuildStamp = '2026-11-29';

/// 這一版包含的內容（一眼看出和舊版的差別）
const String appBuildNote = '封面改版：沒有封面自動生成文字封面（不連網）；'
    '修正相對封面網址載不出來的問題；'
    '可手動更換封面（其他書源搜尋／貼網址／從相簿）與刪除封面；'
    '書單（資料夾）＋標籤＋篩選；書源失效可重新綁定；'
    '僅 Wi-Fi 下載；封面磁碟快取（重開秒開）';

String get appVersionText => '$appVersion（$appBuildStamp）';
