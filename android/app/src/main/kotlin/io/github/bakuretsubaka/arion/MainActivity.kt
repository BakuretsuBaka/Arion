package io.github.bakuretsubaka.arion

import android.os.Handler
import android.os.Looper
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Bridges Dart to yt-dlp (youtubedl-android) on the "arion/ytdlp" channel. */
class MainActivity : AudioServiceActivity() {
    private val pool = Executors.newFixedThreadPool(4)
    private val main = Handler(Looper.getMainLooper())

    companion object {
        @Volatile private var initialized = false

        @Synchronized
        private fun init(activity: FlutterActivity) {
            if (!initialized) {
                YoutubeDL.getInstance().init(activity.applicationContext)
                initialized = true
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/ytdlp").setMethodCallHandler { call, result ->
            pool.execute {
                try {
                    init(this)
                    val ytdl = YoutubeDL.getInstance()
                    val value: Any? = when (call.method) {
                        "init" -> ytdl.versionName(applicationContext) ?: ytdl.version(applicationContext)
                        "update" -> {
                            ytdl.updateYoutubeDL(applicationContext, YoutubeDL.UpdateChannel.STABLE)
                            ytdl.versionName(applicationContext) ?: ytdl.version(applicationContext)
                        }
                        "run" -> {
                            val args = call.argument<List<String>>("args") ?: emptyList()
                            val request = YoutubeDLRequest(emptyList<String>()).addCommands(args)
                            request.addOption("--cache-dir", cacheDir.resolve("yt-dlp").absolutePath)
                            ytdl.execute(request).out
                        }
                        else -> null
                    }
                    main.post {
                        if (call.method in listOf("init", "update", "run")) result.success(value) else result.notImplemented()
                    }
                } catch (e: Throwable) {
                    main.post { result.error("ytdlp", "${e.javaClass.simpleName}: ${e.message ?: ""}".trim(), null) }
                }
            }
        }
    }
}
