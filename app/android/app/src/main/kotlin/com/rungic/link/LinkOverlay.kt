// SPDX-License-Identifier: MIT
package com.rungic.link

import android.Manifest
import android.app.AppOpsManager
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.display.DisplayManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.accessibility.AccessibilityManager
import com.rungic.link.OverlayPlan.CallView
import com.rungic.link.OverlayPlan.TextView
import io.flutter.embedding.engine.FlutterEngineGroup

/**
 * New texts and calls over whatever app is in use (docs/123 “Android：悬浮窗”), only while the
 * person has granted 显示在其他应用上层 (SYSTEM_ALERT_WINDOW) and switched it on in 设置 › 后台运行;
 * Link never asks for it by itself, and without it everything stays with the notifications.
 * [OverlayPlan] decides what is shown; this feeds it (texts and calls from the live link and from
 * pushes alike, whether Link or the lock screen is on screen, time) and carries its view out with
 * two [OverlayWindow]s. A press does what the notification's own button does.
 *
 * Main thread only.
 */
class LinkOverlay(private val app: LinkApplication, engines: FlutterEngineGroup) {
    private val plan = OverlayPlan()
    private val main = Handler(Looper.getMainLooper())
    private val prefs = app.getSharedPreferences("link-overlay", Context.MODE_PRIVATE)
    private val calls = OverlayWindow(app, engines, "call", ::press, ::hold)
    private val texts = OverlayWindow(app, engines, "texts", ::press, ::hold).also { it.avoid = calls }
    private val tick = Runnable { step { } }

    init { calls.moved = texts::relayout }

    private val granted: Boolean get() = Settings.canDrawOverlays(app)

    /** Switched on in 设置. Off until the person asks for it there, even where the permission came with the install. */
    private var on: Boolean
        get() = prefs.getBoolean(KEY_ON, false)
        set(value) { prefs.edit().putBoolean(KEY_ON, value).apply() }

    /** For 设置 › 后台运行 (`backgroundInfo`). */
    fun info(): Map<String, Any> = mapOf("granted" to granted, "on" to on)

    fun switch(value: Boolean) = step { on = value; plan.allowed = value && granted }

