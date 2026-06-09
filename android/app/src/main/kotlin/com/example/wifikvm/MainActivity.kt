package com.example.wifikvm

import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.text.TextUtils
import android.util.DisplayMetrics
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "wifikvm/accessibility",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceInfo" -> result.success(getDeviceInfo())
                "getScreenMetrics" -> result.success(getScreenMetrics())
                "isAccessibilityEnabled" -> result.success(isAccessibilityEnabled())
                "openAccessibilitySettings" -> {
                    openAccessibilitySettings()
                    result.success(true)
                }
                "goHome" -> result.success(goHome())
                "showCursor" -> result.success(accessibilityService()?.showCursor() == true)
                "hideCursor" -> result.success(accessibilityService()?.hideCursor() == true)
                "moveCursor" -> result.success(
                    accessibilityService()?.moveCursor(
                        call.doubleArg("x"),
                        call.doubleArg("y"),
                    ) == true,
                )
                "tap" -> result.success(
                    accessibilityService()?.tap(
                        call.doubleArg("x"),
                        call.doubleArg("y"),
                    ) == true,
                )
                "doubleTap" -> result.success(
                    accessibilityService()?.doubleTap(
                        call.doubleArg("x"),
                        call.doubleArg("y"),
                    ) == true,
                )
                "longPress" -> result.success(
                    accessibilityService()?.longPress(
                        call.doubleArg("x"),
                        call.doubleArg("y"),
                        call.intArg("durationMs", 650),
                    ) == true,
                )
                "drag" -> result.success(
                    accessibilityService()?.drag(
                        call.pointListArg("points"),
                        call.intArg("durationMs", 320),
                        call.intArg("holdMs", 60),
                    ) == true,
                )
                "scroll" -> result.success(
                    accessibilityService()?.scroll(
                        call.doubleArg("x"),
                        call.doubleArg("y"),
                        call.doubleArg("delta"),
                    ) == true,
                )
                "inputText" -> result.success(
                    accessibilityService()?.inputText(
                        call.argument<String>("value").orEmpty(),
                    ) == true,
                )
                "performKey" -> result.success(
                    accessibilityService()?.performKey(
                        call.argument<String>("value").orEmpty(),
                    ) == true,
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun accessibilityService(): WifiKvmAccessibilityService? {
        return WifiKvmAccessibilityService.instance
    }

    private fun getDeviceInfo(): Map<String, String> {
        val manufacturer = Build.MANUFACTURER.replaceFirstChar {
            if (it.isLowerCase()) it.titlecase() else it.toString()
        }
        val model = Build.MODEL.orEmpty()
        val androidId = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.ANDROID_ID,
        ).orEmpty()

        return mapOf(
            "deviceId" to (androidId.ifBlank { model.ifBlank { "android-device" } }),
            "deviceName" to "$manufacturer $model".trim().ifBlank { "Android device" },
        )
    }

    private fun getScreenMetrics(): Map<String, Double> {
        val density = resources.displayMetrics.density.toDouble()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = windowManager.maximumWindowMetrics.bounds
            return mapOf(
                "width" to bounds.width().toDouble(),
                "height" to bounds.height().toDouble(),
                "pixelRatio" to density,
            )
        }

        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        windowManager.defaultDisplay.getRealMetrics(metrics)
        return mapOf(
            "width" to metrics.widthPixels.toDouble(),
            "height" to metrics.heightPixels.toDouble(),
            "pixelRatio" to density,
        )
    }

    private fun isAccessibilityEnabled(): Boolean {
        if (WifiKvmAccessibilityService.instance != null) {
            return true
        }

        val expected = ComponentName(
            packageName,
            WifiKvmAccessibilityService::class.java.name,
        )
        val enabledServices = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
        ) ?: return false
        val splitter = TextUtils.SimpleStringSplitter(':')
        splitter.setString(enabledServices)

        while (splitter.hasNext()) {
            val component = ComponentName.unflattenFromString(splitter.next())
            if (
                component?.packageName == expected.packageName &&
                component.className == expected.className
            ) {
                return true
            }
        }

        return false
    }

    private fun openAccessibilitySettings() {
        val component = ComponentName(this, WifiKvmAccessibilityService::class.java)
        val detailsIntent = Intent("android.settings.ACCESSIBILITY_DETAILS_SETTINGS").apply {
            putExtra(
                "android.provider.extra.ACCESSIBILITY_COMPONENT_NAME",
                component.flattenToString(),
            )
        }

        runCatching {
            startActivity(detailsIntent)
        }.recoverCatching {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }
    }

    private fun goHome(): Boolean {
        if (accessibilityService()?.goHome() == true) {
            return true
        }

        val intent = Intent(Intent.ACTION_MAIN).apply {
            addCategory(Intent.CATEGORY_HOME)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK
        }
        return runCatching {
            startActivity(intent)
            true
        }.getOrDefault(false)
    }

    private fun MethodCall.doubleArg(name: String, fallback: Double = 0.0): Double {
        return when (val value = argument<Any>(name)) {
            is Double -> value
            is Float -> value.toDouble()
            is Int -> value.toDouble()
            is Long -> value.toDouble()
            is String -> value.toDoubleOrNull() ?: fallback
            else -> fallback
        }
    }

    private fun MethodCall.intArg(name: String, fallback: Int = 0): Int {
        return when (val value = argument<Any>(name)) {
            is Int -> value
            is Long -> value.toInt()
            is Double -> value.toInt()
            is String -> value.toIntOrNull() ?: fallback
            else -> fallback
        }
    }

    private fun MethodCall.pointListArg(name: String): List<Pair<Double, Double>> {
        val raw = argument<Any>(name) ?: return emptyList()
        if (raw !is List<*>) {
            return emptyList()
        }

        return raw.mapNotNull { item ->
            when (item) {
                is Map<*, *> -> {
                    val x = item["x"].asDoubleOrNull()
                    val y = item["y"].asDoubleOrNull()
                    if (x != null && y != null) Pair(x, y) else null
                }
                is List<*> -> {
                    val x = item.getOrNull(0).asDoubleOrNull()
                    val y = item.getOrNull(1).asDoubleOrNull()
                    if (x != null && y != null) Pair(x, y) else null
                }
                else -> null
            }
        }
    }

    private fun Any?.asDoubleOrNull(): Double? {
        return when (this) {
            is Double -> this
            is Float -> toDouble()
            is Int -> toDouble()
            is Long -> toDouble()
            is String -> toDoubleOrNull()
            else -> null
        }
    }
}
