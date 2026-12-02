package com.ultratrial.aowu

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                val title = call.argument<String>("title") ?: "AOWU"
                val text = call.argument<String>("text") ?: ""
                when (call.method) {
                    "start" -> {
                        requestNotificationPermissionIfNeeded()
                        OutputForegroundService.start(this, title, text)
                        result.success(true)
                    }
                    "update" -> {
                        OutputForegroundService.update(this, title, text)
                        result.success(true)
                    }
                    "stop" -> {
                        OutputForegroundService.stop(this)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Android 13+ 的通知是运行时权限。
     *
     * 拒绝的后果只有「看不到通知」，前台服务与 BLE 输出照常运行 ——
     * 所以这里**不等待**授权结果，也不把它当成启动服务的前置条件。
     */
    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (!granted) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
        }
    }

    companion object {
        private const val CHANNEL = "aowu/output_notification"
        private const val REQUEST_NOTIFICATIONS = 1001
    }
}
