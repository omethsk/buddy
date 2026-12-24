package com.buddy.phone

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/** Gets new versions of this app from your Mac and installs them with one tap. */
object Updater {
    data class Update(val code: Long, val name: String)

    fun installedCode(c: Context): Long {
        val i = c.packageManager.getPackageInfo(c.packageName, 0)
        return if (Build.VERSION.SDK_INT >= 28) i.longVersionCode else @Suppress("DEPRECATION") i.versionCode.toLong()
    }

    private fun open(api: Api, path: String, timeout: Int) = (URL(api.base() + path).openConnection() as HttpURLConnection).apply {
        connectTimeout = 8000; readTimeout = timeout; setRequestProperty("Authorization", "Bearer ${api.token}")
    }

    /** A newer build on the Mac, or null. Network call: run off the main thread. */
    fun check(c: Context, api: Api): Update? = runCatching {
        val j = JSONObject(open(api, "/update", 10000).inputStream.bufferedReader().readText())
        val code = j.optLong("versionCode", 0)
        if (code > installedCode(c)) Update(code, j.optString("versionName", "")) else null
    }.getOrNull()

    /** Downloads and hands it to Android's installer (you tap Install). Network call: run off the main thread. */
    fun install(a: Activity, api: Api) {
        if (Build.VERSION.SDK_INT >= 26 && !a.packageManager.canRequestPackageInstalls()) {
            a.runOnUiThread { a.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${a.packageName}"))) }
            throw Api.Failure("Allow Buddy to install updates, then tap Install again")
        }
        val pi = a.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(a.packageName)
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = pi.createSession(params)
        pi.openSession(id).use { s ->
            val conn = open(api, "/apk", 120000)
            if (conn.responseCode != 200) throw Api.Failure("The Mac has no app build")
            conn.inputStream.use { input -> s.openWrite("buddy.apk", 0, -1).use { out -> input.copyTo(out); s.fsync(out) } }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val done = PendingIntent.getBroadcast(a, id, Intent(a, InstallReceiver::class.java), flags)
            s.commit(done.intentSender)
        }
    }
}

/** Android asks for a tap on "Install"; this opens that screen. */
class InstallReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) {
        when (i.getIntExtra(PackageInstaller.EXTRA_STATUS, -999)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION") val confirm = i.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) ?: return
                c.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            PackageInstaller.STATUS_SUCCESS -> Unit
            else -> android.widget.Toast.makeText(c, "Update didn't install: ${i.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "unknown error"}", android.widget.Toast.LENGTH_LONG).show()
        }
    }
}