    /** The system's page for the permission; asking for it switches the window on. */
    fun ask(): Boolean {
        on = true
        return app.background.open(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.fromParts("package", app.packageName, null)))
    }

    // ---- What happens ----

    /** A text came (the notification [id]). True when the window shows it, so the notification does not pop up too. */
    fun text(id: String, from: String, body: String, info: Map<String, String>, at: Long): Boolean =
        step { plan.text(OverlayPlan.Text(id, from, body, info["address"], info["phone"], at), now()) } && texts.isOpen

    /** A call rings (the notification [id]). True when the window shows it. */
    fun ring(id: String, callId: String, name: String, phone: String?): Boolean =
        step { plan.ring(OverlayPlan.Ring(id, callId, name, phone)) } && calls.isOpen

    /** The notification [id] was withdrawn. */
    fun gone(id: String) = step { plan.gone(id, now()) }

    /** LinkService's call in progress. */
    fun going(call: LinkService.OngoingCall?) = step { plan.going(call?.callId, call?.name.orEmpty()) }

    fun listed(calls: List<CallPlan.Call>) = step { plan.listed(calls) }

    fun phones(phones: List<OverlayPlan.Phone>) = step { plan.phones(phones) }

    /** The conversation is open in Link, or was answered on its notification. */
    fun opened(phone: String?, address: String) = step { plan.opened(phone, address) }

    /** The first phone was paired or the last one removed (LinkService.kept): without one there is no window. */
    fun pairedChanged() = step { }

    fun linkOnScreen(shown: Boolean) = step { plan.linkOnScreen = shown }

    // ---- Carrying it out ----

    private fun now() = SystemClock.elapsedRealtime()

    private fun <T> step(change: () -> T): T {
        plan.allowed = on && granted
        plan.paired = LinkService.kept(app)
        plan.inUse = power.isInteractive && !keyguard.isKeyguardLocked
        plan.restMs = accessibility.getRecommendedTimeoutMillis(OverlayPlan.REST_MS.toInt(),
            AccessibilityManager.FLAG_CONTENT_TEXT or AccessibilityManager.FLAG_CONTENT_CONTROLS).toLong()
        val result = change()
        render()
        return result
    }

    private fun render() {
        val view = plan.view(now())
        when (val call = view.call) {
            null -> calls.hide()
            is CallView.Ringing -> calls.show(mapOf("kind" to "ringing", "id" to call.ring.id, "name" to call.ring.name) + mark(call.phone),
                                              OverlayWindow.At.TOP)
            is CallView.Going -> calls.show(mapOf("kind" to "call", "id" to call.callId, "name" to call.name, "state" to call.state,
                                                  "since" to call.since), OverlayWindow.At.EDGE)
        }
        when (val text = view.text) {
            null -> texts.hide()
            is TextView.Card -> texts.show(mapOf("kind" to "text", "id" to text.top.id, "from" to text.top.from, "body" to text.top.body,
                                                 "at" to text.top.at, "more" to text.more) + mark(text.phone), OverlayWindow.At.TOP)
            is TextView.Pill -> texts.show(mapOf("kind" to "pill", "count" to text.count), OverlayWindow.At.EDGE)
        }
        main.removeCallbacks(tick)
        plan.nextChange(now())?.let { main.postDelayed(tick, (it - now()).coerceAtLeast(0)) }
        watch(plan.busy)
    }

    /**
     * A window came into sight. It only shows; what keeps the link is LinkService, which must run
     * for as long. Usually it does; where its start was refused from the background, the window
     * itself allows it now (SYSTEM_ALERT_WINDOW, on Android 15+ with an overlay visible:
     * https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start).
     */
    private fun hold() {
        if (plan.wantsService(LinkService.isRunning, now())) LinkService.start(app, "window")
    }

    private fun mark(phone: OverlayPlan.Phone?): Map<String, Any?> = mapOf("phone" to phone?.name, "color" to phone?.color)

    /** What the person pressed in a window. */
    private fun press(what: String, id: String?) {
        when (what) {
            "open" -> plan.text(id.orEmpty())?.let { text ->
                app.notifications.cancel(text.id)          // as a tap on the notification; the card goes with it
                app.startActivity(app.notifications.openIntent(text.id, "sms", LinkNotifications.OPEN, listOfNotNull(
                    text.address?.let { "address" to it }, text.phone?.let { "phone" to it }).toMap()))
            }
            "close" -> step { plan.close(id.orEmpty(), now()) }
            "closeAll" -> step { plan.closeAll() }
            "expand" -> step { plan.expand(now()) }
            "answer" -> ringing(id)?.let { ring ->
                val info = mapOf("call" to ring.callId)
                if (app.permissions.granted(Manifest.permission.RECORD_AUDIO)) {
                    // Answered where the person is; the call in progress takes the card's place.
                    app.telecom.pressAnswer(ring.callId) { app.native.notificationAction(ring.id, LinkNotifications.ANSWER, null, info) }
                } else {
                    // Android asks for the microphone only over Link itself.
                    app.startActivity(app.notifications.openIntent(ring.id, "call", LinkNotifications.ANSWER, info))
                }
            }
            "refuse" -> ringing(id)?.let { app.hangUp(it.id, mapOf("call" to it.callId)) }
            "hangUp" -> LinkService.ongoing?.let { app.hangUp(it.notificationId, mapOf("call" to it.callId)) }
            "openCall" -> LinkService.ongoing?.let {
                app.startActivity(app.notifications.openIntent(it.notificationId, "ongoing", LinkNotifications.OPEN_CALL, mapOf("call" to it.callId)))
            }
            else -> Log.w(TAG, "an unknown press: $what")
        }
    }

    private fun ringing(id: String?): OverlayPlan.Ring? = (plan.view(now()).call as? CallView.Ringing)?.ring?.takeIf { it.id == id }

    // ---- The lock screen, the display and the permission, watched only while something waits ----

    private val power = app.getSystemService(PowerManager::class.java)
    private val keyguard = app.getSystemService(KeyguardManager::class.java)
    private val accessibility = app.getSystemService(AccessibilityManager::class.java)
    private val displays = app.getSystemService(DisplayManager::class.java)
    private val appOps = app.getSystemService(AppOpsManager::class.java)
    private var watching = false

    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = step { }
    }
    private val turned = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(id: Int) {}
        override fun onDisplayRemoved(id: Int) {}
        override fun onDisplayChanged(id: Int) {
            calls.relayout()
            texts.relayout()
        }
    }
    private val permission = AppOpsManager.OnOpChangedListener { _, _ -> main.post { step { } } }

    private fun watch(wanted: Boolean) {
        if (watching == wanted) return
        watching = wanted
        if (wanted) {
            app.registerReceiver(screen, IntentFilter(Intent.ACTION_USER_PRESENT).apply {
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_SCREEN_OFF)
            })
            displays.registerDisplayListener(turned, main)
            appOps.startWatchingMode(AppOpsManager.OPSTR_SYSTEM_ALERT_WINDOW, app.packageName, permission)
        } else {
            app.unregisterReceiver(screen)
            displays.unregisterDisplayListener(turned)
            appOps.stopWatchingMode(permission)
        }
    }

    private companion object {
        const val TAG = "rl-overlay"
        const val KEY_ON = "on"
    }
}
