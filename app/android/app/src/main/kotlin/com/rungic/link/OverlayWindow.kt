// SPDX-License-Identifier: MIT
package com.rungic.link

import android.animation.ValueAnimator
import android.content.Context
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.SystemClock
import android.util.DisplayMetrics
import android.util.Log
import android.view.Display
import android.view.Gravity
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import com.rungic.link.OverlayPlacement.Area
import com.rungic.link.OverlayPlacement.Side
import com.rungic.link.OverlayPlacement.Spot
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.hypot

/**
 * One floating window (TYPE_APPLICATION_OVERLAY) and the Flutter engine that draws it
 * (lib/src/ui/float_window.dart, the entrypoint `overlayMain`): the same design system as Link's
 * pages. The engine is spawned from the app's own (FlutterEngineGroup: one Dart heap, one GPU
 * context, https://docs.flutter.dev/add-to-app/multiple-flutters).
 *
 * The window exists only while something is shown. Its engine starts with the first one and is then
 * kept, paused and holding no content: every engine started and ended leaves about 1 MB of native
 * memory behind that Flutter 3.47.9 never gives back (measured, docs/123), so one per text would grow
 * the process without end.
 *
 * The window is exactly as large as what is drawn (Dart measures it, `size`): touches beside it
 * reach the app below, which a larger, transparent window would stop on Android 12+ ("untrusted
 * touches", https://developer.android.com/about/versions/12/behavior-changes-all#untrusted-touch-events).
 * It takes no focus, so the keyboard of the app below stays. While Dart has not drawn the content
 * at its size yet the window is fully transparent, which lets touches through.
 */
