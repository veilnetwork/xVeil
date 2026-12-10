package network.veil.qa.clockplatformprobe

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import network.veil.xveil.LocalBootClock

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xveil/boot_clock").setMethodCallHandler { call, result ->
            if (call.method == "marker") result.success(LocalBootClock.marker(applicationContext))
            else result.notImplemented()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xveil/clock_stand").setMethodCallHandler { call, result ->
            if (call.method == "scratch") result.success(filesDir.absolutePath)
            else result.notImplemented()
        }
    }
}
