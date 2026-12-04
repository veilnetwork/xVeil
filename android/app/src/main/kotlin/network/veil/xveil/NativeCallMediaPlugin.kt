package network.veil.xveil

import android.Manifest
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Call sources belong to one engine, including when it outlives its window. */
internal class NativeCallMediaPlugin : FlutterPlugin, ActivityAware {
    private val main = Handler(Looper.getMainLooper())
    private var attached = false
    private var camera: NativeCallCamera? = null
    private var video: NativeCallVideoRenderer? = null
    private var cameraChannel: MethodChannel? = null
    private var videoChannel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        cameraChannel = MethodChannel(binding.binaryMessenger, "xveil/native_call_camera").also {
            it.setMethodCallHandler { call, result -> handleCamera(binding, call, result) }
        }
        videoChannel = MethodChannel(binding.binaryMessenger, "xveil/native_call_video").also {
            it.setMethodCallHandler { call, result -> handleVideo(binding, call, result) }
        }
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attached = true
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onDetachedFromActivity() {
        attached = false
        // Keep the sources available to a later stop on this engine.
        // A window handoff may ask Dart to tear down its engine after this.
        camera?.stop()
        video?.stop()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        onDetachedFromActivity()
        cameraChannel?.setMethodCallHandler(null)
        videoChannel?.setMethodCallHandler(null)
        cameraChannel = null
        videoChannel = null
        camera = null
        video?.dispose()
        video = null
    }

    private fun handleCamera(
        binding: FlutterPlugin.FlutterPluginBinding,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            when (call.method) {
                "start" -> {
                    if (!attached) {
                        result.error("camera_start", "Camera bridge is unavailable", null)
                        return
                    }
                    if (ContextCompat.checkSelfPermission(binding.applicationContext, Manifest.permission.CAMERA)
                        != PackageManager.PERMISSION_GRANTED
                    ) {
                        result.error("permission", "Camera permission is not granted", null)
                        return
                    }
                    camera(binding).start(
                        call.argument<Number>("engine")?.toLong() ?: 0L,
                        call.argument<Int>("width") ?: 640,
                        call.argument<Int>("height") ?: 480,
                        call.argument<Int>("fps") ?: 30,
                        call.argument<String>("cameraId"),
                    ) { value, error ->
                        main.post {
                            if (error == null) result.success(value)
                            else result.error("camera_start", error, null)
                        }
                    }
                }
                "list" -> result.success(if (attached) camera(binding).devices() else emptyList<Any>())
                "stop" -> {
                    val source = camera
                    if (source == null) result.success(true)
                    else source.stop { main.post { result.success(true) } }
                }
                "stats" -> result.success(camera?.stats() ?: emptyMap<String, Any>())
                else -> result.notImplemented()
            }
        } catch (_: LinkageError) {
            result.error("camera_unavailable", "Native camera is unavailable", null)
        } catch (error: Exception) {
            if (call.method == "list") result.success(emptyList<Any>())
            else result.error("camera_start", error.message, null)
        }
    }

    private fun camera(binding: FlutterPlugin.FlutterPluginBinding): NativeCallCamera =
        camera ?: NativeCallCamera(binding.applicationContext, binding.textureRegistry).also { camera = it }

    private fun handleVideo(
        binding: FlutterPlugin.FlutterPluginBinding,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            when (call.method) {
                "start" -> {
                    if (!attached) {
                        result.error("video_renderer_start", "Video renderer is unavailable", null)
                        return
                    }
                    val renderer = video ?: NativeCallVideoRenderer(
                        binding.applicationContext,
                        binding.textureRegistry,
                    ).also { video = it }
                    renderer.start(call.argument<Number>("engine")?.toLong() ?: 0L) { value, error ->
                        if (error == null) result.success(value)
                        else result.error("video_renderer_start", error, null)
                    }
                }
                "stop" -> {
                    val renderer = video
                    if (renderer == null) result.success(true)
                    else renderer.stop { result.success(true) }
                }
                "stats" -> result.success(video?.stats() ?: emptyMap<String, Any>())
                else -> result.notImplemented()
            }
        } catch (_: LinkageError) {
            result.error("video_renderer_unavailable", "Native video renderer is unavailable", null)
        } catch (error: Exception) {
            result.error("video_renderer_start", error.message, null)
        }
    }
}