class OverlayWindow(
    private val app: LinkApplication,
    private val engines: FlutterEngineGroup,
    private val name: String,
    private val press: (what: String, id: String?) -> Unit,
    /** Something has come into sight. */
    private val seen: () -> Unit,
) {
    /** Where the window goes: [TOP] a card under the status bar, [EDGE] at a side, draggable. */
    enum class At { TOP, EDGE }

    /** The other window, which an [At.EDGE] one keeps clear of. */
    var avoid: OverlayWindow? = null

    /** The person moved this window. */
    var moved: () -> Unit = {}

    val isOpen: Boolean get() = open != null

    private val display: Display = app.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
    private val density get() = app.resources.displayMetrics.density
    private var open: Open? = null
    private var at = At.TOP
    private var content: Map<String, Any?> = emptyMap()

    /** Where the person last put it (this process). */
    private var side = Side.RIGHT
    private var downDp = DOWN_DP
    private var askedAt = 0L

    /** Kept from the first window on (see above). */
    private var engine: FlutterEngine? = null

    private class Open(val channel: MethodChannel, val manager: WindowManager,
                       val params: WindowManager.LayoutParams, val root: Root, val flutter: FlutterView) {
        var glide: ValueAnimator? = null
        /** Dart has laid the content out at the window's size. */
        var drawn = false
        /** This window's surface has had a frame. */
        var painted = false
        var inSight = false
    }

    /** Shows [content] (`kind` and what that kind says), opening the window when there is none. False when Android refused it. */
    fun show(content: Map<String, Any?>, at: At): Boolean {
        val known = open
        if (known != null && content == this.content) return true
        val fresh = content["kind"] != this.content["kind"]
        this.content = content
        this.at = at
        if (known == null || fresh) askedAt = SystemClock.elapsedRealtime()
        if (known == null) return open()
        if (fresh) {
            // Another shape and place: out of sight until Dart has drawn it.
            known.drawn = false
            known.inSight = false
            known.params.alpha = 0f
            layout(known)
        }
        known.channel.invokeMethod("show", message())
        return true
    }

    fun hide() {
        val shown = open ?: return
        open = null
        content = emptyMap()
        shown.glide?.cancel()
        shown.channel.invokeMethod("show", null)          // it keeps nothing of what it showed
        try { shown.manager.removeViewImmediate(shown.root) } catch (e: IllegalArgumentException) { Log.w(TAG, "$name: already gone: $e") }
        shown.flutter.detachFromFlutterEngine()
        engine?.lifecycleChannel?.appIsPaused()
        Log.i(TAG, "$name: closed")
        moved()
    }

    /** The display turned, or the other window moved. */
    fun relayout() {
        val shown = open ?: return
        val message = message()
        if (message["maxWidth"] != sentWidth) shown.channel.invokeMethod("show", message)
        layout(shown)
    }

    private var sentWidth: Any? = null

    private fun message(): Map<String, Any?> {
        val area = area()
        sentWidth = (area.right - area.left) / density.toDouble()
        return content + mapOf("side" to side.name.lowercase(), "maxWidth" to sentWidth)
    }

    private fun open(): Boolean {
        val context = windowContext()
        val manager = context.getSystemService(WindowManager::class.java)
        val kept = engine
        val engine = kept ?: start().also { engine = it }
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        val flutter = FlutterView(context, FlutterTextureView(context).apply { isOpaque = false })
        // Android greys a focused view while a keyboard is in use; this window never has the focus.
        flutter.defaultFocusHighlightEnabled = false
        val root = Root(context)
        root.addView(flutter, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
        val area = area()
        val params = WindowManager.LayoutParams(
            area.right - area.left, (GUESS_DP * density).toInt(), WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.LEFT
            title = "Rungic Link $name"
            alpha = 0f
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                fitInsetsTypes = 0
                layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            }
        }
        val shown = Open(channel, manager, params, root, flutter)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> result.success(message())
                "size" -> {
                    params.width = call.argument<Int>("width") ?: params.width
                    params.height = call.argument<Int>("height") ?: params.height
                    layout(shown)
                    result.success(null)
                }
                "drawn" -> {
                    if (call.argument<String>("kind") == content["kind"]) {
                        shown.drawn = true
                        reveal(shown)
                    }
                    result.success(null)
                }
                "press" -> {
                    result.success(null)
                    press(call.argument<String>("what").orEmpty(), call.argument<String>("id"))
                }
                else -> result.notImplemented()
            }
        }
        flutter.addOnFirstFrameRenderedListener(object : FlutterUiDisplayListener {
            override fun onFlutterUiDisplayed() {
                shown.painted = true
                reveal(shown)
            }
            override fun onFlutterUiNoLongerDisplayed() {}
        })
        flutter.attachToFlutterEngine(engine)
        engine.lifecycleChannel.appIsResumed()
        if (kept != null) channel.invokeMethod("show", message())          // a new one asks (`ready`)
        place(params)
        try {
            manager.addView(root, params)
        } catch (e: Exception) {
            // BadTokenException: the permission went away meanwhile.
            Log.w(TAG, "$name: Android refused the window: $e")
            flutter.detachFromFlutterEngine()
            engine.lifecycleChannel.appIsPaused()
            content = emptyMap()
            return false
        }
        open = shown
        return true
    }

    /** Its engine, from the app's own: it only draws, without plugins or a link of its own. */
    private fun start(): FlutterEngine = engines.createAndRunEngine(FlutterEngineGroup.Options(app)
        .setDartEntrypoint(DartExecutor.DartEntrypoint(FlutterInjector.instance().flutterLoader().findAppBundlePath(), ENTRYPOINT))
        .setAutomaticallyRegisterPlugins(false))

    /** Dart laid the content out at the window's size and the surface has a frame: into sight, two frames later (the texture reaches the screen after Dart says so). */
    private fun reveal(shown: Open) {
        if (!shown.drawn || !shown.painted || shown.inSight) return
        shown.inSight = true
        shown.root.postOnAnimation { shown.root.postOnAnimation {
            if (open !== shown || !shown.inSight) return@postOnAnimation
            shown.params.alpha = 1f
            layout(shown)
            Log.i(TAG, "$name: ${content["kind"]} shown ${SystemClock.elapsedRealtime() - askedAt} ms after it was asked for, " +
                "${shown.params.width}x${shown.params.height} at ${shown.params.x},${shown.params.y}")
            seen()
        } }
    }

    private fun layout(shown: Open) {
        place(shown.params)
        if (shown.root.isAttachedToWindow) shown.manager.updateViewLayout(shown.root, shown.params)
        moved()
    }

    private fun place(params: WindowManager.LayoutParams) {
        val spot = spot(params.width, params.height)
        params.x = spot.x
        params.y = spot.y
    }

    private fun spot(width: Int, height: Int): Spot {
        val area = area()
        if (at == At.TOP) return OverlayPlacement.top(area, width)
        val spot = OverlayPlacement.edge(area, width, height, side, (downDp * density).toInt())
        val other = avoid?.takeIf { it.at == At.EDGE && it.side == side }?.open?.params ?: return spot
        return OverlayPlacement.clear(area, spot, height, Spot(other.x, other.y), other.height)
    }

    /** What the system's bars and the cut-outs leave free, whether or not the app below hides the bars. */
    private fun area(): Area {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val metrics = windowContext().getSystemService(WindowManager::class.java).maximumWindowMetrics
            val insets = metrics.windowInsets.getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            val b = metrics.bounds
            return Area(b.left + insets.left, b.top + insets.top, b.right - insets.right, b.bottom - insets.bottom)
        }
        val size = DisplayMetrics().also { @Suppress("DEPRECATION") display.getRealMetrics(it) }
        val cutout = display.cutout
        val bar = app.resources.getIdentifier("status_bar_height", "dimen", "android").let { if (it == 0) 0 else app.resources.getDimensionPixelSize(it) }
        return Area(cutout?.safeInsetLeft ?: 0, maxOf(bar, cutout?.safeInsetTop ?: 0),
                    size.widthPixels - (cutout?.safeInsetRight ?: 0), size.heightPixels - (cutout?.safeInsetBottom ?: 0))
    }

    private var context: Context? = null

    /** A context for this window type: its metrics and configuration are the display's now, not an activity's. */
    private fun windowContext(): Context = context ?: app.createDisplayContext(display).let {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) it.createWindowContext(WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null) else it
    }.also { context = it }

    private fun settle(shown: Open) {
        val area = area()
        side = OverlayPlacement.side(area, shown.params.width, shown.params.x)
        downDp = ((shown.params.y - area.top) / density).toInt()
        val from = shown.params.x
        val to = spot(shown.params.width, shown.params.height)
        shown.params.y = to.y
        shown.channel.invokeMethod("show", message())          // the pill is flat at its side
        shown.glide = ValueAnimator.ofInt(from, to.x).setDuration(GLIDE_MS).apply {
            addUpdateListener {
                if (open === shown) {
                    shown.params.x = it.animatedValue as Int
                    shown.manager.updateViewLayout(shown.root, shown.params)
                }
            }
            start()
        }
        moved()
    }

    /** The window's root: takes a drag (at the edge only) away from Flutter, which keeps the taps. */
    private inner class Root(context: Context) : FrameLayout(context) {
        private val slop = ViewConfiguration.get(context).scaledTouchSlop
        private var fingerX = 0f
        private var fingerY = 0f
        private var from = Spot(0, 0)

        override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
            val shown = open ?: return false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    fingerX = event.rawX
                    fingerY = event.rawY
                    from = Spot(shown.params.x, shown.params.y)
                    shown.glide?.cancel()
                }
                MotionEvent.ACTION_MOVE -> return at == At.EDGE && hypot(event.rawX - fingerX, event.rawY - fingerY) > slop
            }
            return false
        }

        override fun onTouchEvent(event: MotionEvent): Boolean {
            val shown = open ?: return false
            if (at != At.EDGE) return false
            when (event.actionMasked) {
                MotionEvent.ACTION_MOVE -> {
                    val spot = OverlayPlacement.dragged(area(), shown.params.width, shown.params.height,
                                                        from.x + (event.rawX - fingerX).toInt(), from.y + (event.rawY - fingerY).toInt())
                    if (abs(spot.x - shown.params.x) + abs(spot.y - shown.params.y) > 0) {
                        shown.params.x = spot.x
                        shown.params.y = spot.y
                        shown.manager.updateViewLayout(shown.root, shown.params)
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> settle(shown)
            }
            return true
        }

        /** The whole of an edge window is the finger's, not the system's back gesture. */
        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            super.onLayout(changed, left, top, right, bottom)
            systemGestureExclusionRects = if (at == At.EDGE) listOf(Rect(0, 0, right - left, bottom - top)) else emptyList()
        }

        override fun onConfigurationChanged(config: Configuration?) {
            super.onConfigurationChanged(config)
            relayout()
        }
    }

    private companion object {
        const val TAG = "rl-overlay"
        const val CHANNEL = "rungic_link/float"
        const val ENTRYPOINT = "overlayMain"

        /** The window's height until Dart has measured the content. */
        const val GUESS_DP = 160

        /** The edge windows' first place, below the status bar. */
        const val DOWN_DP = 174
        const val GLIDE_MS = 150L
    }
}
