import Flutter
import MediaPlayer
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // 藍牙／耳機媒體鍵（next/previous）：經 novel_reader/keys 送 prev/next 給 Flutter
    // （iOS 音量鍵無法可靠攔截；setEnabled 關閉時不送）
    let channel = FlutterMethodChannel(name: "novel_reader/keys", engineBridge: engineBridge)
    var enabled = false
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "setEnabled":
        enabled = call.arguments as? Bool ?? false
        result.send(nil)
      default:
        result.send(nil)
      }
    }
    let remote = MPRemoteCommandCenter.shared()
    remote.addHandler(for: .nextTrack) { _ in
      if enabled { channel.invokeMethod("key", withArgument: "next", on: nil) }
      return nil
    }
    remote.addHandler(for: .previousTrack) { _ in
      if enabled { channel.invokeMethod("key", withArgument: "prev", on: nil) }
      return nil
    }
  }
}
