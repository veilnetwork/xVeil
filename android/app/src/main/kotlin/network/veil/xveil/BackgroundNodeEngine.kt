package network.veil.xveil

import android.os.Handler
import android.os.Looper
import com.veil.veil_flutter.VeilDaemonService
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** Owns an engine between windows or while its detached node is shutting down. */
internal object BackgroundNodeEngine {
    const val CHANNEL = "xveil/background_window"
    const val HANDOFF_TIMEOUT_MS = 25_000L

    private class Detached(val engine: FlutterEngine) {
        var unsubscribe: (() -> Unit)? = null
        var retiring = false
    }

    private val main = Handler(Looper.getMainLooper())
    private var detached: Detached? = null

    fun detach(engine: FlutterEngine): Boolean {
        if (detached != null) return false
        val owner = Detached(engine)
        detached = owner
        if (VeilDaemonService.keepsNodeAlive()) {
            owner.unsubscribe = VeilDaemonService.onNodeKeepaliveStopped { retire(owner) }
        } else {
            // Dart owns the embedded nodes, even if a calling or cached
            // Android process lives on after the window is removed.
            main.post { retire(owner) }
        }
        return true
    }

    fun claim(): FlutterEngine? {
        val owner = detached ?: return null
        if (!VeilDaemonService.keepsNodeAlive()) retire(owner)
        detached = null
        owner.unsubscribe?.invoke()
        owner.unsubscribe = null
        return owner.engine
    }

    private fun retire(owner: Detached) {
        if (detached !== owner || owner.retiring) return
        owner.retiring = true
        owner.unsubscribe?.invoke()
        owner.unsubscribe = null
        fun complete(clean: Boolean) {
            // A window may have claimed the engine while Dart was draining.
            // Its separate prepare call joins the same teardown.
            if (detached !== owner) return
            detached = null
            if (clean) {
                owner.engine.destroy()
            } else {
                // Without the isolate's acknowledgement, destroying the
                // engine alone cannot prove its embedded node threads stopped.
                android.os.Process.killProcess(android.os.Process.myPid())
            }
        }
        val deadline = Runnable { complete(false) }
        main.postDelayed(deadline, HANDOFF_TIMEOUT_MS)
        fun resolved(clean: Boolean) {
            main.removeCallbacks(deadline)
            complete(clean)
        }
        MethodChannel(owner.engine.dartExecutor.binaryMessenger, CHANNEL)
            .invokeMethod("retire", null, object : MethodChannel.Result {
                override fun success(result: Any?) = resolved(result == true)
                override fun error(code: String, message: String?, details: Any?) = resolved(false)
                override fun notImplemented() = resolved(false)
            })
    }
}
