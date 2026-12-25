package com.rungic.link

import android.app.Application
import android.util.Log
import android.view.SurfaceView
import android.view.ViewGroup
import dev.kevinzhow.rdp_client.RdpTexturePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Rungic Link's process: one Flutter engine for the whole process, made here and kept in
 * FlutterEngineCache, so Dart (the link to the phone, SMS, calls) runs from process start to
 * process end and MainActivity only shows it. Dart's main runs once; every native channel is
 * registered on this engine once, not per activity. LinkService (started by Dart's `status` while
 * a phone is paired) keeps the process alive when no activity is open. It is the first engine of a
 * FlutterEngineGroup, from which the floating window (LinkOverlay) spawns its light ones.
 *
 * Remote desktop: librdpbridge.so is loaded through the JVM first, as RemoteSurface's MainActivity
 * does (WinPR needs the JavaVM that only JNI_OnLoad supplies; Dart's dlopen then reuses the
 * handle), and RemoteSurface's RdpTexturePlugin answers `remote_surface/texture` and drives
 * `remote_surface/wake`. Without the library (an APK built without RUNGIC_RDP_NATIVE) nothing is
 * registered and Dart reports the engine missing.
 */
class LinkApplication : Application() {
    lateinit var engine: FlutterEngine
        private set
    lateinit var native: LinkNative
        private set
    lateinit var notifications: LinkNotifications
        private set
    lateinit var permissions: Permissions
        private set
    lateinit var telecom: TelecomCalls
        private set
    lateinit var background: BackgroundCare
        private set
    lateinit var push: LinkPush
        private set
    lateinit var overlay: LinkOverlay
        private set
    var rdp: RdpTexturePlugin? = null
        private set

    private var activityRef = WeakReference<MainActivity>(null)
    private var resumed = false

    /** The activity while it exists (the remote desktop's video view goes into it). */
    val activity: MainActivity? get() = activityRef.get()

    /** The activity while it is on screen (permission dialogs start from it). */
    val resumedActivity: MainActivity? get() = if (resumed) activityRef.get() else null

    override fun onCreate() {
        super.onCreate()
        val rdpLoaded = try {
            System.loadLibrary("rdpbridge")
            true
        } catch (e: UnsatisfiedLinkError) {
            Log.i(TAG, "no remote desktop engine in this build: ${e.message}")
            false
        }
        val engines = FlutterEngineGroup(this)
        overlay = LinkOverlay(this, engines)
        notifications = LinkNotifications(this, overlay::gone)
        permissions = Permissions(this)
        telecom = TelecomCalls(this)
        background = BackgroundCare(this)
        push = LinkPush(this)
        // Dart's main starts here and its messages come back on this thread, after the handlers below are set.
        val engine = engines.createAndRunDefaultEngine(this)
        val messenger = engine.dartExecutor.binaryMessenger
        native = LinkNative(this, messenger)
        AndroidScreenNative(this, messenger)
        if (rdpLoaded) {
            val texture = MethodChannel(messenger, RdpTexturePlugin.CHANNEL)
            val wake = MethodChannel(messenger, RdpTexturePlugin.WAKE_CHANNEL)
            rdp = RdpTexturePlugin(engine.renderer, videoHost, texture, wake).also { texture.setMethodCallHandler(it) }
        }
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        this.engine = engine
        push.start()
    }

    /** RdpTexturePlugin's video view goes into whichever MainActivity is current. */
    private val videoHost = object : RdpTexturePlugin.VideoViewHost {
        override fun createVideoView(): SurfaceView =
            (activity ?: throw IllegalStateException("no activity for the desktop's video")).createVideoView()

        override fun destroyVideoView(view: SurfaceView) {
            (view.parent as? ViewGroup)?.removeView(view)
        }
    }

    fun attach(activity: MainActivity) { activityRef = WeakReference(activity) }

    fun detach(activity: MainActivity) {
        if (activityRef.get() !== activity) return
        activityRef = WeakReference(null)
        resumed = false
        permissions.activityGone()
    }

    fun activityResumed(activity: MainActivity, on: Boolean) {
        if (activityRef.get() !== activity) return
        resumed = on
        if (on) permissions.activityResumed()
    }

    /** 挂断 (or 拒接) on a notification or the floating window: the ringing stops at once, and the
     * call leaves Telecom; Dart hangs up on the phone. */
    fun hangUp(id: String, info: Map<String, String>) {
        notifications.cancel(id)
        // A pushed call not listed yet: the hang-up goes to the phone once it lists the call.
        val held = info["call"]?.let(telecom::pressHangUp) ?: false
        if (!held) native.notificationAction(id, LinkNotifications.HANGUP, null, info)
    }

    /** The call notification answered from here (接听), whose audio is about to start. */
    var answered: String? = null

    /** The ringing stopped without 接听 here, or the call's audio stopped: the activity no longer
     * shows over the lock screen. A call answered here keeps it until its audio stops, so the
     * call's microphone starts while Link is on screen (see LinkService). */
    fun callEnded() {
        answered = null
        activity?.showForCall(false)
    }

    companion object {
        const val ENGINE_ID = "link"
        private const val TAG = "rl-app"
    }
}
