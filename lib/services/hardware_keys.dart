import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// 硬體翻頁鍵（Android 音量鍵／藍牙翻頁器／耳機媒體鍵）。
///
/// 由 MainActivity 攔截按鍵後透過 MethodChannel 送「prev／next」過來。
/// 只有在閱讀器內、且設定開啟時才啟用攔截；其餘時候音量鍵照常調整音量。
class HardwareKeys {
  HardwareKeys._();

  static const MethodChannel _ch = MethodChannel('novel_reader/keys');
  static bool _hooked = false;
  static void Function(int dir)? _onPage;

  /// dir：-1 = 上一頁、+1 = 下一頁
  static void setHandler(void Function(int dir)? handler) {
    _onPage = handler;
  }

  /// 啟用／停用原生攔截（Android 音量鍵／iOS 藍牙媒體鍵；其他平台不做事）
  static Future<void> setEnabled(bool enabled) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (enabled) _ensureHooked();
    try {
      await _ch.invokeMethod('setEnabled', enabled);
    } catch (_) {
      // 舊版原生端沒有這個 channel 時忽略（翻頁鍵功能不影響閱讀）
    }
  }

  static void _ensureHooked() {
    if (_hooked) return;
    _hooked = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'key') {
        _onPage?.call(call.arguments == 'prev' ? -1 : 1);
      }
      return null;
    });
  }
}
