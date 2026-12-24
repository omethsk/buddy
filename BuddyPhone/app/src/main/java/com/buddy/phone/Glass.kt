package com.buddy.phone

import android.content.Context
import android.graphics.*
import android.graphics.drawable.GradientDrawable
import android.view.View
import android.widget.ImageView
import android.widget.TextView

/** The "Glass chat" look: soft colour glows behind frosted, translucent panels. */
object Glass {
    const val BG = 0xFF0B0B0C.toInt()
    const val ICE = 0xFFEDEDED.toInt(); const val VIOLET = 0xFFEDEDED.toInt()
    const val MUTE = 0xFF8E8E93.toInt()
    private var reg: Typeface? = null; private var bold: Typeface? = null
    fun font(c: Context, b: Boolean = false): Typeface {
        if (reg == null) {
            reg = runCatching { Typeface.createFromAsset(c.assets, "Inter-400.ttf") }.getOrDefault(Typeface.DEFAULT)
            bold = runCatching { Typeface.createFromAsset(c.assets, "Inter-600.ttf") }.getOrDefault(Typeface.DEFAULT_BOLD)
        }
        return if (b) bold!! else reg!!
    }

    /** Frosted panel. `strong` is the lighter one used for your own messages. */
    fun panel(c: Context, radius: Int, strong: Boolean = false, radii: FloatArray? = null) = GradientDrawable().apply {
        setColor(if (strong) 0xFF1C1C1F.toInt() else 0xFF151517.toInt())
        setStroke(Ui.dp(c, 1), 0xFF26262A.toInt())
        if (radii != null) cornerRadii = radii else cornerRadius = Ui.dp(c, radius).toFloat()
    }

    /** Your own messages: a solid blue-to-violet bubble. */
    fun mine(radii: FloatArray) = GradientDrawable().apply { setColor(0xFF26262A.toInt()); cornerRadii = radii }

    fun gradient(c: Context, radius: Int) = GradientDrawable().apply { setColor(0xFFF2F2F2.toInt())
        cornerRadius = Ui.dp(c, radius).toFloat()
    }

    fun text(c: Context, s: String, size: Float, color: Int = Color.WHITE, b: Boolean = false) = TextView(c).apply {
        text = s; textSize = size; setTextColor(color); typeface = font(c, b); setLineSpacing(0f, 1.2f); if (size >= 20f) letterSpacing = -0.02f
    }

    fun icon(c: Context, res: Int, color: Int = Color.WHITE, size: Int = 20) = ImageView(c).apply {
        setImageResource(res); setColorFilter(color)
        layoutParams = android.widget.LinearLayout.LayoutParams(Ui.dp(c, size), Ui.dp(c, size))
    }

    /** Round glass button holding an icon. */
    fun roundButton(c: Context, res: Int, filled: Boolean, sizeDp: Int, onTap: () -> Unit) = android.widget.FrameLayout(c).apply {
        background = if (filled) gradient(c, sizeDp / 2) else panel(c, sizeDp / 2)
        addView(icon(c, res, if (filled) BG else Color.WHITE, 20).apply {
            layoutParams = android.widget.FrameLayout.LayoutParams(Ui.dp(c, 20), Ui.dp(c, 20), android.view.Gravity.CENTER)
        })
        isClickable = true; setOnClickListener { onTap() }
    }

    /** Buddy's glowing orb. */
    fun orb(c: Context, sizeDp: Int) = android.widget.FrameLayout(c).apply {
        background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL; setColor(0xFFF2F2F2.toInt())
        }
        addView(text(c, "B", sizeDp * 0.42f, BG, true).apply {
            gravity = android.view.Gravity.CENTER
            layoutParams = android.widget.FrameLayout.LayoutParams(-1, -1)
        })
    }
}

/** The blurred blue / violet / cyan glows behind everything. */
class GlassBackdrop(c: Context) : View(c) {
    private val p = Paint(Paint.ANTI_ALIAS_FLAG)
    override fun onDraw(cv: Canvas) {
        cv.drawColor(Glass.BG)
        val w = width.toFloat(); val h = height.toFloat()

    }
    private fun blob(cv: Canvas, x: Float, y: Float, r: Float, col: Int) {
        p.shader = RadialGradient(x, y, r, intArrayOf(col and 0x00FFFFFF or (0x55 shl 24), col and 0x00FFFFFF or (0x1C shl 24), 0), floatArrayOf(0f, 0.45f, 1f), Shader.TileMode.CLAMP)
        cv.drawCircle(x, y, r, p)
    }
}
