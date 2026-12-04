package network.veil.xveil

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.view.TextureRegistry
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors

/**
 * Owns the Flutter texture used by the decoded remote call video.
 *
 * libveil_media posts decoded RGBA buffers straight into this Surface from
 * its render worker. Dart only polls small cadence counters; no video
 * pixels or per-frame platform-channel messages cross the Flutter isolate.
 */
class NativeCallVideoRenderer(
    private val context: Context,
    private val textures: TextureRegistry,
) {
    private class Output(
        val engineAddress: Long,
        val entry: TextureRegistry.SurfaceTextureEntry,
        val surface: Surface,
        val textureId: Long,
    ) {
        val drained = CompletableFuture<Void>()
        var attached = false // Accessed by the native surface worker.
        var ready = false // Accessed by the Android main thread.
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { task ->
        Thread(task, "xveil-call-video-surface")
    }
    private var output: Output? = null
    private var stopFence = CompletableFuture.completedFuture<Void>(null)

    companion object {
        init {
            System.loadLibrary("veil_media")
        }
    }

    private external fun nativeAttachRemoteSurface(engineAddress: Long, surface: Surface): Int
    private external fun nativeDetachRemoteSurface(engineAddress: Long): Int
    private external fun nativeRemoteVideoStats(engineAddress: Long): LongArray

    fun start(engineAddress: Long, reply: (Map<String, Any>?, String?) -> Unit) {
        require(engineAddress != 0L) { "media engine is not available" }
        stop()
        val entry = textures.createSurfaceTexture()
        var target: Surface? = null
        try {
            val textureId = entry.id()
            val texture = entry.surfaceTexture()
            texture.setDefaultBufferSize(640, 360)
            target = Surface(texture)
            val started = Output(engineAddress, entry, target, textureId)
            worker.execute {
                val error = attach(started)
                main.post {
                    when {
                        output !== started -> started.drained.thenRun {
                            reply(null, "Video renderer start cancelled")
                        }
                        error != null -> stop { reply(null, error) }
                        else -> {
                            started.ready = true
                            reply(mapOf("textureId" to started.textureId), null)
                        }
                    }
                }
            }
            output = started
        } finally {
            if (output?.entry !== entry) releaseOutput(target, entry)
        }
    }

    private fun attach(started: Output): String? = try {
        val rc = nativeAttachRemoteSurface(started.engineAddress, started.surface)
        started.attached = rc == 0
        if (started.attached) null else "native remote surface attach failed: $rc"
    } catch (_: LinkageError) {
        "Native video renderer is unavailable"
    } catch (error: Exception) {
        error.message ?: "Native video renderer could not attach the surface"
    }

    fun stop(done: (() -> Unit)? = null) {
        val stopped = output
        if (stopped != null) {
            output = null
            // JNI waits for the render worker to finish posting to the old
            // Surface. Keep that wait off main, but acknowledge the stop only
            // after JNI has returned and the Flutter texture has been released.
            stopFence = stopped.drained
            worker.execute {
                try {
                    if (stopped.attached) nativeDetachRemoteSurface(stopped.engineAddress)
                } catch (error: LinkageError) {
                    logDetachFailure(error)
                } catch (error: Exception) {
                    logDetachFailure(error)
                } finally {
                    main.post {
                        releaseOutput(stopped.surface, stopped.entry)
                        stopped.drained.complete(null)
                    }
                }
            }
        }
        // A window detach may have already queued the native stop for Dart.
        if (done != null) stopFence.thenRun { done() }
    }

    fun dispose() {
        stop()
        worker.shutdown()
    }

    private fun logDetachFailure(error: Throwable) {
        XVeilLog.w(context, "xveil-call-video") {
            "Native video renderer could not detach the surface: ${error.javaClass.simpleName}"
        }
    }

    private fun releaseOutput(target: Surface?, entry: TextureRegistry.SurfaceTextureEntry?) {
        try {
            target?.release()
        } catch (_: Exception) {}
        try {
            entry?.release()
        } catch (_: Exception) {}
    }

    fun stats(): Map<String, Any> {
        val current = output
        if (current == null || !current.ready) return mapOf("video_texture_running" to false)
        val values = nativeRemoteVideoStats(current.engineAddress)
        if (values.size < 7) return mapOf("video_texture_running" to true)
        val frames = values[0]
        val firstNs = values[3]
        val lastNs = values[4]
        val elapsedNs = lastNs - firstNs
        val fps = if (frames >= 2 && elapsedNs > 0) {
            (frames - 1).toDouble() * 1_000_000_000.0 / elapsedNs.toDouble()
        } else {
            0.0
        }
        val result = mutableMapOf<String, Any>(
            "video_texture_running" to true,
            "video_texture_id" to current.textureId,
            "video_texture_frames" to frames,
            "video_texture_width" to values[1],
            "video_texture_height" to values[2],
            "video_texture_fps" to ((fps * 10.0).toInt() / 10.0),
            "video_texture_max_gap_ms" to values[5] / 1_000_000,
            "video_texture_holds_75ms" to values[6],
        )
        if (values.size >= 15) {
            val decodedFrames = values[7]
            val decodedElapsedNs = values[9] - values[8]
            val decodedFps = if (decodedFrames >= 2 && decodedElapsedNs > 0) {
                (decodedFrames - 1).toDouble() * 1_000_000_000.0 / decodedElapsedNs.toDouble()
            } else {
                0.0
            }
            result += mapOf(
                "video_decoded_frames" to decodedFrames,
                "video_decoded_fps" to ((decodedFps * 10.0).toInt() / 10.0),
                "video_decoded_max_gap_ms" to values[10] / 1_000_000,
                "video_decoded_holds_75ms" to values[11],
                "video_texture_coalesced_frames" to maxOf(0L, decodedFrames - frames),
                "video_texture_max_work_ms" to values[12].toDouble() / 1_000_000.0,
                "video_texture_work_holds_16ms" to values[13],
                "video_texture_work_holds_33ms" to values[14],
            )
        }
        return result
    }
}
