package io.github.bakuretsubaka.arion

import android.net.Uri
import android.os.Handler
import android.provider.OpenableColumns
import java.io.File
import android.os.Looper
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/** Bridges Dart to yt-dlp (youtubedl-android) on the "arion/ytdlp" channel. */
class MainActivity : AudioServiceActivity() {
    private val searchProcessId = Regex("99[0-9]{18}")
    private val main = Handler(Looper.getMainLooper())

    companion object {
        // One set of threads for the whole app. The audio service keeps the
        // process alive when Android recreates the activity, so threads made
        // per activity would pile up and never stop.
        private val pool = Executors.newFixedThreadPool(4)
        private val cancellations = Executors.newSingleThreadExecutor()
        private val searches = ConcurrentHashMap<String, AtomicBoolean>()
        @Volatile private var initialized = false
        // The library removes the old yt-dlp file before installing an update.
        // Regular requests can run together, but never during replacement.
        private val binaryLock = ReentrantReadWriteLock(true)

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
        // Audio files opened from other apps arrive as content: links that only
        // Android can read; copy one to the cache for Dart.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/openfile").setMethodCallHandler { call, result ->
            if (call.method != "copy") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val link = call.argument<String>("uri")
            if (link == null) {
                result.error("openfile", "Missing uri", null)
                return@setMethodCallHandler
            }
            pool.execute {
                try {
                    val uri = Uri.parse(link)
                    var name = "opened"
                    contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                        if (it.moveToFirst()) it.getString(0)?.let { n -> name = n }
                    }
                    // Each file gets a folder of its own, so opening another one
                    // never replaces or deletes a song you liked or queued.
                    val root = File(cacheDir, "opened").apply { mkdirs() }
                    val dir = File(root, java.util.UUID.randomUUID().toString()).apply { mkdirs() }
                    val target = File(dir, File(name).name)
                    try {
                        contentResolver.openInputStream(uri)!!.use { input ->
                            target.outputStream().use { input.copyTo(it) }
                        }
                    } catch (e: Exception) {
                        dir.deleteRecursively()
                        throw e
                    }
                    // The newest few stay.
                    root.listFiles()?.sortedByDescending { it.lastModified() }?.drop(25)?.forEach { it.deleteRecursively() }
                    main.post { result.success(target.absolutePath) }
                } catch (e: Exception) {
                    main.post { result.error("openfile", e.message, null) }
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/ytdlp").setMethodCallHandler { call, result ->
            val processId = call.argument<String>("processId")
            if (processId != null && !searchProcessId.matches(processId)) {
                result.error("ytdlp", "Invalid search process ID", null)
                return@setMethodCallHandler
            }
            if (call.method == "cancel") {
                val cancelled = processId?.let { searches[it] }
                if (processId != null && cancelled?.compareAndSet(false, true) == true) {
                    cancellations.execute {
                        // Cancellation may arrive just before the library registers its process.
                        for (attempt in 0 until 40) {
                            if (searches[processId] !== cancelled) break
                            if (runCatching { YoutubeDL.getInstance().destroyProcessById(processId) }.getOrDefault(false)) break
                            Thread.sleep(25)
                        }
                    }
                }
                result.success(null)
                return@setMethodCallHandler
            }
            val cancelled = if (call.method == "run" && processId != null) AtomicBoolean(false) else null
            if (processId != null && cancelled != null) searches[processId] = cancelled
            pool.execute {
                try {
                    if (cancelled?.get() == true) throw YoutubeDL.CanceledException()
                    init(this)
                    val ytdl = YoutubeDL.getInstance()
                    val value: Any? = when (call.method) {
                        "init" -> binaryLock.read {
                            ytdl.versionName(applicationContext) ?: ytdl.version(applicationContext)
                        }
                        "update" -> binaryLock.write {
                            ytdl.updateYoutubeDL(applicationContext, YoutubeDL.UpdateChannel.STABLE)
                            ytdl.versionName(applicationContext) ?: ytdl.version(applicationContext)
                        }
                        "run" -> binaryLock.read {
                            val args = call.argument<List<String>>("args") ?: emptyList()
                            val request = YoutubeDLRequest(emptyList<String>()).addCommands(args)
                            request.addOption("--cache-dir", cacheDir.resolve("yt-dlp").absolutePath)
                            if (cancelled?.get() == true) throw YoutubeDL.CanceledException()
                            ytdl.execute(request, processId = processId, redirectErrorStream = false).out
                        }
                        else -> null
                    }
                    main.post {
                        if (call.method in listOf("init", "update", "run")) result.success(value) else result.notImplemented()
                    }
                } catch (e: Throwable) {
                    main.post { result.error("ytdlp", "${e.javaClass.simpleName}: ${e.message ?: ""}".trim(), null) }
                } finally {
                    if (processId != null && cancelled != null) searches.remove(processId, cancelled)
                }
            }
        }
    }
}
