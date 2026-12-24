package com.buddy.phone

import android.app.Activity
import android.app.NotificationManager
import android.os.Bundle
import android.view.Gravity
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Toast
import kotlin.concurrent.thread

/** The "incoming call" screen: answer and Buddy reads out what it did, or asks its question. */
class CallActivity : Activity() {
    private var speaker: Speaker? = null

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.statusBarColor = Ui.NAVY
        val text = intent.getStringExtra("text") ?: ""
        val choices = intent.getStringArrayExtra("choices")?.toList() ?: emptyList()
        val p = Ui.dp(this, 24)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL; setPadding(p, p * 3, p, p); setBackgroundColor(Ui.NAVY) }
        root.addView(Ui.text(this, "Buddy", 34f).apply { gravity = Gravity.CENTER })
        root.addView(Ui.text(this, if (choices.isEmpty()) "is calling about your job" else "needs an answer", 16f, 0xFFB4BAC6.toInt()).apply { gravity = Gravity.CENTER })
        val body = Ui.text(this, "", 18f).apply { setPadding(0, p, 0, p) }
        root.addView(ScrollView(this).apply { addView(body) }, LinearLayout.LayoutParams(-1, 0, 1f))

        val actions = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val buttons = LinearLayout(this).apply { gravity = Gravity.CENTER }
        val big = LinearLayout.LayoutParams(0, Ui.dp(this, 64), 1f).apply { setMargins(p / 3, 0, p / 3, 0) }
        buttons.addView(Ui.button(this, "Decline", Ui.RED) { finish() }, big)
        buttons.addView(Ui.button(this, "Answer", Ui.GREEN) {
            stopRinging()
            body.text = text
            buttons.removeAllViews()
            buttons.addView(Ui.button(this, "Hang up", Ui.RED) { finish() }, big)
            buttons.addView(Ui.button(this, "Open chat", Ui.BLUE) { startActivity(android.content.Intent(this, MainActivity::class.java)); finish() }, big)
            for (c in choices) actions.addView(Ui.button(this, c, Ui.BLUE) { reply(c) },
                LinearLayout.LayoutParams(-1, Ui.dp(this, 52)).apply { bottomMargin = p / 3 })
            val fileId = intent.getStringExtra("fileId"); val fileName = intent.getStringExtra("fileName")
            if (fileId != null && fileName != null) actions.addView(Ui.button(this, "⬇  Save $fileName", Ui.GREEN) { Ui.download(this, fileId, fileName) },
                LinearLayout.LayoutParams(-1, Ui.dp(this, 52)).apply { bottomMargin = p / 3 })
            val spoken = text + if (choices.isNotEmpty()) ". Your options are: " + choices.joinToString(", ") else ""
            speak(spoken)
        }, big)
        root.addView(actions)
        root.addView(buttons)
        setContentView(root); Ui.fit(root); Ui.fit(root)
    }

    private var player: android.media.MediaPlayer? = null

    /** The Mac's natural voice when it's available, otherwise the phone's own voice. */
    private fun speak(spoken: String) {
        val api = Api(this)
        thread {
            val wav = if (api.macVoice) runCatching { api.speech(spoken) }.getOrNull() else null
            runOnUiThread {
                if (wav != null) {
                    val f = java.io.File(cacheDir, "buddy.wav").apply { writeBytes(wav) }
                    player = android.media.MediaPlayer().apply { setDataSource(f.path); prepare(); start() }
                } else speaker = Speaker(this) { it.say(spoken) }
            }
        }
    }

    private fun stopRinging() = getSystemService(NotificationManager::class.java).cancel(7)

    private fun reply(choice: String) {
        speaker?.stop(); player?.stop()
        thread {
            val ok = runCatching { Api(this).ask(choice) }.isSuccess
            runOnUiThread { Toast.makeText(this, if (ok) "Sent “$choice”. Buddy will call back." else "Couldn't reach the Mac", Toast.LENGTH_SHORT).show(); finish() }
        }
    }

    override fun onDestroy() { stopRinging(); speaker?.shutdown(); player?.release(); player?.release(); super.onDestroy() }
}
