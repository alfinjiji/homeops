package app.homeops.homeops

import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/**
 * Bridges Flutter to the embedded Tailscale node (`homeopsnet`, built by gomobile
 * into app/libs/homeopsnet.aar). It is reached by reflection so the app still
 * builds, and reports "unavailable", when the library was not bundled.
 */
class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())

    private fun lib(): Class<*>? = try {
        Class.forName("homeopsnet.Homeopsnet")
    } catch (_: Throwable) {
        null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.homeops/net")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "available" -> result.success(lib() != null)
                    "start" -> {
                        val cls = lib()
                        if (cls == null) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val a = call.arguments as Map<*, *>
                        thread(name = "homeops-net-start") {
                            try {
                                val json = cls.getMethod(
                                    "start", String::class.java, String::class.java,
                                    String::class.java, String::class.java,
                                ).invoke(
                                    null, a["stateDir"] as String, a["hostname"] as String,
                                    (a["authKey"] as String?) ?: "", a["target"] as String,
                                ) as String
                                main.post { result.success(json) }
                            } catch (e: Throwable) {
                                val cause = e.cause ?: e
                                main.post { result.error("start_failed", cause.message, null) }
                            }
                        }
                    }
                    "stop" -> {
                        try {
                            lib()?.getMethod("stop")?.invoke(null)
                        } catch (_: Throwable) {
                        }
                        setKeepAlive(false)
                        result.success(null)
                    }
                    "keepAlive" -> {
                        setKeepAlive(call.argument<Boolean>("on") == true)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** Foreground service so Android keeps the process alive while backing up. */
    private fun setKeepAlive(on: Boolean) {
        val i = Intent(this, TunnelService::class.java)
        if (on) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) startForegroundService(i) else startService(i)
        } else {
            stopService(i)
        }
    }
}
