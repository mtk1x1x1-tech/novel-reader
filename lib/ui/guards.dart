import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/cf_solver.dart';
import '../services/http_service.dart';

/// 包裝網路請求：遇到 Cloudflare 驗證時自動開驗證頁，通過後重試（最多 3 次）
Future<T> guarded<T>(BuildContext context, Future<T> Function() action) async {
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      return await action();
    } on CfChallengeException catch (e) {
      if (attempt == 2 || !context.mounted) rethrow;
      final http = Provider.of<HttpService>(context, listen: false);
      final ok = await CfSolver.solve(context, http, url: e.url);
      if (!ok) rethrow;
    }
  }
  throw StateError('unreachable');
}

/// 簡易錯誤轉換：把例外變成可顯示的訊息
String errMsg(Object e) {
  if (e is CfChallengeException) {
    return '需要 Cloudflare 驗證：請在驗證頁面完成「確認您是真人」，'
        '通過後會自動返回並繼續。';
  }
  if (e is FetchException) return e.message;
  return '發生錯誤：$e';
}
