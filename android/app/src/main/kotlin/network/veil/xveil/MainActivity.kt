package network.veil.xveil

import android.Manifest
import android.app.Activity
import android.app.PictureInPictureParams
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.os.Build
import android.os.Bundle
import android.os.UserManager
import android.util.Rational
import android.view.WindowManager
import androidx.activity.OnBackPressedCallback
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragment
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import com.veil.veil_flutter.CallScreenActivity
import com.veil.veil_flutter.CallActionCapability
import com.veil.veil_flutter.VeilDaemonService
import io.flutter.plugin.common.MethodChannel
import network.veil.xveil.MediaPermissionQueue.Outcome

/**
 * Handles the `xveil/media_permissions` MethodChannel (mirrors the macOS
 * MainFlutterWindow handler) so the call media controller can request the
 * RECORD_AUDIO runtime grant before the veil audio engine opens an AAudio
 * capture stream. Camera maps to CAMERA for the video path.
 */
class MainActivity : FlutterFragmentActivity(), CallScreenActivity.Host {
    private companion object {
        const val DOCUMENT_EXPORT_PICKER = "xveil.document_export.picker"
        const val MEDIA_PERMISSION_REQUEST = "xveil.media_permissions.request"
        const val MEDIA_PERMISSION_NAME = "xveil.media_permissions.name"
    }

    private val channelName = "xveil/media_permissions"
    private val pipChannelName = "xveil/pip"
    private val pipEventsChannelName = "xveil/pip_events"
    private val callActionChannelName = "xveil/call_actions"
    private val screenCaptureChannelName = "xveil/screen_capture"
    private val cameraCapabilitiesChannelName = "xveil/camera_capabilities"
    private val nativeCallCameraChannelName = "xveil/native_call_camera"
    private val nativeCallVideoChannelName = "xveil/native_call_video"
    private val audioDevicesChannelName = "xveil/audio_devices"
    private val callAudioRouteChannelName = "xveil/call_audio_route"
    private val callNetworkChannelName = "xveil/call_network"
    private val callForegroundChannelName = "xveil/call_foreground"
    private val whisperModelChannelName = "xveil/whisper_model"
    private val secureScreenChannelName = "xveil/secure_screen"
    private var screenConsentToken: String? = null
    private var screenCaptureSession: String? = null
    private val mediaPermissions = MediaPermissionQueue(
        granted = { permission ->
            ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED
        },
        launch = { permission, requestCode ->
            ActivityCompat.requestPermissions(this, arrayOf(permission), requestCode)
        },
    )
    private var mediaPermissionsEngine: FlutterEngine? = null
    private var mediaPermissionsChannel: MethodChannel? = null
    private var pendingScreenCapture: MethodChannel.Result? = null
    private var callActionChannel: MethodChannel? = null
    private var pipEventsChannel: MethodChannel? = null
    private var screenCaptureChannel: MethodChannel? = null
    private var screenCaptureEngine: FlutterEngine? = null
    private var callForegroundEngine: FlutterEngine? = null
    private var callForegroundOwner: String? = null
    private var nativeCallCamera: NativeCallCamera? = null
    private var nativeCallVideoRenderer: NativeCallVideoRenderer? = null
    private var callNetworkOwner: CallNetworkLocks? = null
    private var callNetworkEngine: FlutterEngine? = null
    private var pendingCallAction: Map<String, String>? = null
    private var pipAutoWanted = false
    private var pipAspect = Rational(16, 9)
    private var previousCallVolumeStream: Int? = null
    private var documentExport: DocumentExport? = null
    private var documentExportPicker: String? = null
    private var quickUnlock: NativeQuickUnlock? = null
    private var reusedBackgroundEngine = false
    private var discardBackgroundEngine = false

