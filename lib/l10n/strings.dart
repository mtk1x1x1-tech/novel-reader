/// UI 字串集中管理（E6：字串集中）
///
/// 規則：
/// - 使用者看得到的文字集中放在這裡（`S.xxx`），不再散落在各 UI 檔；
///   新頁面直接引用，舊頁面改到時順手遷移。
/// - 有參數的用函式；純文字用 const。
/// - 之後要支援第二語言：把常數改成依 `Localizations.localeOf(context)`
///   選表，或遷移到 flutter gen-l10n（ARB）——集中後遷移成本最低。
class S {
  S._();

  // ---- 共用動作 ----
  static const ok = '確定';
  static const cancel = '取消';
  static const save = '儲存';
  static const delete = '刪除';
  static const remove = '移除';
  static const retry = '重試';
  static const close = '關閉';
  static const settings = '設定';

  // ---- 書架 ----
  static const shelfTitle = '書架';
  static String shelfCount(int shown, int total) =>
      shown == total ? '書架（$total）' : '書架（$shown / $total）';
  static const sortBy = '排序';
  static const sortRecent = '最近閱讀';
  static const sortAdded = '加入時間';
  static const sortTitle = '書名';
  static const sortUpdated = '更新時間';

  static const filterFolder = '書單';
  static const filterTag = '標籤';
  static const filterUncategorized = '未分類';
  static const filterNoMatch = '這個篩選沒有符合的書';
  static const filterClear = '清除篩選';

  static const shelfEmpty = '書架還是空的';
  static const shelfEmptyHint = '到「探索」搜尋小說，或直接貼上小說網址';

  static String cardReading(int chapter, int total) =>
      '讀到第 $chapter 章 / 共 $total 章';
  static String cardTotal(int total) => '共 $total 章';
  static const unknownAuthor = '未知作者';

  static const bookDetail = '書籍詳情';
  static const bookMeta = '書單／標籤';
  static const removeFromShelf = '從書架移除';

  // ---- 封面 ----
  static const coverChange = '更換封面';
  static const coverAutoSearch = '自動搜尋封面';
  static const coverAutoSearchHint = '用書名到各書源找，點選喜歡的圖即可套用';
  static const coverSearching = '正在搜尋封面…';
  static const coverNoResult = '找不到符合的封面，可改貼圖片網址或從相簿選擇';
  static const coverPasteUrl = '貼上圖片網址';
  static const coverPickLocal = '從相簿選擇';
  static const coverDelete = '刪除封面';
  static const coverApplied = '已更新封面';
  static const coverDeleted = '已刪除封面';
  static const coverNeedShelf = '加入書架後才能更換封面';
  static const coverNone = '目前沒有封面';
  static const coverAutoFill = '自動生成封面';
  static const coverAutoFillHint = '沒有封面時，用書名和作者本地畫一張（不連網）';
  static const coverInvalidUrl = '請輸入 http 或 https 開頭的圖片網址';
  static const coverBadImage = '這個網址抓不到圖片（可能不是圖片或需要登入）';
  static const coverImageTooBig = '圖片太大（上限 5 MB）';
  static const coverNotImage = '這不是圖片檔';

  // 書單／標籤編輯
  static const metaFolderLabel = '書單（資料夾），留空 = 未分類';
  static const metaTagsLabel = '標籤（用 、 或 , 分隔，可多個）';

  // ---- 下載 ----
  static const downloadsEmpty = '沒有下載任務';
  static const downloadsEmptyHint = '在書籍詳情頁點「批次下載」即可離線閱讀';
  static String downloadBookLabel(int bookId) => '書籍 #$bookId';
  static const pause = '暫停';
  static const resume = '繼續';
  static const retryDownload = '重試';
  static const reverifyCf = '重新驗證';
  static const clearRecord = '清除紀錄';
  static const cfBlockedHint = '這個書源需要 Cloudflare 驗證，驗證後可繼續下載';
  static const pausedTag = '（已暫停）';
  static String failedTag(int n) => '，失敗 $n';

  // ---- 重新綁定書源（B5）----
  static const relinkTitle = '重新綁定書源';
  static const relinkButton = '重新綁定到其他書源';
  static const sourceMissingTitle = '書源已失效，無法檢查更新或下載新章';
  static const sourceMissingHint =
      '已下載的章節仍可閱讀。要繼續追更新的話，可以重新綁定到其他書源。';
  static String relinkedTo(String name) => '已重新綁定到「$name」，重新載入目錄中…';
  static String unsupportedUrl(List<String> hosts) => hosts.isEmpty
      ? '無法辨識這個網址'
      : '無法辨識這個網址。目前支援：${hosts.join('、')}';

  // ---- Wi-Fi ----
  static const wifiOnlyTitle = '僅 Wi-Fi 下載';
  static const wifiOnlySubtitle = '使用行動數據時暫停批次下載，避免吃流量';
  static const wifiPaused =
      '已暫停：目前使用行動數據（已開啟「僅 Wi-Fi 下載」）';

  // ---- 同步（F7）----
  static const mergeNotesTitle = '這次同步做了什麼：';
}
