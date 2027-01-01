package io.github.bakuretsubaka.arion

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle

/**
 * "Share → Arion" in another app: takes the web link out of the shared text,
 * which often has words around it, and hands it to the app the way a link is
 * opened, or the code out of a Jam invite. Shows nothing itself.
 */
class ShareActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val text = intent?.getCharSequenceExtra(Intent.EXTRA_TEXT) ?: ""
        // Without a link Arion opens all the same, and says it can't use it.
        val link = webLink.find(text)?.value?.trimEnd('.', ',', ';', ':', '!', '?', ')', ']', '"', '\'', '»', '”')
        val open = Uri.Builder().scheme("arion").authority("open")
        if (link != null) open.appendQueryParameter("link", link)
        else jamCode.find(text)?.let { open.appendQueryParameter("jam", it.value) }
        startActivity(
            Intent(Intent.ACTION_VIEW, open.build(), this, AppActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        finish()
    }

    private companion object {
        val webLink = Regex("https?://[^\\s<>\"]+", RegexOption.IGNORE_CASE)
        val jamCode = Regex("\\b[0-9A-Za-z]{4}-[0-9A-Za-z]{4}-[0-9A-Za-z]{4}-[0-9A-Za-z]\\b")
    }
}