    private val forwardBackToFlutter = object : OnBackPressedCallback(true) {
        override fun handleOnBackPressed() {
            this@MainActivity.onBackPressed()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        documentExportPicker = savedInstanceState?.getString(DOCUMENT_EXPORT_PICKER)
        val pendingPermission = savedInstanceState?.getString(MEDIA_PERMISSION_NAME)
        if (pendingPermission != null && savedInstanceState.containsKey(MEDIA_PERMISSION_REQUEST)) {
            mediaPermissions.restorePendingPrompt(
                MediaPermissionQueue.PendingPrompt(
                    pendingPermission,
                    savedInstanceState.getInt(MEDIA_PERMISSION_REQUEST),
                ),
            )
        }
        // Flutter's own callback can be disabled when it has no predictive
        // back transition. Still let Dart handle the Back action in that case.
        onBackPressedDispatcher.addCallback(this, forwardBackToFlutter)
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        // The picker can outlive this window. Persist only its request ID.
        outState.putString(DOCUMENT_EXPORT_PICKER, documentExportPicker)
        // Android can deliver the open permission sheet's result to the recreated window.
        // Keep its slot until that reply arrives. Flutter replies belong to the old window.
        mediaPermissions.pendingPrompt?.let {
            outState.putString(MEDIA_PERMISSION_NAME, it.permission)
            outState.putInt(MEDIA_PERMISSION_REQUEST, it.code)
        }
        super.onSaveInstanceState(outState)
    }

    private fun launchDocumentExport(intent: Intent, pickerId: String) {
        check(documentExportPicker == null)
        documentExportPicker = pickerId
        try {
            startActivityForResult(intent, DocumentExport.REQUEST_CODE)
        } catch (failure: Exception) {
            documentExportPicker = null
            throw failure
        }
    }

    override fun createFlutterFragment(): FlutterFragment {
        val defaults = super.createFlutterFragment()
        return BackFlutterFragment().apply { arguments = defaults.arguments }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        BackgroundNodeEngine.claim().also { reusedBackgroundEngine = it != null }

    class BackFlutterFragment : FlutterFragment() {
        override fun shouldDestroyEngineWithHost(): Boolean {
            val engine = flutterEngine ?: return super.shouldDestroyEngineWithHost()
            val host = activity as? MainActivity ?: return super.shouldDestroyEngineWithHost()
            return host.discardBackgroundEngine || !BackgroundNodeEngine.detach(engine)
        }

        override fun attachToEngineAutomatically(): Boolean =
            (activity as? MainActivity)?.reusedBackgroundEngine != true

        override fun onViewCreated(view: android.view.View, savedInstanceState: Bundle?) {
            super.onViewCreated(view, savedInstanceState)
            val host = activity as? MainActivity ?: return
            if (!host.reusedBackgroundEngine) return
            val target = view as FlutterView
            val engine = flutterEngine ?: return
            check(!target.isAttachedToFlutterEngine)
            fun current() =
                activity === host && view === this.view && flutterEngine === engine &&
                    !host.isFinishing && !host.discardBackgroundEngine
            val deadline = Runnable {
                if (current()) {
                    host.discardBackgroundEngine = true
                    host.finishAndRemoveTask()
                    // An unresponsive isolate cannot certify the old nodes
                    // stopped or the profile released its native handles.
                    android.os.Process.killProcess(android.os.Process.myPid())
                }
            }
            target.postDelayed(deadline, BackgroundNodeEngine.HANDOFF_TIMEOUT_MS)
            fun resolved(safe: Boolean) {
                target.removeCallbacks(deadline)
                if (!current()) return
                if (safe) target.attachToFlutterEngine(engine) else deadline.run()
            }
            MethodChannel(engine.dartExecutor.binaryMessenger, BackgroundNodeEngine.CHANNEL)
                .invokeMethod("prepare", null, object : MethodChannel.Result {
                    override fun success(result: Any?) = resolved(result == true)
                    override fun error(code: String, message: String?, details: Any?) = resolved(false)
                    override fun notImplemented() = resolved(false)
                })
        }

        override fun popSystemNavigator(): Boolean {
            val host = activity as? MainActivity ?: return super.popSystemNavigator()
            // Dart has already handled nested routes and dialogs. Preserve its
            // container owner at the root by using Android's background lifecycle.
            if (host.isTaskRoot && host.moveTaskToBack(false)) return true

            // Flutter's default exit calls the Android dispatcher again.
            val forward = host.forwardBackToFlutter
            val enabled = forward.isEnabled
            forward.isEnabled = false
            return try {
                super.popSystemNavigator()
            } finally {
                forward.isEnabled = enabled
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "xveil/background_permissions",
        ).setMethodCallHandler { call, result ->
            if (call.method != "status") {
                result.notImplemented()
            } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                result.success(true)
            } else {
                val power = getSystemService(Context.POWER_SERVICE) as? PowerManager
                result.success(power?.isIgnoringBatteryOptimizations(packageName))
            }
        }

        if (!flutterEngine.plugins.has(DefaultNetworkMonitorPlugin::class.java)) {
            flutterEngine.plugins.add(DefaultNetworkMonitorPlugin())
        }
        quickUnlock?.dispose()
        quickUnlock = NativeQuickUnlock(this, flutterEngine.dartExecutor.binaryMessenger)
        CallScreenActivity.attachHost(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xveil/call_screen").setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(mapOf(
                    "fullScreen" to CallScreenActivity.fullScreenPermission(this),
                    "fullScreenConfigurable" to (Build.VERSION.SDK_INT >= 34),
                    "notifications" to VeilDaemonService.incomingNotificationStatus(this),
                ))
                "request" -> {
                    try {
                        if (call.argument<String>("target") != "notifications" && Build.VERSION.SDK_INT >= 34) {
                            startActivity(Intent(android.provider.Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT,
                                android.net.Uri.parse("package:$packageName")))
                        } else {
                            startActivity(VeilDaemonService.incomingNotificationSettings(this))
                        }
                        result.success(true)
                    } catch (_: Exception) { result.success(false) }
                }
                else -> result.notImplemented()
            }
        }
        val exportPlugin = flutterEngine.plugins.get(DocumentExportPlugin::class.java)
            as? DocumentExportPlugin ?: DocumentExportPlugin().also { flutterEngine.plugins.add(it) }
        documentExport = exportPlugin.exporter.also { it.attachHost(this, ::launchDocumentExport) }
        nativeCallCamera = NativeCallCamera(this, flutterEngine.renderer)
        nativeCallVideoRenderer = NativeCallVideoRenderer(flutterEngine.renderer)
        // FLAG_SECURE, driven PER ROUTE from Dart (core/secure_screen.dart).
        //
        // Never set once at startup: the flag blacks the window out inside this
        // app's OWN MediaProjection too, so a global FLAG_SECURE would ship a
        // screen-sharing feature (ScreenCaptureService) that shares a black
        // rectangle. Dart holds it only while a route that shows the recovery
        // phrase is mounted, and gives it back on the way out.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            secureScreenChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    val secure = call.argument<Boolean>("secure") ?: false
                    if (secure) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(secure)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            whisperModelChannelName,
        ).setMethodCallHandler { call, result ->
            if (call.method != "ensureInstalled") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            // Asset copy + double integrity verification is intentionally off
            // the UI thread. Only a private path (never model bytes) crosses
            // the Flutter channel.
            Thread {
                try {
                    val path = WhisperModelInstaller.ensureInstalled(applicationContext)
                    runOnUiThread { result.success(path) }
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error("whisper_model_install", error.toString(), null)
                    }
                }
            }.start()
        }
        callNetworkOwner?.retire()
        CallNetworkLocks.retryRetiredOwners()
        val networkOwner = createCallNetworkLocks()
        callNetworkOwner = networkOwner
        callNetworkEngine = flutterEngine
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            callNetworkChannelName,
        ).setMethodCallHandler { call, result ->
            if (callNetworkEngine !== flutterEngine || callNetworkOwner !== networkOwner) {
                result.error("call_network", "Network engine has retired", null)
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "setActive" -> {
                        CallNetworkLocks.retryRetiredOwners()
                        val active = call.argument<Boolean>("active") ?: false
                        result.success(networkOwner.setActive(active))
                    }
                    "isActive" -> result.success(networkOwner.isActive())
                    "retire" -> result.success(CallNetworkResources.retire())
                    "verifyRetirement", "releaseRetirement" -> {
                        val token = (call.arguments as? Map<*, *>)?.get("token") as? String
                            ?: throw IllegalArgumentException()
                        if (call.method == "verifyRetirement") {
                            CallNetworkResources.verifyRetirement(token)
                        } else {
                            CallNetworkResources.releaseRetirement(token)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("call_network", "Network resource operation unavailable", null)
            }
        }
        callForegroundEngine = flutterEngine
        val microphoneOwner = java.util.UUID.randomUUID().toString()
        callForegroundOwner = microphoneOwner
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            callForegroundChannelName,
        ).setMethodCallHandler { call, result ->
            if (callForegroundEngine !== flutterEngine || callForegroundOwner != microphoneOwner) {
                result.error("call_foreground", "Microphone engine has retired", null)
                return@setMethodCallHandler
            }
            try {
                when (call.method) {
                    "setActive" -> {
                        val active = (call.arguments as? Map<*, *>)?.get("active") as? Boolean
                            ?: throw IllegalArgumentException()
                        if (active) {
                            result.success(CallMicrophoneService.start(this, microphoneOwner))
                        } else {
                            CallMicrophoneService.stop(this, microphoneOwner)
                            result.success(true)
                        }
                    }
                    "retire" -> result.success(CallMicrophoneService.retire(this))
                    "verifyRetirement", "releaseRetirement" -> {
                        val token = (call.arguments as? Map<*, *>)?.get("token") as? String
                            ?: throw IllegalArgumentException()
                        if (call.method == "verifyRetirement") {
                            CallMicrophoneService.verifyRetirement(this, token)
                        } else {
                            CallMicrophoneService.releaseRetirement(this, token)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("call_foreground", "Microphone resource operation unavailable", null)
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            audioDevicesChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "listInputs" -> result.success(audioInputDevices())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            callAudioRouteChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setRoute" -> {
                    val speaker = call.argument<Boolean>("speaker") ?: false
                    val preferExternal = call.argument<Boolean>("preferExternal") ?: false
                    result.success(setCallAudioRoute(speaker, preferExternal))
                }
                "release" -> {
                    releaseCallAudioRoute()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        detachMediaPermissions()
        mediaPermissionsEngine = flutterEngine
        val mediaChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        mediaPermissionsChannel = mediaChannel
        mediaChannel.setMethodCallHandler { call, result ->
            val type = call.argument<String>("type") ?: "audio"
            when (call.method) {
                "status" -> result.success(when {
                    mediaRestricted(type) -> "restricted"
                    granted(type) -> "authorized"
                    else -> "notDetermined"
                })
                "request" -> request(type, result)
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            cameraCapabilitiesChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "exactFps" -> {
                    val cameraId = call.argument<String>("cameraId")
                    if (cameraId == null) {
                        result.error("bad_args", "cameraId required", null)
                    } else {
                        result.success(exactCameraFps(cameraId))
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            nativeCallCameraChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    if (!granted("video")) {
                        result.error("permission", "Camera permission is not granted", null)
                        return@setMethodCallHandler
                    }
                    val engine = call.argument<Number>("engine")?.toLong() ?: 0L
                    val width = call.argument<Int>("width") ?: 640
                    val height = call.argument<Int>("height") ?: 480
                    val fps = call.argument<Int>("fps") ?: 30
                    val cameraId = call.argument<String>("cameraId")
                    nativeCallCamera?.start(engine, width, height, fps, cameraId) { value, error ->
                        runOnUiThread {
                            if (error == null) {
                                result.success(value)
                            } else {
                                result.error("camera_start", error, null)
                            }
                        }
                    } ?: result.error("camera_start", "Camera bridge is unavailable", null)
                }
                "list" -> result.success(
                    try {
                        nativeCallCamera?.devices() ?: emptyList<Map<String, Any?>>()
                    } catch (error: Exception) {
                        emptyList<Map<String, Any?>>()
                    },
                )
                "stop" -> {
                    val camera = nativeCallCamera
                    if (camera == null) {
                        result.success(true)
                    } else {
                        camera.stop { runOnUiThread { result.success(true) } }
                    }
                }
                "stats" -> result.success(nativeCallCamera?.stats() ?: emptyMap<String, Any>())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            nativeCallVideoChannelName,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val engine = call.argument<Number>("engine")?.toLong() ?: 0L
                    try {
                        result.success(nativeCallVideoRenderer?.start(engine))
                    } catch (error: Exception) {
                        result.error("video_renderer_start", error.toString(), null)
                    }
                }
                "stop" -> {
                    nativeCallVideoRenderer?.stop()
                    result.success(true)
                }
                "stats" -> result.success(
                    nativeCallVideoRenderer?.stats() ?: emptyMap<String, Any>(),
                )
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pipChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enter" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val width = call.argument<Int>("width") ?: 16
                            val height = call.argument<Int>("height") ?: 9
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(width, height))
                                .build()
                            result.success(enterPictureInPictureMode(params))
                        } else {
                            result.success(false)
                        }
                    }
                    // Leave an ACTIVE PiP window (call ended / lost its video).
                    // There is no direct "exit PiP" API; finishing the activity
                    // would tear down the Flutter engine (and the embedded
                    // node's Dart owners) — moveTaskToBack unpins the task and
                    // dismisses the window while keeping the activity alive.
                    "exit" -> {
                        val inPip =
                            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                isInPictureInPictureMode
                        if (inPip) moveTaskToBack(true)
                        result.success(inPip)
                    }
                    // Arm/disarm PiP for the CURRENT video call. Dart's
                    // paused-lifecycle callback fires after the activity has
                    // already left the resumed state, when the platform refuses
                    // enterPictureInPictureMode — so backgrounding a video call
                    // froze the peer's view instead of continuing in PiP. The
                    // supported paths are autoEnter params (API 31+) and
                    // onUserLeaveHint (below) for older releases.
                    "setAuto" -> {
                        pipAutoWanted = call.argument<Boolean>("enabled") ?: false
                        val width = call.argument<Int>("width") ?: 16
                        val height = call.argument<Int>("height") ?: 9
                        pipAspect = Rational(width, height)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            try {
                                setPictureInPictureParams(
                                    PictureInPictureParams.Builder()
                                        .setAspectRatio(pipAspect)
                                        .setAutoEnterEnabled(pipAutoWanted)
                                        .build()
                                )
                                XVeilLog.i(applicationContext, "xveil-pip") {
                                    "setAuto applied enabled=$pipAutoWanted"
                                }
                            } catch (error: Exception) {
                                // PiP unsupported/disabled by device policy —
                                // surface it, a silent drop cost a debug cycle.
                                XVeilLog.w(applicationContext, "xveil-pip") {
                                    "setPictureInPictureParams failed: $error"
                                }
                            }
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        screenCaptureEngine = flutterEngine
        screenCaptureChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            screenCaptureChannelName,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (screenCaptureChannel !== channel) {
                    result.error("screen_capture", "Capture engine has retired", null)
                    return@setMethodCallHandler
                }
                val session = (call.arguments as? Map<*, *>)?.get("session") as? String
                if (session == null || !ScreenCaptureSessionGate.validSession(session)) {
                    result.error("screen_capture", "Invalid capture session", null)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "start" -> requestScreenCapture(session, result)
                    "stop" -> stopScreenCapture(session, result)
                    else -> result.notImplemented()
                }
            }
        }
        // Media epic: one representative frame of a video the user is SENDING
        // (their own plaintext source file) for the message micro-thumb.
        // MediaMetadataRetriever decodes — keep it off the UI thread.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xveil/video_thumb")
            .setMethodCallHandler { call, result ->
                if (call.method != "frame") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("bad_args", "path required", null)
                    return@setMethodCallHandler
                }
                val maxDim = call.argument<Int>("maxDim") ?: 64
                Thread {
                    val bytes = grabVideoFrame(path, maxDim)
                    // No decodable frame is a normal outcome (unsupported
                    // codec, audio-only container) — null, not an error.
                    runOnUiThread { result.success(bytes) }
                }.start()
            }
        pipEventsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            pipEventsChannelName,
        )
        callActionChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            callActionChannelName,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeInitialAction" -> {
                        val action = pendingCallAction ?: callActionFrom(intent)
                        pendingCallAction = null
                        result.success(action)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        deliverCallAction(intent)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Pre-API-31 has no autoEnter params; this hint is the only moment the
        // platform still accepts a programmatic PiP entry on the way out.
        if (pipAutoWanted &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S
        ) {
            try {
                enterPictureInPictureMode(
                    PictureInPictureParams.Builder()
                        .setAspectRatio(pipAspect)
                        .build()
                )
            } catch (_: Exception) {
            }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: android.content.res.Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipEventsChannel?.invokeMethod(
            "pipChanged",
            isInPictureInPictureMode,
        )
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        deliverCallAction(intent)
    }

    override fun onStop() {
        quickUnlock?.cancel()
        super.onStop()
    }

    override fun onDestroy() {
        CallScreenActivity.detachHost(this)
        quickUnlock?.dispose()
        mediaPermissions.close()
        detachMediaPermissions()
        documentExport?.detachHost(this)
        callNetworkOwner?.retire()
        callNetworkOwner = null
        callNetworkEngine = null
        CallNetworkLocks.retryRetiredOwners()
        releaseCallAudioRoute()
        super.onDestroy()
    }

    /**
     * Route call playout explicitly instead of accepting the device-dependent
     * AudioTrack default. Headsets take precedence for automatic selection;
     * without one, video uses the loudspeaker and audio uses the receiver.
     */
    private fun setCallAudioRoute(speaker: Boolean, preferExternal: Boolean): String? {
        val manager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        return try {
            if (previousCallVolumeStream == null) {
                previousCallVolumeStream = volumeControlStream
            }
            manager.mode = AudioManager.MODE_IN_COMMUNICATION
            // Match the AAudio VOICE_COMMUNICATION stream. Never change the
            // user's volume itself; hardware keys should control this call.
            volumeControlStream = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                AudioManager.STREAM_VOICE_CALL
            } else {
                AudioManager.STREAM_MUSIC // API 26/27 AAudio has no usage setter.
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val available = manager.availableCommunicationDevices
                val external = if (preferExternal) {
                    available.firstOrNull {
                        it.id == manager.communicationDevice?.id &&
                            isExternalCallAudioDevice(it.type)
                    } ?: available.firstOrNull { isExternalCallAudioDevice(it.type) }
                } else null
                val wantedType = if (speaker) {
                    AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                } else {
                    AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                }
                val device = external ?: available.firstOrNull {
                    it.type == wantedType
                }
                if (device != null) {
                    if (!manager.setCommunicationDevice(device)) null
                    else if (external != null) "external"
                    else if (speaker) "speaker" else "earpiece"
                } else if (!speaker) {
                    // Tablets may expose no receiver. Clearing the explicit
                    // route lets Android choose its normal communication path.
                    manager.clearCommunicationDevice()
                    "earpiece"
                } else {
                    null
                }
            } else {
                val external = preferExternal &&
                    manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any {
                        isExternalCallAudioDevice(it.type)
                    }
                @Suppress("DEPRECATION")
                manager.isSpeakerphoneOn = speaker && !external
                if (external) "external" else if (speaker) "speaker" else "earpiece"
            }
        } catch (error: RuntimeException) {
            XVeilLog.w(applicationContext, "xveil-call-audio") {
                "Audio route failed: $error"
            }
            null
        }
    }

    private fun isExternalCallAudioDevice(type: Int): Boolean = when (type) {
        AudioDeviceInfo.TYPE_WIRED_HEADSET,
        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        AudioDeviceInfo.TYPE_USB_HEADSET,
        AudioDeviceInfo.TYPE_USB_DEVICE,
        AudioDeviceInfo.TYPE_USB_ACCESSORY,
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        AudioDeviceInfo.TYPE_BLE_HEADSET -> true
        else -> false
    }

    private fun releaseCallAudioRoute() {
        val manager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                manager.clearCommunicationDevice()
            } else {
                @Suppress("DEPRECATION")
                manager.isSpeakerphoneOn = false
            }
            manager.mode = AudioManager.MODE_NORMAL
        } catch (error: RuntimeException) {
            XVeilLog.w(applicationContext, "xveil-call-audio") {
                "Audio route cleanup failed: $error"
            }
        }
        previousCallVolumeStream?.let { volumeControlStream = it }
        previousCallVolumeStream = null
    }

    /**
     * Prevent Android Wi-Fi power saving from batching call datagrams behind
     * DTIM wakeups. On Q..T LOW_LATENCY only acts with the screen on and the
     * app foregrounded. A concurrent HIGH_PERF lock takes over otherwise.
     * Starting in U HIGH_PERF is itself mapped to LOW_LATENCY by Android, so
     * acquiring a second lock cannot bypass those platform restrictions.
     * Pre-Q devices use HIGH_PERF alone.
     * Engine/Activity retirement requests release. An unconfirmed native
     * release keeps its exact owner for retry instead of discarding the handle.
     */
    private fun needsBackgroundWifiLock(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE

    @Suppress("DEPRECATION")
    private fun createCallNetworkLocks(): CallNetworkLocks {
        val context = applicationContext
        val tag = packageName
        return CallNetworkLocks(
            needsBackgroundWifiLock(),
            mayAcquire = CallNetworkResources::admits,
        ) { background ->
            val wifi = context.getSystemService(Context.WIFI_SERVICE) as WifiManager
            val mode = if (!background && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            val suffix = if (background) "call-screen-off" else "call-low-latency"
            val lock = wifi.createWifiLock(mode, "$tag:$suffix")
            object : CallNetworkLock {
                override val isHeld: Boolean get() = lock.isHeld
                override fun acquire() {
                    lock.setReferenceCounted(false)
                    lock.acquire()
                }
                override fun release() = lock.release()
            }
        }
    }

    private fun requestScreenCapture(session: String, result: MethodChannel.Result) {
        val channel = screenCaptureChannel
        val generation = VeilDaemonService.startTicket()
        if (pendingScreenCapture != null || channel == null || generation == null ||
            ScreenCaptureService.hasUnreleasedCapture() ||
            !ScreenCaptureBridge.begin(session, channel)) {
            result.success(false)
            return
        }
        screenCaptureSession = session
        pendingScreenCapture = result
        try {
            screenConsentToken = ScreenCapturePermissionActivity.launch(this) { resultCode, data ->
                if (pendingScreenCapture !== result) return@launch
                pendingScreenCapture = null
                screenConsentToken = null
                if (resultCode == Activity.RESULT_OK && data != null &&
                    VeilDaemonService.startTicket() == generation &&
                    ScreenCaptureBridge.isCurrent(session)) {
                    try {
                        ScreenCaptureService.start(this, session, generation, resultCode, data)
                        result.success(true)
                    } catch (_: Exception) {
                        ScreenCaptureBridge.retire(session, channel)
                        result.error("screen_capture", "Capture start failed", null)
                    }
                } else {
                    ScreenCaptureBridge.retire(session, channel)
                    if (resultCode != Activity.RESULT_OK) {
                        result.error("screen_capture_consent_declined", "Screen capture consent declined", null)
                    } else {
                        result.error("screen_capture", "Capture request expired", null)
                    }
                }
            }
        } catch (_: Exception) {
            pendingScreenCapture = null
            screenConsentToken = null
            ScreenCaptureBridge.retire(session, channel)
            result.error("screen_capture", "Capture consent failed", null)
        }
    }

    /**
     * Exact AE target ranges supported by the selected Camera2 device.
     *
     * Querying Camera2 before configuring the Flutter controller avoids asking
     * the backend for an unsupported fixed range (for example 60..60, which a
     * compatibility layer may silently broaden to 10..30). Returning only
     * lower==upper ranges lets Dart preserve 60 fps on capable cameras while
     * choosing a stable 30 on the common front-camera profile that tops out
     * there.
     */
    private fun exactCameraFps(cameraId: String): List<Int> {
        return try {
            val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val characteristics = manager.getCameraCharacteristics(cameraId)
            val ranges = characteristics.get(
                CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES,
            ) ?: emptyArray()
            ranges
                .filter { it.lower == it.upper && it.upper > 0 }
                .map { it.upper }
                .distinct()
                .sorted()
        } catch (error: Exception) {
            XVeilLog.w(applicationContext, "xveil-camera") {
                "Unable to query exact FPS ranges for camera $cameraId: $error"
            }
            emptyList()
        }
    }

    private fun audioInputDevices(): List<Map<String, Any?>> {
        val manager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        return manager.getDevices(AudioManager.GET_DEVICES_INPUTS)
            .filter(AudioDeviceInfo::isSource)
            .map { device ->
                val product = device.productName.toString().ifEmpty { "Microphone" }
                val route = when (device.type) {
                    AudioDeviceInfo.TYPE_BUILTIN_MIC -> "built-in"
                    AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired headset"
                    AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "Bluetooth"
                    AudioDeviceInfo.TYPE_USB_DEVICE,
                    AudioDeviceInfo.TYPE_USB_ACCESSORY,
                    AudioDeviceInfo.TYPE_USB_HEADSET -> "USB"
                    AudioDeviceInfo.TYPE_TELEPHONY -> "telephony"
                    AudioDeviceInfo.TYPE_IP -> "IP"
                    AudioDeviceInfo.TYPE_BUS -> "bus"
                    else -> "input"
                }
                mapOf(
                    "id" to device.id.toString(),
                    // Some phones expose several built-in capture routes with
                    // the same product name. Route + opaque id keeps every
                    // choice distinguishable without guessing its purpose.
                    "label" to "$product · $route (${device.id})",
                    "kind" to "input",
                )
            }
    }

    /**
     * First decodable frame of the video at [path], downscaled so its longest
     * side is [maxDim], JPEG-encoded. Null on any failure — the thumb is
     * always optional.
     */
    private fun grabVideoFrame(path: String, maxDim: Int): ByteArray? {
        val retriever = android.media.MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            // A hair in (100ms) rather than 0: many encodes open on a
            // black/blank frame; CLOSEST_SYNC keeps it cheap on any API level.
            val frame = retriever.getFrameAtTime(
                100_000L,
                android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
            ) ?: return null
            val scale = maxDim.toFloat() / maxOf(frame.width, frame.height)
            val scaled = if (scale >= 1f) frame else android.graphics.Bitmap.createScaledBitmap(
                frame,
                maxOf(1, (frame.width * scale).toInt()),
                maxOf(1, (frame.height * scale).toInt()),
                true,
            )
            val out = java.io.ByteArrayOutputStream()
            scaled.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, out)
            out.toByteArray()
        } catch (_: Exception) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun permFor(type: String) =
        if (type == "video") Manifest.permission.CAMERA else Manifest.permission.RECORD_AUDIO

    private fun granted(type: String) =
        ContextCompat.checkSelfPermission(this, permFor(type)) ==
            PackageManager.PERMISSION_GRANTED

    private fun detachMediaPermissions() {
        mediaPermissionsChannel?.setMethodCallHandler(null)
        mediaPermissionsChannel = null
        mediaPermissionsEngine = null
        mediaPermissions.detachWaiters()
    }

    private fun mediaRestricted(type: String): Boolean = try {
        if (type == "video") {
            val policy = getSystemService(Context.DEVICE_POLICY_SERVICE) as? DevicePolicyManager
            policy?.getCameraDisabled(null) == true
        } else {
            val users = getSystemService(Context.USER_SERVICE) as? UserManager
            users?.hasUserRestriction(UserManager.DISALLOW_UNMUTE_MICROPHONE) == true
        }
    } catch (_: SecurityException) {
        false
    }

    private fun request(type: String, result: MethodChannel.Result) {
        if (mediaRestricted(type)) {
            result.success("restricted")
            return
        }
        mediaPermissions.request(permFor(type)) { outcome ->
            result.success(when {
                outcome == Outcome.UNAVAILABLE -> null
                mediaRestricted(type) -> "restricted"
                else -> outcome == Outcome.ALLOWED
            })
        }
    }

    /**
     * The call action this intent is AUTHORISED to perform, or null.
     *
     * This activity is `exported="true"` — it has to be, it is the launcher —
     * so any installed app can start it explicitly with whatever extras it
     * likes. The action extra alone was therefore a request from an unknown
     * party: another app could answer an incoming call, turning on the
     * microphone and camera under permissions the user granted for a call they
     * never took, or hang up a call in progress.
     *
     * The action is now honoured only when it arrives with a capability this
     * process minted for that exact action and has not yet spent. Ours come
     * from the notification's `FLAG_IMMUTABLE` PendingIntents, whose extras no
     * other app can read or rewrite. A forged intent carries no token, or a
     * guessed one, and is dropped.
     */
    private fun callActionFrom(intent: Intent?): Map<String, String>? {
        val action = intent?.getStringExtra(CallActionCapability.EXTRA_CALL_ACTION)
            ?: return null
        val token = intent.getStringExtra(CallActionCapability.EXTRA_CALL_TOKEN)
        val session = intent.getStringExtra(CallActionCapability.EXTRA_CALL_SESSION) ?: return null
        if ((action != "accept" && action != "hangup") ||
            !CallActionCapability.consume(action, token, session)) {
            XVeilLog.w(applicationContext, "XVeilCall") {
                "call action rejected: no valid scoped capability"
            }
            return null
        }
        return mapOf("action" to action, "session" to session)
    }

    override fun dispatchCallScreenAction(intent: Intent): Boolean = deliverCallAction(intent)

    private fun deliverCallAction(intent: Intent?): Boolean {
        val action = callActionFrom(intent) ?: return false
        val channel = callActionChannel
        if (channel == null) {
            pendingCallAction = action
        } else {
            channel.invokeMethod("callAction", action)
        }
        return true
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        mediaPermissions.complete(requestCode) { permission ->
            val index = permissions.indexOf(permission)
            when (grantResults.getOrNull(index)) {
                PackageManager.PERMISSION_DENIED -> Outcome.DENIED
                PackageManager.PERMISSION_GRANTED ->
                    if (ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED)
                        Outcome.ALLOWED else Outcome.UNAVAILABLE
                else -> Outcome.UNAVAILABLE
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        if (callNetworkEngine === flutterEngine) {
            callNetworkOwner?.retire()
            callNetworkOwner = null
            callNetworkEngine = null
        }
        if (mediaPermissionsEngine === flutterEngine) detachMediaPermissions()
        documentExport?.detachHost(this)
        documentExport = null
        nativeCallCamera?.stop()
        nativeCallCamera = null
        nativeCallVideoRenderer?.stop()
        nativeCallVideoRenderer = null
        if (screenCaptureEngine === flutterEngine) {
            screenCaptureSession?.let { stopScreenCapture(it, null) }
            screenCaptureChannel = null
            screenCaptureEngine = null
        }
        // The Dart owner is gone; never leave the ongoing-call notification
        // (and its microphone grant) dangling past the engine.
        if (callForegroundEngine === flutterEngine) {
            callForegroundOwner?.let {
                try { CallMicrophoneService.stop(this, it) } catch (_: Exception) {}
            }
            callForegroundOwner = null
            callForegroundEngine = null
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == DocumentExport.REQUEST_CODE) {
            val pickerId = documentExportPicker
            documentExportPicker = null
            if (pickerId != null) documentExport?.onPickerResult(pickerId, resultCode, data)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun stopScreenCapture(session: String, result: MethodChannel.Result?) {
        // An old engine's stop must never cancel a replacement's consent or
        // stop its service. The bridge fences queued starts before OS cleanup.
        val channel = screenCaptureChannel
        if (channel == null || screenCaptureSession != session) {
            result?.success(null)
            return
        }
        ScreenCaptureBridge.retire(session, channel)
        val pendingResult = pendingScreenCapture
        pendingScreenCapture = null
        ScreenCapturePermissionActivity.cancel(screenConsentToken)
        screenConsentToken = null
        pendingResult?.success(false)
        ScreenCaptureService.stop(this, session) { error ->
            if (error == null) {
                if (screenCaptureSession == session) screenCaptureSession = null
                result?.success(null)
            } else {
                result?.error("screen_capture", "Capture stop failed", null)
            }
        }
    }
}
