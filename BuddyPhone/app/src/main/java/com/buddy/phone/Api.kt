package com.buddy.phone

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

data class Turn(val id: String, val fromUser: Boolean, val text: String, val note: String?, val choices: List<String>, val file: String?)
data class State(val busy: Boolean, val status: String, val turns: List<Turn>)

/** Talks to Buddy on your Mac. Saved address + token come from pairing. */
class Api(private val ctx: Context) {
    private val prefs = ctx.getSharedPreferences("buddy", Context.MODE_PRIVATE)
    var address: String get() = prefs.getString("address", "") ?: ""; set(v) = prefs.edit().putString("address", v).apply()
    var token: String get() = prefs.getString("token", "") ?: ""; set(v) = prefs.edit().putString("token", v).apply()
    var macName: String get() = prefs.getString("mac", "your Mac") ?: "your Mac"; set(v) = prefs.edit().putString("mac", v).apply()
    var voice: String get() = prefs.getString("voice", "") ?: ""; set(v) = prefs.edit().putString("voice", v).apply()
    var callsOn: Boolean get() = prefs.getBoolean("calls", true); set(v) = prefs.edit().putBoolean("calls", v).apply()
    /** Set when you send a job from the phone, so Buddy's answer rings you. */
    var waitingSince: String get() = prefs.getString("waiting", "") ?: ""; set(v) = prefs.edit().putString("waiting", v).apply()
    val paired get() = address.isNotEmpty() && token.isNotEmpty()

    fun base(): String {
        val a = address.trim().removePrefix("http://").removeSuffix("/")
        return "http://" + if (a.contains(":")) a else "$a:8787"
    }

    class Failure(msg: String) : java.io.IOException(msg)

    /** If the saved address stops answering, look for the Mac on the Wi-Fi and try once more. */
    private fun call(method: String, path: String, body: JSONObject? = null, timeout: Int = 15000): String =
        try { rawCall(method, path, body, timeout) } catch (e: java.io.IOException) {
            if (e is Failure) throw e
            val found = Finder.find(ctx) ?: throw e
            if (found == address) throw e
            val old = address
            address = found
            try { rawCall(method, path, body, timeout) } catch (e2: java.io.IOException) {
                if (e2 !is Failure) address = old   // the found address didn't work either: keep the saved one
                throw e2
            }
        }

    private fun rawCall(method: String, path: String, body: JSONObject?, timeout: Int): String {
        val c = URL(base() + path).openConnection() as HttpURLConnection
        c.requestMethod = method; c.connectTimeout = 8000; c.readTimeout = timeout
        if (token.isNotEmpty()) c.setRequestProperty("Authorization", "Bearer $token")
        if (body != null) {
            c.doOutput = true; c.setRequestProperty("Content-Type", "application/json")
            c.outputStream.use { it.write(body.toString().toByteArray()) }
        }
        val code = c.responseCode
        val text = (if (code < 400) c.inputStream else c.errorStream)?.bufferedReader()?.readText() ?: ""
        if (code >= 400) throw Failure(runCatching { JSONObject(text).getString("error") }.getOrDefault("Error $code"))
        return text
    }

    fun pair(addr: String, code: String) {
        address = addr; token = ""
        val r = JSONObject(call("POST", "/pair", JSONObject().put("code", code.trim()).put("name", android.os.Build.MODEL)))
        token = r.getString("token"); macName = r.optString("mac", "your Mac")
    }

    fun state(): State {
        val j = JSONObject(call("GET", "/state"))
        val arr = j.getJSONArray("turns")
        val turns = (0 until arr.length()).map { i ->
            val t = arr.getJSONObject(i)
            Turn(t.getString("id"), t.getBoolean("fromUser"), t.getString("text"), t.optString("note").ifEmpty { null },
                strings(t.optJSONArray("choices")), t.optString("file").ifEmpty { null })
        }
        return State(j.getBoolean("busy"), j.optString("status"), turns)
    }

    fun ask(text: String) { call("POST", "/ask", JSONObject().put("text", text)); waitingSince = text }

    /** The Mac's natural (Kokoro) voice reading [text], as WAV bytes. */
    fun speech(text: String): ByteArray {
        val c = URL(base() + "/tts").openConnection() as HttpURLConnection
        c.requestMethod = "POST"; c.connectTimeout = 8000; c.readTimeout = 40000; c.doOutput = true
        c.setRequestProperty("Authorization", "Bearer $token"); c.setRequestProperty("Content-Type", "application/json")
        c.outputStream.use { it.write(JSONObject().put("text", text).toString().toByteArray()) }
        if (c.responseCode != 200) throw Failure("No Mac voice")
        return c.inputStream.use { it.readBytes() }
    }
    var macVoice: Boolean get() = prefs.getBoolean("macVoice", true); set(v) = prefs.edit().putBoolean("macVoice", v).apply()

    fun fileUrl(turnId: String) = base() + "/file?id=$turnId"

    private fun strings(a: JSONArray?) = if (a == null) emptyList() else (0 until a.length()).map { a.getString(it) }
}
