package com.novellab.novel_reader

import android.content.Context
import android.os.PowerManager
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var keysEnabled = false
    private var keysChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // TTS 背景續播：螢幕關閉時保留 CPU（PARTIAL_WAKE_LOCK）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novel_reader/keepalive")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquire" -> {
                        try {
                            if (wakeLock == null) {
                                val pm = applicationContext
                                    .getSystemService(Context.POWER_SERVICE) as PowerManager
                                wakeLock = pm.newWakeLock(
                                    PowerManager.PARTIAL_WAKE_LOCK,
                                    "novel_reader:tts"
                                )
                                wakeLock?.setReferenceCounted(false)
                            }
                            if (wakeLock?.isHeld != true) {
                                // 上限 6 小時，避免異常情況長時間持有
                                wakeLock?.acquire(6 * 60 * 60 * 1000L)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "release" -> {
                        try {
                            if (wakeLock?.isHeld == true) wakeLock?.release()
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // 音量鍵／藍牙翻頁器翻頁：閱讀器開啟此功能時才攔截
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "novel_reader/keys")
        keysChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "setEnabled" -> {
                    keysEnabled = call.arguments as? Boolean ?: false
                    result.success(keysEnabled)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (keysEnabled) {
            val dir = when (event.keyCode) {
                KeyEvent.KEYCODE_VOLUME_UP,
                KeyEvent.KEYCODE_MEDIA_PREVIOUS,
                KeyEvent.KEYCODE_PAGE_UP -> "prev"
                KeyEvent.KEYCODE_VOLUME_DOWN,
                KeyEvent.KEYCODE_MEDIA_NEXT,
                KeyEvent.KEYCODE_PAGE_DOWN -> "next"
                else -> null
            }
            if (dir != null) {
                if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                    keysChannel?.invokeMethod("key", dir)
                }
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onDestroy() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
