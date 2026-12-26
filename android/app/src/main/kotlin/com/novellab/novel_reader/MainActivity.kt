package com.novellab.novel_reader

import android.content.Context
import android.os.PowerManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var wakeLock: PowerManager.WakeLock? = null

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
    }

    override fun onDestroy() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
