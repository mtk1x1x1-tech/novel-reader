import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 背景續播用：Android 在螢幕關閉時保留 CPU（PARTIAL_WAKE_LOCK），
/// iOS 靠 AVAudioSession 的 playback 類別＋ Info.plist 的 UIBackgroundModes audio。
/// 其他平台／桌面為 no-op。
class TtsKeepalive {
  static const MethodChannel _ch = MethodChannel('novel_reader/keepalive');
  static bool _held = false;

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> acquire() async {
    if (!_android || _held) return;
    try {
      await _ch.invokeMethod('acquire');
      _held = true;
    } catch (_) {}
  }

  static Future<void> release() async {
    if (!_android || !_held) return;
    try {
      await _ch.invokeMethod('release');
    } catch (_) {}
    _held = false;
  }
}
