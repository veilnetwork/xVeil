package network.veil.xveil

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Only the executable extracted by PackageManager from this signed APK. */
internal object MeshWorker {
    fun register(context: Context, engine: FlutterEngine) {
        val dir = context.applicationInfo.nativeLibraryDir
        MethodChannel(engine.dartExecutor.binaryMessenger, "xveil/mesh_worker")
            .setMethodCallHandler { call, result ->
                if (call.method != "bundledWorker") {
                    result.notImplemented()
                } else {
                    result.success(runCatching {
                        val base = File(dir).canonicalFile
                        val worker = File(base, "libxveil_yggdrasil.so")
                        worker.takeIf {
                            it.canonicalFile == it && it.isFile && it.canExecute() && !it.canWrite()
                        }?.absolutePath
                    }.getOrNull())
                }
            }
    }
}
