package com.example.wifikvm

import android.content.Context
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.view.View

class CursorOverlayView(context: Context) : View(context) {
    init {
        setLayerType(LAYER_TYPE_SOFTWARE, null)
    }

    private val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(130, 42, 224, 255)
        strokeWidth = 7f
        style = Paint.Style.STROKE
        strokeJoin = Paint.Join.ROUND
        maskFilter = BlurMaskFilter(8f, BlurMaskFilter.Blur.NORMAL)
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.argb(230, 7, 17, 22)
        style = Paint.Style.FILL
    }
    private val edgePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.rgb(70, 232, 255)
        strokeWidth = 2.7f
        style = Paint.Style.STROKE
        strokeJoin = Paint.Join.ROUND
    }
    private val highlightPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        strokeWidth = 1.4f
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val w = width.toFloat()
        val h = height.toFloat()
        val path = Path().apply {
            moveTo(w * 0.17f, h * 0.05f)
            lineTo(w * 0.79f, h * 0.54f)
            lineTo(w * 0.50f, h * 0.60f)
            lineTo(w * 0.65f, h * 0.92f)
            lineTo(w * 0.49f, h * 0.98f)
            lineTo(w * 0.34f, h * 0.67f)
            lineTo(w * 0.14f, h * 0.82f)
            close()
        }
        val highlight = Path().apply {
            moveTo(w * 0.25f, h * 0.20f)
            lineTo(w * 0.56f, h * 0.47f)
        }
        canvas.drawPath(path, glowPaint)
        canvas.drawPath(path, fillPaint)
        canvas.drawPath(path, edgePaint)
        canvas.drawPath(highlight, highlightPaint)
    }
}
