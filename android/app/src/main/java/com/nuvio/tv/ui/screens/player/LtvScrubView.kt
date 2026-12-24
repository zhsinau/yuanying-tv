package com.nuvio.tv.ui.screens.player

import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import android.graphics.Typeface
import android.view.View

/** The time bar while moving through a film: the target in large digits above it, the length of the film at its end. */
internal class LtvScrubView(context: Context) : View(context) {
    private val dp = resources.displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val big = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFFFFFFFF.toInt(); textSize = 44 * dp; textAlign = Paint.Align.CENTER
        // Digits of one width, so the time does not tremble while it runs.
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL); fontFeatureSettings = "tnum"
    }
    private val small = Paint(big).apply { textSize = 16 * dp; textAlign = Paint.Align.RIGHT; color = 0xCCFFFFFF.toInt() }
    private var target = 0L
    private var origin = 0L
    private var length = 1L

    fun show(targetMs: Long, originMs: Long, lengthMs: Long) {
        target = targetMs; origin = originMs; length = maxOf(1L, lengthMs)
        visibility = VISIBLE
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        shade = LinearGradient(0f, 0f, 0f, h.toFloat(), 0, 0xD0000000.toInt(), Shader.TileMode.CLAMP)
    }
    private var shade: Shader? = null

    override fun onDraw(canvas: Canvas) {
        paint.shader = shade; paint.color = 0xFF000000.toInt()
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
        paint.shader = null
        val left = 48 * dp; val right = width - 48 * dp; val y = height - 56 * dp; val half = 3 * dp
        fun x(ms: Long) = left + (right - left) * (ms.toFloat() / length).coerceIn(0f, 1f)
        paint.color = 0x55FFFFFF
        canvas.drawRoundRect(left, y - half, right, y + half, half, half, paint)
        paint.color = 0xFFA6E4FF.toInt()
        canvas.drawRoundRect(left, y - half, x(target), y + half, half, half, paint)
        // Where the film was left.
        paint.color = 0xFFFFFFFF.toInt()
        canvas.drawRect(x(origin) - dp, y - 9 * dp, x(origin) + dp, y + 9 * dp, paint)
        canvas.drawCircle(x(target), y, 9 * dp, paint)
        val text = LtvScrub.time(target)
        val room = big.measureText(text) / 2
        canvas.drawText(text, x(target).coerceIn(left + room, right - room), y - 28 * dp, big)
        canvas.drawText(LtvScrub.time(length), right, y + 34 * dp, small)
    }
}
