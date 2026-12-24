package com.buddy.phone

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.NotificationManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.speech.RecognizerIntent
import android.text.InputType
import android.view.Gravity
import android.view.inputmethod.EditorInfo
import android.widget.*
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var api: Api
    private lateinit var list: LinearLayout
    private lateinit var scroll: ScrollView
    private lateinit var input: EditText
    private lateinit var statusLine: TextView
    private var shown = ""
    private var banner: LinearLayout? = null
    private val refresh: () -> Unit = { runOnUiThread { render() } }

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        api = Api(this)
        window.statusBarColor = Glass.BG
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
        if (api.paired) { chatScreen(); setupCheck() } else pairScreen()
    }

    private val batteryFree get() = getSystemService(android.os.PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
    private val fullScreenOk get() = Build.VERSION.SDK_INT < 34 || getSystemService(NotificationManager::class.java).canUseFullScreenIntent()

    /** Calls only arrive with the screen off if Android lets Buddy run in the background and show full-screen. Asks once per missing piece. */
    private fun setupCheck() {
        val prefs = getSharedPreferences("buddy", MODE_PRIVATE)
        if (!batteryFree && !prefs.getBoolean("askedBattery", false)) {
            prefs.edit().putBoolean("askedBattery", true).apply()
            AlertDialog.Builder(this).setTitle("Let Buddy reach you")
                .setMessage("So Buddy can call you while your phone is locked, allow it to run in the background. It only checks your own Mac every few seconds.")
                .setPositiveButton("Allow") { _, _ -> askBattery() }.setNegativeButton("Later", null).show()
        } else if (!fullScreenOk && !prefs.getBoolean("askedFull", false)) {
            prefs.edit().putBoolean("askedFull", true).apply()
            AlertDialog.Builder(this).setTitle("Ring like a real call")
                .setMessage("Turn on \"full-screen notifications\" for Buddy so its calls light up your screen.")
                .setPositiveButton("Open setting") { _, _ -> askFullScreen() }.setNegativeButton("Later", null).show()
        }
    }

    private fun askBattery() = runCatching {
        startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
    }.onFailure { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) }

    private fun askFullScreen() {
        if (Build.VERSION.SDK_INT >= 34) startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName")))
        else Toast.makeText(this, "Already allowed on this Android version", Toast.LENGTH_SHORT).show()
    }

    override fun onResume() {
        super.onResume(); BuddyService.appVisible = true
        synchronized(BuddyService.listeners) { BuddyService.listeners.add(refresh) }
        getSystemService(NotificationManager::class.java).cancel(7)
        if (api.paired) thread { Updater.check(this, api)?.let { u -> runOnUiThread { showUpdate(u) } } }
    }

    /** "Update ready · v1.4  [Install]" under the header. */
    private fun showUpdate(u: Updater.Update) {
        val b = banner ?: return
        b.removeAllViews()
        b.addView(Glass.text(this, "Update ready" + if (u.name.isEmpty()) "" else " · v${u.name}", 15f, b = true), LinearLayout.LayoutParams(0, -2, 1f))
        val btn = Glass.text(this, "Install", 14f, Glass.BG, b = true).apply {
            gravity = Gravity.CENTER; background = Glass.gradient(this@MainActivity, 18); setPadding(Ui.dp(this@MainActivity, 18), 0, Ui.dp(this@MainActivity, 18), 0)
        }
        btn.setOnClickListener {
            btn.text = "Getting it…"
            thread {
                try { Updater.install(this, api) }
                catch (e: Exception) { runOnUiThread { Toast.makeText(this, e.message ?: "Couldn't get the update", Toast.LENGTH_LONG).show() } }
                runOnUiThread { btn.text = "Install" }
            }
        }
        b.addView(btn, LinearLayout.LayoutParams(-2, Ui.dp(this, 38)))
        b.visibility = android.view.View.VISIBLE
    }
    override fun onPause() {
        super.onPause(); BuddyService.appVisible = false
        synchronized(BuddyService.listeners) { BuddyService.listeners.remove(refresh) }
    }

    // ---- Pairing

    /** Root with the glass glows behind it. */
    private fun glassRoot(content: android.view.View): FrameLayout = FrameLayout(this).apply {
        addView(GlassBackdrop(this@MainActivity), FrameLayout.LayoutParams(-1, -1))
        addView(content, FrameLayout.LayoutParams(-1, -1))
    }

    private fun pairScreen() {
        val p = Ui.dp(this, 24)
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(p, p * 3, p, p) }
        col.addView(Glass.orb(this, 64), LinearLayout.LayoutParams(Ui.dp(this, 64), Ui.dp(this, 64)))
        col.addView(Glass.text(this, "Connect to Buddy", 30f, b = true).apply { setPadding(0, p, 0, 0) })
        col.addView(Glass.text(this, "On your Mac, click the gear on the desktop planner → Phone. Type the address and the 6-digit code it shows.",
            15f, Glass.MUTE).apply { setPadding(0, p / 3, 0, p) })
        val addr = field("Mac address, e.g. 192.168.1.250").apply { setText(api.address) }
        val code = field("6-digit code").apply { inputType = InputType.TYPE_CLASS_NUMBER }
        col.addView(addr); col.addView(code)
        val err = Glass.text(this, "", 14f, 0xFFFCA5A5.toInt()).apply { setPadding(0, p / 2, 0, 0) }
        col.addView(err)
        val pair = Glass.text(this, "Pair", 17f, Glass.BG, b = true).apply {
            gravity = Gravity.CENTER; background = Glass.gradient(this@MainActivity, 28); isClickable = true
            setOnClickListener {
                err.text = "Connecting…"
                thread {
                    try { api.pair(addr.text.toString(), code.text.toString()); runOnUiThread { BuddyService.start(this@MainActivity); chatScreen(); setupCheck() } }
                    catch (e: Exception) { runOnUiThread { err.text = "Couldn't pair: ${e.message ?: "no answer from the Mac"}" } }
                }
            }
        }
        col.addView(pair, LinearLayout.LayoutParams(-1, Ui.dp(this, 56)).apply { topMargin = p })
        val root = glassRoot(col)
        setContentView(root); Ui.fit(col)
    }

    private fun field(hint: String) = EditText(this).apply {
        this.hint = hint; setHintTextColor(Glass.MUTE); setTextColor(0xFFFFFFFF.toInt()); textSize = 17f; typeface = Glass.font(this@MainActivity)
        background = Glass.panel(this@MainActivity, 20)
        val p = Ui.dp(this@MainActivity, 16); setPadding(p, p, p, p)
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = Ui.dp(this@MainActivity, 10) }
    }

    // ---- Chat

    private fun chatScreen() {
        BuddyService.start(this)
        val p = Ui.dp(this, 16)
        val col = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(p, p, p, p / 2) }

        val bar = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL; setPadding(Ui.dp(this@MainActivity, 4), Ui.dp(this@MainActivity, 4), 0, p * 3 / 4)
        }
        bar.addView(Glass.orb(this, 40), LinearLayout.LayoutParams(Ui.dp(this, 40), Ui.dp(this, 40)))
        val titles = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(p * 3 / 4, 0, 0, 0) }
        titles.addView(Glass.text(this, "Buddy", 18f, b = true))
        statusLine = Glass.text(this, "Connecting…", 12.5f, Glass.MUTE).apply { maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.END }
        titles.addView(statusLine)
        bar.addView(titles, LinearLayout.LayoutParams(0, -2, 1f))
        bar.addView(Glass.roundButton(this, R.drawable.ic_tune, false, 40) { settings() }, LinearLayout.LayoutParams(Ui.dp(this, 40), Ui.dp(this, 40)))
        col.addView(bar)
        col.addView(android.view.View(this).apply { setBackgroundColor(0x14FFFFFF) }, LinearLayout.LayoutParams(-1, 1))
        banner = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL; visibility = android.view.View.GONE
            background = Glass.panel(this@MainActivity, 22, strong = true); setPadding(p, p * 3 / 4, p * 3 / 4, p * 3 / 4) }
        col.addView(banner, LinearLayout.LayoutParams(-1, -2).apply { topMargin = Ui.dp(this@MainActivity, 10) })

        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(0, p / 2, 0, p / 2) }
        scroll = ScrollView(this).apply { addView(list); isVerticalScrollBarEnabled = false; overScrollMode = android.view.View.OVER_SCROLL_NEVER }
        col.addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))

        val row = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL; background = Glass.panel(this@MainActivity, 28, strong = true); setPadding(p + 4, Ui.dp(this@MainActivity, 5), Ui.dp(this@MainActivity, 5), Ui.dp(this@MainActivity, 5)) }
        input = EditText(this).apply {
            hint = "Message Buddy"; setHintTextColor(Glass.MUTE); setTextColor(0xFFFFFFFF.toInt()); textSize = 16f; typeface = Glass.font(this@MainActivity)
            background = null; setPadding(0, 0, 0, 0)
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f); imeOptions = EditorInfo.IME_ACTION_SEND
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            maxLines = 4
            setOnEditorActionListener { _, a, _ -> if (a == EditorInfo.IME_ACTION_SEND) { send(text.toString()); true } else false }
        }
        row.addView(input)
        val sq = { LinearLayout.LayoutParams(Ui.dp(this, 42), Ui.dp(this, 42)).apply { leftMargin = Ui.dp(this@MainActivity, 6) } }
        row.addView(Glass.roundButton(this, R.drawable.ic_mic, false, 42) { dictate() }, sq())
        row.addView(Glass.roundButton(this, R.drawable.ic_up, true, 42) { send(input.text.toString()) }, sq())
        col.addView(row)
        window.statusBarColor = 0; window.navigationBarColor = Glass.BG
        setContentView(glassRoot(col)); Ui.fit(col)
        render()
    }

    private fun send(text: String) {
        val t = text.trim(); if (t.isEmpty()) return
        input.setText("")
        thread {
            try { api.ask(t) } catch (e: Exception) {
                runOnUiThread { Toast.makeText(this, e.message ?: "Mac isn't reachable", Toast.LENGTH_LONG).show(); input.setText(t) }
            }
        }
    }

    /** Uses the phone's own speech-to-text; nothing is recorded on the Mac. */
    private fun dictate() {
        val i = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_PROMPT, "Tell Buddy what to do")
        runCatching { startActivityForResult(i, 5) }.onFailure { Toast.makeText(this, "No speech input on this phone", Toast.LENGTH_SHORT).show() }
    }

    override fun onActivityResult(req: Int, res: Int, data: Intent?) {
        super.onActivityResult(req, res, data)
        if (req == 5 && res == RESULT_OK) data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()?.let { send(it) }
    }

    /** Steps Buddy has reported for the job it's working on now, oldest first. */
    private val steps = mutableListOf<String>()

    private fun render() {
        if (!::list.isInitialized) return
        val s = BuddyService.latest
        val (dot, words) = when {
            !BuddyService.online -> 0xFFF87171.toInt() to (if (BuddyService.problem.contains("paired", true)) "Not paired — open settings and pair again" else "Can't reach ${api.macName}")
            s?.busy == true -> 0xFFFBBF24.toInt() to "Working…"
            else -> 0xFF4ADE80.toInt() to "Online · ${api.macName}"
        }
        statusLine.text = android.text.SpannableString("●  $words").apply { setSpan(android.text.style.ForegroundColorSpan(dot), 0, 1, 0) }
        if (s == null) return
        if (s.busy) { if (s.status.isNotEmpty() && steps.lastOrNull() != s.status) steps.add(s.status) } else steps.clear()
        val key = s.turns.joinToString { it.id + it.text.length } + s.busy + steps.joinToString()
        if (key == shown) return
        shown = key
        list.removeAllViews()
        if (s.turns.isEmpty()) list.addView(Glass.text(this, "Try “send me my CV”, “what's on today?”, or “make a poster from the logo on my Desktop”.", 15f, Glass.MUTE).apply { setPadding(8, 48, 8, 0) })
        val lastId = s.turns.lastOrNull()?.id
        for (t in s.turns) list.addView(bubble(t, t.id == lastId && !s.busy))
        if (s.busy) list.addView(progressCard())
        scroll.post { scroll.fullScroll(ScrollView.FOCUS_DOWN) }
    }

    private fun corners(user: Boolean): FloatArray {
        val r = Ui.dp(this, 18).toFloat(); val s = Ui.dp(this, 18).toFloat()
        // top-left, top-right, bottom-right, bottom-left
        return if (user) floatArrayOf(r, r, r, r, s, s, r, r) else floatArrayOf(r, r, r, r, r, r, s, s)
    }

    private fun wrap(box: android.view.View, user: Boolean) = LinearLayout(this).apply {
        val p = Ui.dp(this@MainActivity, 12)
        gravity = if (user) Gravity.END else Gravity.START
        setPadding(if (user) p * 5 else 0, p / 2, if (user) 0 else p, p / 2)
        addView(box)
    }

    /** "On it ✦" with ticked steps, a spinner on the current one and a gradient bar. */
    private fun progressCard(): LinearLayout {
        val p = Ui.dp(this, 16)
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(p, p, p, p); background = Glass.panel(this@MainActivity, 0, radii = corners(false)) }
        box.addView(Glass.text(this, "Working on it", 14f, b = true))
        steps.forEachIndexed { i, st ->
            val current = i == steps.lastIndex
            val row = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL; setPadding(0, Ui.dp(this@MainActivity, 8), 0, 0) }
            if (current) row.addView(ProgressBar(this).apply { isIndeterminate = true; indeterminateTintList = android.content.res.ColorStateList.valueOf(Glass.MUTE) },
                LinearLayout.LayoutParams(Ui.dp(this, 16), Ui.dp(this, 16)))
            else row.addView(Glass.icon(this, R.drawable.ic_check, Glass.MUTE, 16))
            row.addView(Glass.text(this, st, 13.5f, if (current) Glass.MUTE else 0xFFFFFFFF.toInt()).apply { setPadding(Ui.dp(this@MainActivity, 8), 0, 0, 0) })
            box.addView(row)
        }
        val track = FrameLayout(this).apply { background = Ui.round(0x1AFFFFFF, Ui.dp(this@MainActivity, 3).toFloat()) }
        val fill = android.view.View(this).apply { background = Glass.gradient(this@MainActivity, 3) }
        track.addView(fill, FrameLayout.LayoutParams(0, -1))
        box.addView(track, LinearLayout.LayoutParams(Ui.dp(this, 220), Ui.dp(this, 3)).apply { topMargin = Ui.dp(this@MainActivity, 14) })
        // Indeterminate: the bar grows towards (but never reaches) the end as steps come in.
        track.post { fill.layoutParams = fill.layoutParams.apply { width = (track.width * (1 - 1.0 / (steps.size + 1.5))).toInt() }; fill.requestLayout() }
        return wrap(box, false)
    }

    private fun bubble(t: Turn, live: Boolean): LinearLayout {
        val p = Ui.dp(this, 16)
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(p, Ui.dp(this@MainActivity, 10), p, Ui.dp(this@MainActivity, 11))
            if (t.fromUser) background = Glass.mine(corners(true)) else setPadding(Ui.dp(this@MainActivity, 2), Ui.dp(this@MainActivity, 6), 0, Ui.dp(this@MainActivity, 6))
        }
        box.addView(Glass.text(this, t.text, 15f).apply { setTextIsSelectable(true); setLineSpacing(0f, 1.3f) })
        t.note?.let { box.addView(Glass.text(this, it, 12f, Glass.MUTE).apply { setPadding(0, 4, 0, 0) }) }
        t.file?.let { name -> box.addView(fileCard(t.id, name)) }
        if (live && t.choices.isNotEmpty()) {
            val chips = LinearLayout(this).apply { setPadding(0, p * 3 / 4, 0, 0) }
            t.choices.forEachIndexed { i, c -> chips.addView(Glass.text(this, c, 14f, if (i == 0) Glass.BG else 0xFFFFFFFF.toInt(), b = true).apply {
                gravity = Gravity.CENTER; setPadding(p, 0, p, 0)
                background = if (i == 0) Glass.gradient(this@MainActivity, 18) else Glass.panel(this@MainActivity, 18, strong = true)
                isClickable = true; setOnClickListener { send(c) }
            }, LinearLayout.LayoutParams(-2, Ui.dp(this, 36)).apply { rightMargin = p / 2 }) }
            box.addView(chips)
        }
        return wrap(box, t.fromUser)
    }

    private fun fileCard(turnId: String, name: String): LinearLayout {
        val p = Ui.dp(this, 12)
        val card = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL; setPadding(p, p, p, p); background = Glass.panel(this@MainActivity, 18, strong = true)
            isClickable = true; setOnClickListener { Ui.download(this@MainActivity, turnId, name) }
        }
        card.addView(FrameLayout(this).apply {
            background = Ui.round(0xFF2C2C30.toInt(), Ui.dp(this@MainActivity, 10).toFloat())
            addView(Glass.icon(this@MainActivity, R.drawable.ic_file, 0xFFD0D0D4.toInt(), 20).apply { layoutParams = FrameLayout.LayoutParams(Ui.dp(this@MainActivity, 20), Ui.dp(this@MainActivity, 20), Gravity.CENTER) })
        }, LinearLayout.LayoutParams(Ui.dp(this, 44), Ui.dp(this, 44)))
        val ext = name.substringAfterLast('.', "").uppercase()
        card.addView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(p, 0, p, 0)
            addView(Glass.text(this@MainActivity, name, 15f, b = true).apply { maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.MIDDLE })
            addView(Glass.text(this@MainActivity, if (ext.isEmpty()) "Tap to download" else "$ext · tap to download", 12f, Glass.MUTE))
        }, LinearLayout.LayoutParams(0, -2, 1f))
        card.addView(Glass.roundButton(this, R.drawable.ic_down, false, 38) { Ui.download(this, turnId, name) }, LinearLayout.LayoutParams(Ui.dp(this, 38), Ui.dp(this, 38)))
        return card.also { it.layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = p } }
    }

    // ---- Settings

    private fun settings() {
        val speaker = Speaker(this)
        val opts = arrayOf(if (api.macVoice) "Voice: Mac's natural voice (tap to use phone voices)" else "Voice: phone's voice (tap to use the Mac's natural voice)",
            "Choose phone voice", if (api.callsOn) "Turn calls off" else "Turn calls on",
            (if (fullScreenOk) "Full-screen calls: allowed ✓" else "Allow full-screen calls"),
            (if (batteryFree) "Background: allowed ✓" else "Allow Buddy in the background"), "Forget this Mac")
        AlertDialog.Builder(this).setTitle("Settings").setItems(opts) { _, w ->
            when (w) {
                0 -> { api.macVoice = !api.macVoice; speaker.shutdown() }
                1 -> pickVoice(speaker)
                2 -> { api.callsOn = !api.callsOn; speaker.shutdown() }
                3 -> { speaker.shutdown(); askFullScreen() }
                4 -> { speaker.shutdown(); askBattery() }
                5 -> { speaker.shutdown(); api.token = ""; stopService(Intent(this, BuddyService::class.java)); pairScreen() }
            }
        }.show()
    }

    private fun pickVoice(speaker: Speaker) {
        val voices = speaker.voices()
        if (voices.isEmpty()) { Toast.makeText(this, "Voices are still loading, try again", Toast.LENGTH_SHORT).show(); return }
        val names = voices.map { v -> "${v.locale.displayName} · ${v.name.substringAfterLast('#').substringAfter("-x-").take(24)}" + if (v.isNetworkConnectionRequired) " (online)" else "" }
        var pick = voices.indexOfFirst { it.name == api.voice }.coerceAtLeast(0)
        AlertDialog.Builder(this).setTitle("Buddy's voice")
            .setSingleChoiceItems(names.toTypedArray(), pick) { _, w -> pick = w; speaker.applyVoice(voices[w].name); speaker.say("Hi, I'm Buddy. Your file is on its way.") }
            .setPositiveButton("Use this voice") { _, _ -> api.voice = voices[pick].name; speaker.shutdown() }
            .setNeutralButton("Get more voices") { _, _ -> speaker.shutdown(); runCatching { startActivity(Intent("com.android.settings.TTS_SETTINGS")) } }
            .setNegativeButton("Cancel") { _, _ -> speaker.shutdown() }.show()
    }
}
