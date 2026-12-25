// SPDX-License-Identifier: MIT
package com.rungic.helper

import android.app.Activity
import android.app.ActivityManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log

/**
 * What keeps the 网关连接 up while the helper is not on screen, beyond GatewayService itself (Rungic
 * Link's BackgroundCare): Android's battery optimisation, which cuts the network in Doze
 * (https://developer.android.com/training/monitoring-device-state/doze-standby); a background
 * restriction, under which Android takes the foreground services out of the foreground as the app
 * leaves the screen (https://developer.android.com/topic/performance/background-optimization#bg-restrict);
 * and some makers' own autostart switch ([Autostart]). Only reports and opens the system's own pages.
 */
object BackgroundCare {
    fun toMap(context: Context): Map<String, Any?> = mapOf(
        "batteryExempt" to context.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(context.packageName),
        "restricted" to context.getSystemService(ActivityManager::class.java).isBackgroundRestricted,
        "autostart" to Autostart.pointer(Build.MANUFACTURER, Build.BRAND),
    )

    /**
     * The system's dialog. Rungic Link opens the list instead, as Google Play asks of an app with
     * pushes; the helper has none and is not on Google Play. The list is for a Settings app without the dialog.
     */
    fun requestExemption(activity: Activity) {
        try {
            activity.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.fromParts("package", activity.packageName, null)))
        } catch (e: ActivityNotFoundException) {
            Log.w("RungicHelper", "no battery-optimisation dialog, opening the list", e)
            activity.startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }
}

/**
 * Where a maker keeps its own switch for background start and keep-alive, in plain words, for the
 * person to switch on by hand; null for makers not known to need it. Rungic Link's Autostart
 * (app/android/…/Pure.kt) with the helper's name: change both.
 */
object Autostart {
    fun pointer(manufacturer: String, brand: String): String? {
        val maker = "$manufacturer $brand".lowercase()
        fun any(vararg names: String) = names.any { it in maker }
        return when {
            any("oppo", "oneplus", "realme") ->
                "ColorOS 还要在应用信息里打开“耗电管理”（有的版本叫“电池”），允许“自动启动”和“后台运行”；有“关联启动”也一并允许。"
            any("xiaomi", "redmi", "poco") ->
                "MIUI / HyperOS 还要在应用信息里打开“自启动”，并把“省电策略”设为“无限制”。"
            any("huawei", "honor") ->
                "EMUI / 鸿蒙 / MagicOS 还要在应用信息里打开“耗电详情”下的“启动管理”（或在“应用启动管理”里找到 Rungic 助手），关掉“自动管理”，允许“自启动”“关联启动”和“后台活动”。"
            else -> null
        }
    }
}
