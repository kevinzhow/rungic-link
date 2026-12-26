// SPDX-License-Identifier: MIT
package com.rungic.link

import android.content.Context
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The bubbles' Flutter engines and their line to the app's own (docs/123 “Android：对话泡泡”).
 *
 * The app's engine holds the links to the phones and belongs to MainActivity's window. A bubble can
 * be open over MainActivity, and an engine draws in one window only, so each open bubble has a light
 * engine of its own (the entrypoint `bubbleMain`), spawned from the app's
 * (https://docs.flutter.dev/add-to-app/multiple-flutters). It has no link: what it asks the phone goes
 * through here to the app's Dart (lib/src/app/bubble_relay.dart) and out on the one link there is.
 *
 * Android stops a collapsed bubble's activity (seen on Android 16; it may also destroy it) and
 * destroys it when the bubble goes. Its engine is then kept for the next bubble, holding nothing of
 * what it showed: engines started and ended leak native memory (measured, docs/123), so there are
 * never more than there were bubbles at once.
 *
 * On `rungic_link/bubble`, both engines. From the app's: `state` (the phones), `event` (a text came
 * or went). From a bubble's: `ready`, `request` (answered by the app's), `read`. To a bubble's:
 * `show` (null: nothing), `state`, `event`. Main thread only.
 */
class Bubbles(private val app: LinkApplication, private val engines: FlutterEngineGroup, main: BinaryMessenger) :
    MethodChannel.MethodCallHandler {
    private val link = MethodChannel(main, CHANNEL).also { it.setMethodCallHandler(this) }

    /** What the app's Dart last said of the phones; null until it runs. */
    private var state: String? = null

    private class Stage(val engine: FlutterEngine, val channel: MethodChannel) {
        var conversation: Conversation? = null
    }

    private val idle = ArrayDeque<Stage>()
    private val open = HashMap<BubbleActivity, Stage>()

    /** On view: a collapsed bubble is not, though its activity may live on. */
    fun isOnView(id: String): Boolean = open.any { (activity, stage) -> activity.onView && stage.conversation?.id == id }

    /** The app's Dart listens (its first `state`): presses on notifications reach the phones' centres. */
    val ready: Boolean get() = state != null

    /** The engine for [activity], showing [conversation]. */
    fun open(activity: BubbleActivity, conversation: Conversation): FlutterEngine {
        val kept = idle.removeFirstOrNull()
        val stage = kept ?: start()
        stage.conversation = conversation
        open[activity] = stage
        if (kept != null) stage.channel.invokeMethod("show", show(stage))          // a new one asks (`ready`)
        Log.i(TAG, "open (${if (kept == null) "a new engine" else "a kept engine"}); ${open.size} open, ${idle.size} kept")
        return stage.engine
    }

    fun close(activity: BubbleActivity) {
        val stage = open.remove(activity) ?: return
        stage.conversation = null
        stage.channel.invokeMethod("show", null)
        idle.addLast(stage)
        Log.i(TAG, "closed; ${open.size} open, ${idle.size} kept")
    }

    /** Its plugins are the app engine's business: it only draws and asks through [CHANNEL]. */
    private fun start(): Stage = engines.createAndRunEngine(FlutterEngineGroup.Options(app)
        .setDartEntrypoint(DartExecutor.DartEntrypoint(FlutterInjector.instance().flutterLoader().findAppBundlePath(), ENTRYPOINT))
        .setAutomaticallyRegisterPlugins(false)).let { engine ->
        val stage = Stage(engine, MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL))
        stage.channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> result.success(show(stage))
                "request" -> link.invokeMethod("request", call.arguments, result)
                "read" -> {
                    stage.conversation?.let { app.conversations.readInBubble(it.id) }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        stage
    }

    private fun show(stage: Stage): Map<String, Any?>? =
        stage.conversation?.let { mapOf("phone" to it.phone, "address" to it.address, "state" to state) }

    /** From the app's Dart. */
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "state" -> {
                state = call.argument<String>("state")
                app.conversations.phones(call.argument<List<Map<String, Any>>>("phones").orEmpty()
                    .map { (it["id"] as String) to (it["ground"] as Number).toInt() })
                open.values.forEach { it.channel.invokeMethod("state", state) }
                app.native.listening()
            }
            "event" -> open.values.forEach { it.channel.invokeMethod("event", call.arguments) }
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    private companion object {
        const val TAG = "rl-bubble"
        const val CHANNEL = "rungic_link/bubble"
        const val ENTRYPOINT = "bubbleMain"
    }
}

/**
 * One conversation in a bubble, on an engine of its own (Bubbles). Only the bubble of the
 * conversation's notification opens it. MainActivity and its engine are not involved: they stay as
 * they are behind an open bubble.
 */
class BubbleActivity : FlutterActivity() {
    private val app: LinkApplication get() = application as LinkApplication

    override fun provideFlutterEngine(context: Context): FlutterEngine = app.bubbles.open(this, Conversation(
        intent.getStringExtra(Conversations.EXTRA_PHONE).orEmpty(), intent.getStringExtra(Conversations.EXTRA_ADDRESS).orEmpty()))

    override fun shouldDestroyEngineWithHost(): Boolean = false

    /** Expanded, and the screen on. */
    var onView = false
        private set

    override fun onStart() {
        super.onStart()
        onView = true
    }

    override fun onStop() {
        onView = false
        super.onStop()
    }

    override fun onDestroy() {
        super.onDestroy()          // detaches the engine first
        app.bubbles.close(this)
    }
}
