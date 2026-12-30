package io.github.bakuretsubaka.arion

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.MediaRouter
import android.media.MediaRouter2
import android.os.Build
import android.provider.Settings
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.provider.OpenableColumns
import java.io.File
import android.os.Looper
import android.provider.DocumentsContract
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
class AppActivity : AudioServiceActivity() {
    private val searchProcessId = Regex("99[0-9]{18}")
    private val main = Handler(Looper.getMainLooper())

    /** The launcher icon chosen in settings, switched to when the app is left. */
    private var wantedIcon: String? = null

    companion object {
        // Red keeps the name the activity used to have, so home screen icons
        // made before there were colours stay.
        private val icons = mapOf("red" to "MainActivity") +
            listOf("Orange", "Gold", "Yellow", "Lime", "Green", "Cyan", "Blue", "Indigo", "Violet", "Pink", "White").associate { it.lowercase() to "Icon$it" }

        // One set of threads for the whole app. The audio service keeps the
        // process alive when Android recreates the activity, so threads made
        // per activity would pile up and never stop.
        private val pool = Executors.newFixedThreadPool(4)
        private val cancellations = Executors.newSingleThreadExecutor()
        private val widgetUpdates = Executors.newSingleThreadExecutor()
        private val searches = ConcurrentHashMap<String, AtomicBoolean>()
        @Volatile private var initialized = false
        // The library removes the old yt-dlp file before installing an update.
        // Regular requests can run together, but never during replacement.
        private val binaryLock = ReentrantReadWriteLock(true)

        private const val SAVE_REQUEST = 7311

        @Synchronized
        private fun init(activity: FlutterActivity) {
            if (!initialized) {
                YoutubeDL.getInstance().init(activity.applicationContext)
                initialized = true
            }
        }
    }

