package network.veil.qa.meshprobe

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import network.veil.xveil.MeshWorker

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MeshWorker.register(applicationContext, flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xveil/mesh_probe")
            .setMethodCallHandler { _, result -> result.success(filesDir.absolutePath) }
    }
}
