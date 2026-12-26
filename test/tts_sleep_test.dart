import 'package:flutter_test/flutter_test.dart';
import 'package:novel_reader/services/tts_controller.dart';

void main() {
  test('睡眠計時倒數格式（mm:ss／超過一小時 h:mm:ss）', () {
    expect(TtsController.formatSleepRemaining(const Duration(minutes: 15)), '15:00');
    expect(TtsController.formatSleepRemaining(const Duration(seconds: 59)), '00:59');
    expect(TtsController.formatSleepRemaining(Duration.zero), '00:00');
    expect(TtsController.formatSleepRemaining(const Duration(seconds: -3)), '00:00');
    expect(TtsController.formatSleepRemaining(const Duration(minutes: 61)), '1:01:00');
  });
}