    // Not at once: switching the icon the app was opened from can close it.
    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) wantedIcon?.let(::showIcon)
    }

    private fun showIcon(color: String) {
        val wanted = icons[color] ?: return
        val space = AppActivity::class.java.name.substringBeforeLast('.')
        fun enable(name: String, on: Boolean) {
            val component = ComponentName(packageName, "$space.$name")
            val state = packageManager.getComponentEnabledSetting(component)
            val isOn = state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
                (state == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT && name == icons["red"])
            if (isOn == on) return
            packageManager.setComponentEnabledSetting(
                component,
                if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
        // The new one first, so there is never a moment without an icon.
        enable(wanted, true)
        icons.values.filter { it != wanted }.forEach { enable(it, false) }
    }

    // Android has no one way to open its output picker, so the newest that
    // works is used, and Bluetooth settings when none does.
    private fun showOutputs(): Boolean {
        if (Build.VERSION.SDK_INT >= 34 &&
            runCatching { MediaRouter2.getInstance(this).showSystemOutputSwitcher() }.getOrDefault(false)
        ) return true
        if (Build.VERSION.SDK_INT in 31..33) {
            val sent = runCatching {
                sendBroadcast(
                    Intent("com.android.systemui.action.LAUNCH_MEDIA_OUTPUT_DIALOG")
                        .setPackage("com.android.systemui")
                        .putExtra("package_name", packageName),
                )
            }
            if (sent.isSuccess) return true
        }
        val panel = Intent("com.android.settings.panel.action.MEDIA_OUTPUT")
            .putExtra("com.android.settings.panel.extra.PACKAGE_NAME", packageName)
        return listOf(panel, Intent(Settings.ACTION_BLUETOOTH_SETTINGS)).any {
            runCatching { startActivity(it) }.isSuccess
        }
    }

    private val audio get() = applicationContext.getSystemService(AudioManager::class.java)
    private var outputWatcher: AudioDeviceCallback? = null

    private fun watchOutputs(changed: () -> Unit) {
        stopWatchingOutputs()
        val watcher = object : AudioDeviceCallback() {
            // The sound moves a moment after the device comes or goes.
            private val later = Runnable { if (outputWatcher === this) changed() }

            private fun soon() {
                main.removeCallbacks(later)
                changed()
                main.postDelayed(later, 1000)
            }

            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = soon()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = soon()
        }
        outputWatcher = watcher
        audio.registerAudioDeviceCallback(watcher, main)
    }

    private fun stopWatchingOutputs() {
        outputWatcher?.let(audio::unregisterAudioDeviceCallback)
        outputWatcher = null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        stopWatchingOutputs()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    // What the sound goes to, null for the phone's own speaker.
    private fun currentOutput(): Map<String, String>? = runCatching {
        if (Build.VERSION.SDK_INT >= 33) {
            val music = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            return@runCatching audio.getAudioDevicesForAttributes(music).firstNotNullOfOrNull(::describe)
        }
        val route = applicationContext.getSystemService(MediaRouter::class.java).getSelectedRoute(MediaRouter.ROUTE_TYPE_LIVE_AUDIO)
        if (route?.deviceType == MediaRouter.RouteInfo.DEVICE_TYPE_BLUETOOTH) {
            return@runCatching mapOf("kind" to "bluetooth", "name" to route.name.toString())
        }
        // Bluetooth ones are listed too when the sound doesn't go there.
        audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstNotNullOfOrNull { d -> describe(d)?.takeIf { it["kind"] != "bluetooth" } }
    }.getOrNull()

    private fun describe(device: AudioDeviceInfo): Map<String, String>? {
        val kind = when (device.type) {
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_HEARING_AID,
            AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER, AudioDeviceInfo.TYPE_BLE_BROADCAST -> "bluetooth"
            AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET, AudioDeviceInfo.TYPE_USB_DEVICE -> "wired"
            else -> return null
        }
        // Android gives the phone's own name for what has none.
        val name = device.productName.toString().takeIf { it != Build.MODEL }.orEmpty()
        return mapOf("kind" to kind, "name" to name)
    }

    private var pendingSave: Pair<String, MethodChannel.Result>? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != SAVE_REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val (path, result) = pendingSave ?: return
        pendingSave = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return
        }
        pool.execute {
            // What a file you chose to replace held, put back if the copy fails.
            var before: File? = null
            var opened = false
            try {
                // The new audio first: without it the chosen file isn't touched.
                File(path).inputStream().use { input ->
                    before = keepContent(uri)
                    contentResolver.openOutputStream(uri, "wt")!!.use { output ->
                        opened = true
                        input.copyTo(output)
                    }
                }
                before?.delete()
                main.post { result.success(true) }
            } catch (e: Exception) {
                val kept = before
                if (kept != null) {
                    // Kept on until it is back in place.
                    runCatching {
                        contentResolver.openOutputStream(uri, "wt")!!.use { output -> kept.inputStream().use { it.copyTo(output) } }
                        kept.delete()
                    }
                } else if (opened || runCatching { contentResolver.openInputStream(uri)!!.use { it.read() } == -1 }.getOrDefault(false)) {
                    // Only the file the dialog made just now, or what is left of ours.
                    runCatching { DocumentsContract.deleteDocument(contentResolver, uri) }
                }
                main.post { result.error("save", e.message, null) }
            }
        }
    }

    // A copy of what is at [uri] already, or null when it is new or empty.
    private fun keepContent(uri: Uri): File? {
        val copy = File(cacheDir, "save-before")
        val length = contentResolver.openInputStream(uri)?.use { input -> copy.outputStream().use { input.copyTo(it) } }
        if (length != null && length > 0) return copy
        copy.delete()
        return null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/icon").setMethodCallHandler { call, result ->
            val color = call.argument<String>("color")
            if (call.method != "set" || color !in icons) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            wantedIcon = color
            result.success(null)
        }
        // What the home screen widget shows.
        val appContext = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/widget").setMethodCallHandler { call, result ->
            if (call.method != "update") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val title = call.argument<String>("title")
            val artist = call.argument<String>("artist")
            val playing = call.argument<Boolean>("playing") == true
            val cover = call.argument<String>("art")
            // One thread, so an older song never draws over a newer one.
            widgetUpdates.execute { runCatching { NowPlayingWidget.show(appContext, title, artist, playing, cover) } }
            result.success(null)
        }
        // The player's devices button.
        val outputs = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/output")
        outputs.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> result.success(showOutputs())
                "current" -> result.success(currentOutput())
                else -> result.notImplemented()
            }
        }
        watchOutputs { outputs.invokeMethod("changed", currentOutput()) }
        // "Save file as": the file is copied a piece at a time to the place chosen.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "arion/save").setMethodCallHandler { call, result ->
            val path = call.argument<String>("path")
            val name = call.argument<String>("name")
            if (call.method != "save" || path == null || name == null) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingSave != null) {
                result.error("save", "A save dialog is already open", null)
                return@setMethodCallHandler
            }
            pendingSave = path to result
            try {
                startActivityForResult(
                    Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/octet-stream")
                        .putExtra(Intent.EXTRA_TITLE, name),
                    SAVE_REQUEST,
                )
            } catch (e: Exception) {
                pendingSave = null
                result.error("save", e.message, null)
            }
        }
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
