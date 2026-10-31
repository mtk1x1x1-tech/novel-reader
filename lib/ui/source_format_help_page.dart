import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 複製給 AI 用的完整內容（說明 + 範例 + 讓使用者填網站的欄位）
String get kSourceFormatFull => '$kSourceFormatSpec\n'
    '$kSourceFormatExample\n\n'
    '=== 我的網站 ===\n'
    '（在這裡貼上你要加入的小說網站網址，或貼一本書的網址／目錄頁網址）\n';

/// 書源設定檔「格式說明」：可整份複製給其他 AI，請它針對指定網站產生設定檔。
///
/// 這是一個獨立頁面：複製完直接返回，不會影響其他功能。
class SourceFormatHelpPage extends StatelessWidget {
  const SourceFormatHelpPage({super.key});

  void _copy(BuildContext context, String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已複製$label，貼給 AI 即可')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('書源格式說明')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text(
            '把下面「完整說明」複製給任何 AI（ChatGPT／Claude／Gemini…），'
            '並在最後補上你想加入的小說網站網址，AI 就會產生一份設定檔；'
            '回到「書源設定檔」頁貼上即可匯入（App 會先實測 3 章內文）。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: () => _copy(context, kSourceFormatFull, '完整說明（含範例）'),
            icon: const Icon(Icons.copy_all, size: 18),
            label: const Text('複製完整說明（給 AI）'),
          ),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            onPressed: () => _copy(context, kSourceFormatExample, '範例 JSON'),
            icon: const Icon(Icons.data_object, size: 18),
            label: const Text('只複製範例 JSON'),
          ),
          const Divider(height: 28),
          Text('完整說明內容', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const SelectableText(
              kSourceFormatSpec,
              style: TextStyle(fontSize: 12, height: 1.45),
            ),
          ),
          const SizedBox(height: 12),
          Text('範例 JSON（69書吧）', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const SelectableText(
              kSourceFormatExample,
              style: TextStyle(fontSize: 11, fontFamily: 'monospace'),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// 範例 JSON（= 內建「69書吧」的等價定義）
const String kSourceFormatExample = r'''{
  "format": "novel-source/1",
  "sources": [
    {
      "id": "shuba_sample",
      "name": "69書吧（範例）",
      "hosts": ["69shuba.com"],
      "extraHosts": ["cdn.cdnshu.com"],
      "bookUrlPattern": "^/book/(\\d+)\\.htm$",
      "chapterUrlPattern": "^/txt/\\d+/(\\d+)$",
      "bookUrlTemplate": "https://www.69shuba.com/book/{key}.htm",
      "tocUrlTemplate": "https://www.69shuba.com/book/{key}/",
      "chapterUrlTemplate": "https://www.69shuba.com/txt/{key}/{chapter}",
      "chapterListSelector": "#catalog ul a",
      "contentSelector": "div.txtnav",
      "stripSelectors": ["h1", ".txtinfo", "#txtright", ".contentadv",
                         ".bottom-ad", "script", "style"],
      "titleSelector": "meta[property=\"og:novel:book_name\"]@content",
      "authorSelector": "meta[property=\"og:novel:author\"]@content",
      "introSelector": "meta[property=\"og:description\"]@content",
      "coverSelector": "meta[property=\"og:image\"]@content",
      "search": {
        "method": "post",
        "url": "https://www.69shuba.com/modules/article/search.php",
        "params": { "searchkey": "{keyword}", "searchtype": "articlename" },
        "resultLinkPattern": "/book/(\\d+)\\.htm"
      },
      "boards": [
        { "name": "點擊榜", "url": "https://www.69shuba.com/novels/hot",
          "itemSelector": "#article_list_content li", "linkSelector": "h3 a" },
        { "name": "完本小說", "url": "https://www.69shuba.com/novels/full",
          "itemSelector": "#article_list_content li", "linkSelector": "h3 a" }
      ],
      "sampleBookUrl": "https://www.69shuba.com/book/90175.htm",
      "notes": "可作為撰寫其他網站書源的範本"
    }
  ]
}''';

/// 給 AI 的完整說明（可直接整份複製）
const String kSourceFormatSpec = r'''你是「小說閱讀器書源設定檔」產生器。
請針對我指定的網站，產生一份 novel-source/1 格式的 JSON 設定檔。
【只輸出 JSON，不要輸出任何其他文字或說明。】
最後我會補上網站網址，請先自己上網（用瀏覽器）確認頁面結構再產生。

■ 這份設定檔要做什麼
一個手機 App（Flutter）會載入這份 JSON，用來抓取該網站的書籍資訊、章節目錄與內文。
App 的抓取方式：用內建瀏覽器（WebView）載入頁面後，取得「執行 JavaScript 之後的 DOM」。
因此請以瀏覽器實際渲染後的 HTML 為準；頁面若需要 JS 才長出內容也沒問題。
（App 也內建 Cloudflare 驗證流程與 Big5/GBK 解碼，這兩件事不需要你處理。）

■ 輸出格式（欄位名稱必須完全一致）
{
  "format": "novel-source/1",
  "sources": [ { 單一書源物件 } ]
}

■ 必填欄位
- id                   書源識別碼：^[A-Za-z0-9][A-Za-z0-9_-]*$（英文數字、-、_）
- name                 顯示名稱（例如 "某某小說網"）
- hosts                允許的網域陣列（小寫、不含 www.），例如 ["example.com"]
                       若有 m.example.com 之類的子網域，只寫主網域即可
- chapterListSelector  目錄頁中「章節連結」的 CSS 選擇器
                       （可以指向容器，例如 "#catalog ul a" 或 "ul.chapter li a"）
- contentSelector      章節頁中「內文」所在的最內層容器選擇器

■ 選填欄位（強烈建議填寫，否則某些書會抓不到）
- extraHosts           章節或封面在別的網域時，把那些網域列進來
- bookUrlPattern       從「網址路徑」取出書 key 的 regex，需含一個 capture group
                       例如 "^/book/(\\d+)\\.htm$"
- chapterUrlPattern    章節網址的 regex，需含一個 capture group（章節 id）
- bookUrlTemplate      書本網址樣板（用 {key}）
                       例如 "https://www.example.com/book/{key}.htm"
- tocUrlTemplate       目錄網址樣板（用 {key}）；目錄不在書本頁時必填
                       例如 "https://www.example.com/book/{key}/"
- chapterUrlTemplate   章節網址樣板（用 {key} 與 {chapter}）
- stripSelectors       內文容器內要「刪掉」的選擇器陣列
                       （標題、日期作者、廣告、script、style…）
- nextPageSelector     目錄「下一頁」連結的選擇器（目錄分頁時才需要）
- titleSelector        書名選擇器
- authorSelector       作者選擇器
- introSelector        簡介選擇器
- coverSelector        封面圖片選擇器
  ※ 上述四個若要讀「屬性」而不是文字，寫成 選擇器@屬性，
    例如 meta[property="og:novel:author"]@content
- search               站內搜尋設定：
    { "method": "get" 或 "post",
      "url": "https://.../search.php",
      "params": { "searchkey": "{keyword}" },
      "resultLinkPattern": "/book/(\\d+)\\.htm" }
    GET 會把 params 併入查詢字串；POST 會送出表單
- boards               榜單陣列：
    [ { "name": "點擊榜", "url": "https://.../novels/hot",
        "itemSelector": "#list li", "linkSelector": "h3 a" } ]
- sampleBookUrl        一本真實書的網址（App 會用它實測 3 章內文，務必填寫）
- notes                備註（可寫你觀察到的注意事項）

■ 產生步驟
1. 打開我給的網站，找出「書本頁」「目錄頁」「章節頁」的網址樣式。
2. 在目錄頁找出包含所有章節連結的最內層容器 → chapterListSelector。
3. 打開任一章節頁，找出內文所在的最內層容器 → contentSelector；
   再列出容器內需要剔除的標題／資訊／廣告區塊 → stripSelectors。
4. 找書名／作者／簡介／封面（優先使用 og:novel:* 或 meta 標籤）。
5. 找站內搜尋的網址與參數、以及榜單網址。
6. 挑一本真實的書當 sampleBookUrl。
7. 只輸出 JSON。

■ 檢查清單（輸出前請自行確認）
- JSON 合法、欄位名稱與上面完全一致、沒有多餘文字。
- hosts 涵蓋實際網域；章節連結與內文都在允許的網域內。
- 選擇器不要使用會隨機變動的 class 名稱。
- chapterListSelector 指向的容器內應該有「一整串」章節 <a>。
- contentSelector 應該只包含內文，不含選單、麵包屑、字體工具列。
- sampleBookUrl 是可公開瀏覽的書籍頁。

=== 範例（69書吧，可直接照這個結構改）===
''';
