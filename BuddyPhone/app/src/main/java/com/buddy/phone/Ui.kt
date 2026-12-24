package com.buddy.phone

import android.app.Activity
import android.app.DownloadManager
import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Environment
import android.util.TypedValue
import android.view.View
import android.widget.Button
import android.widget.TextView
import android.widget.Toast

object Ui {
    /** Keeps a screen clear of the status bar, navigation bar and keyboard (Android 15 draws apps edge to edge). */
    fun fit(v: View) {
        val l = v.paddingLeft; val t = v.paddingTop; val r = v.paddingRight; val b = v.paddingBottom
        v.setOnApplyWindowInsetsListener { view, ins ->
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                val bars = ins.getInsets(android.view.WindowInsets.Type.systemBars())
                val ime = ins.getInsets(android.view.WindowInsets.Type.ime())
                view.setPadding(l + bars.left, t + bars.top, r + bars.right, b + maxOf(bars.bottom, ime.bottom))
            } else @Suppress("DEPRECATION") view.setPadding(l, t + ins.systemWindowInsetTop, r, b + ins.systemWindowInsetBottom)
            ins
        }
        v.requestApplyInsets()
    }

    const val NAVY = 0xFF111214.toInt(); const val BLUE = 0xFFC9D3DC.toInt(); const val BG = 0xFF0B0C0E.toInt()
    const val CARD = 0xFF17191C.toInt(); const val GREEN = 0xFF5E8F6A.toInt(); const val RED = 0xFFA65A55.toInt()
    fun dp(c: Context, v: Int) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), c.resources.displayMetrics).toInt()
    fun round(color: Int, r: Float) = GradientDrawable().apply { setColor(color); cornerRadius = r }
    fun text(c: Context, s: String, size: Float = 16f, color: Int = Color.WHITE) =
        TextView(c).apply { text = s; textSize = size; setTextColor(color) }
    fun button(c: Context, s: String, color: Int = BLUE, onTap: () -> Unit) = Button(c).apply {
        text = s; isAllCaps = false; setTextColor(if (color == BLUE) BG else Color.WHITE); background = round(color, dp(c, 20).toFloat())
        setPadding(dp(c, 16), 0, dp(c, 16), 0); setOnClickListener { onTap() }
    }
    fun gone(v: View, hide: Boolean) { v.visibility = if (hide) View.GONE else View.VISIBLE }

    /** Saves a file Buddy sent into Downloads/Buddy. */
    fun download(a: Activity, turnId: String, name: String) {
        val api = Api(a)
        val r = DownloadManager.Request(Uri.parse(api.fileUrl(turnId)))
            .addRequestHeader("Authorization", "Bearer ${api.token}")
            .setTitle(name).setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, "Buddy/$name")
        a.getSystemService(DownloadManager::class.java).enqueue(r)
        Toast.makeText(a, "Downloading $name to Downloads/Buddy", Toast.LENGTH_SHORT).show()
    }
}
