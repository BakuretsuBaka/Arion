package io.github.bakuretsubaka.arion

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.KeyEvent
import android.widget.RemoteViews
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.URL
import kotlin.concurrent.thread

/** The home screen widget: cover, title, artist and the three playback buttons. */
class NowPlayingWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        manager.updateAppWidget(ids, views(context))
        // Put on the home screen while Arion runs: the cover is still to be fetched.
        if (live) thread { runCatching { refresh(context.applicationContext) } }
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_KEY) return super.onReceive(context, intent)
        val code = intent.getIntExtra(EXTRA_CODE, 0)
        if (live) {
            // The same way the notification's buttons reach the player.
            context.sendBroadcast(
                Intent(Intent.ACTION_MEDIA_BUTTON)
                    .setClassName(context, "com.ryanheise.audioservice.MediaButtonReceiver")
                    .putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, code)),
            )
        } else {
            // Arion was closed: nothing can play until it is open again.
            runCatching { context.startActivity(open(context).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        }
    }

    companion object {
        private const val ACTION_KEY = "io.github.bakuretsubaka.arion.WIDGET_KEY"
        private const val EXTRA_CODE = "code"
        private const val PREFS = "arion_widget"

        /** True once this run of the app has told the widget what it plays. */
        @Volatile private var live = false
        @Volatile private var playing = false
        private var cover: String? = null
        @Volatile private var art: Pair<String, Bitmap?>? = null

        private fun open(context: Context) = Intent(context, AppActivity::class.java)

        /** Call off the main thread: the cover may have to be downloaded. */
        @Synchronized
        fun show(context: Context, title: String?, artist: String?, playing: Boolean, cover: String?) {
            live = true
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString("title", title).putString("artist", artist).apply()
            this.playing = playing
            this.cover = cover
            refresh(context)
        }

        @Synchronized
        private fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, NowPlayingWidget::class.java))
            if (ids.isEmpty()) return
            if (cover != art?.first) art = cover?.let { it to load(it) }
            manager.updateAppWidget(ids, views(context))
        }

        // Not one that is huge or never ends: the widget waits for it.
        private fun download(cover: String): ByteArray {
            val until = System.nanoTime() + 15_000_000_000L
            val connection = URL(cover).openConnection()
            connection.connectTimeout = 10000
            connection.readTimeout = 5000
            connection.getInputStream().use { input ->
                val out = ByteArrayOutputStream()
                val part = ByteArray(16 * 1024)
                while (true) {
                    val read = input.read(part)
                    if (read < 0) return out.toByteArray()
                    out.write(part, 0, read)
                    if (out.size() > 8 * 1024 * 1024 || System.nanoTime() > until) throw IOException("cover")
                }
            }
        }

        // Small enough to travel to the launcher.
        private fun load(cover: String): Bitmap? = runCatching {
            val bytes = if (cover.startsWith("http")) {
                download(cover)
            } else {
                File(cover).readBytes()
            }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            val options = BitmapFactory.Options().apply {
                inSampleSize = 1
                while (maxOf(bounds.outWidth, bounds.outHeight) / inSampleSize > 384) inSampleSize *= 2
            }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        }.getOrNull()

        private fun views(context: Context): RemoteViews {
            val saved = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val views = RemoteViews(context.packageName, R.layout.now_playing_widget)
            views.setTextViewText(R.id.widget_title, saved.getString("title", null) ?: "Arion")
            views.setTextViewText(R.id.widget_artist, saved.getString("artist", null) ?: "")
            val picture = art?.second
            if (picture != null) views.setImageViewBitmap(R.id.widget_art, picture)
            else views.setImageViewResource(R.id.widget_art, R.mipmap.ic_launcher)
            views.setImageViewResource(R.id.widget_play, if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            views.setOnClickPendingIntent(R.id.widget_root, PendingIntent.getActivity(context, 0, open(context), flags))
            fun button(id: Int, code: Int) {
                val intent = Intent(context, NowPlayingWidget::class.java).setAction(ACTION_KEY).putExtra(EXTRA_CODE, code)
                views.setOnClickPendingIntent(id, PendingIntent.getBroadcast(context, code, intent, flags))
            }
            button(R.id.widget_previous, KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            button(R.id.widget_play, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            button(R.id.widget_next, KeyEvent.KEYCODE_MEDIA_NEXT)
            return views
        }
    }
}
