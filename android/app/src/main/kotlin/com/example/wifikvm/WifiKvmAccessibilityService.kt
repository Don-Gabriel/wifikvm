package com.example.wifikvm

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class WifiKvmAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: WifiKvmAccessibilityService? = null
            private set
    }

    private var windowManager: WindowManager? = null
    private var cursorView: CursorOverlayView? = null
    private var cursorParams: WindowManager.LayoutParams? = null
    private val animationHandler = Handler(Looper.getMainLooper())
    private var targetCursorX = 0.0
    private var targetCursorY = 0.0
    private var displayCursorX = 0.0
    private var displayCursorY = 0.0
    private var hasCursorPosition = false
    private var cursorAnimationRunning = false
    private val cursorSize: Int
        get() = (32 * resources.displayMetrics.density).roundToInt()
    private val cursorAnimation = object : Runnable {
        override fun run() {
            cursorAnimationRunning = false

            val dx = targetCursorX - displayCursorX
            val dy = targetCursorY - displayCursorY
            if (abs(dx) <= 0.65 && abs(dy) <= 0.65) {
                displayCursorX = targetCursorX
                displayCursorY = targetCursorY
                updateCursorLayout()
                return
            }

            displayCursorX += dx * 0.42
            displayCursorY += dy * 0.42
            updateCursorLayout()
            scheduleCursorAnimation()
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        ensureCursorOverlay()
    }

    override fun onDestroy() {
        animationHandler.removeCallbacks(cursorAnimation)
        hideCursor()
        cursorView?.let { view ->
            runCatching { windowManager?.removeView(view) }
        }
        cursorView = null
        cursorParams = null
        windowManager = null
        instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit

    override fun onInterrupt() = Unit

    fun showCursor(): Boolean {
        ensureCursorOverlay()
        cursorView?.visibility = View.VISIBLE
        return cursorView != null
    }

    fun hideCursor(): Boolean {
        cursorView?.visibility = View.GONE
        return true
    }

    fun moveCursor(x: Double, y: Double): Boolean {
        ensureCursorOverlay()
        targetCursorX = clampX(x)
        targetCursorY = clampY(y)
        if (!hasCursorPosition) {
            displayCursorX = targetCursorX
            displayCursorY = targetCursorY
            hasCursorPosition = true
            return updateCursorLayout()
        }

        scheduleCursorAnimation()
        return cursorView != null
    }

    fun tap(x: Double, y: Double): Boolean {
        return dispatchPointGesture(clampX(x), clampY(y), durationMs = 55)
    }

    fun doubleTap(x: Double, y: Double): Boolean {
        val path = Path().apply {
            moveTo(clampX(x).toFloat(), clampY(y).toFloat())
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 55))
            .addStroke(GestureDescription.StrokeDescription(path, 135, 55))
            .build()
        return dispatchGesture(gesture, null, null)
    }

    fun longPress(x: Double, y: Double, durationMs: Int): Boolean {
        return dispatchPointGesture(
            clampX(x),
            clampY(y),
            durationMs = max(450, durationMs),
        )
    }

    fun drag(
        points: List<Pair<Double, Double>>,
        durationMs: Int,
        holdMs: Int,
    ): Boolean {
        if (points.size < 2) {
            return false
        }

        val cleanPoints = points.take(80).map { point ->
            Pair(clampX(point.first), clampY(point.second))
        }
        val dragPath = Path().apply {
            moveTo(cleanPoints.first().first.toFloat(), cleanPoints.first().second.toFloat())
            for (point in cleanPoints.drop(1)) {
                lineTo(point.first.toFloat(), point.second.toFloat())
            }
        }

        val gesture = if (holdMs >= 250 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val holdPath = Path().apply {
                moveTo(cleanPoints.first().first.toFloat(), cleanPoints.first().second.toFloat())
            }
            val holdStroke = GestureDescription.StrokeDescription(
                holdPath,
                0,
                holdMs.toLong(),
                true,
            )
            GestureDescription.Builder()
                .addStroke(holdStroke)
                .addStroke(
                    holdStroke.continueStroke(
                        dragPath,
                        holdMs.toLong(),
                        max(180, durationMs - holdMs).toLong(),
                        false,
                    ),
                )
                .build()
        } else {
            GestureDescription.Builder()
                .addStroke(
                    GestureDescription.StrokeDescription(
                        dragPath,
                        0,
                        max(120, durationMs).toLong(),
                    ),
                )
                .build()
        }

        return dispatchGesture(gesture, null, null)
    }

    fun scroll(x: Double, y: Double, delta: Double): Boolean {
        val action = if (delta < 0) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
        } else {
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        }
        val target = findScrollableAt(rootInActiveWindow, x.roundToInt(), y.roundToInt())
        if (target?.performAction(action) == true) {
            return true
        }

        return dispatchFallbackScroll(x, y, delta)
    }

    fun inputText(value: String): Boolean {
        if (value.isEmpty()) {
            return false
        }

        val node = focusedEditableNode() ?: return false
        val current = node.text?.toString().orEmpty()
        return setNodeText(node, current + value)
    }

    fun performKey(value: String): Boolean {
        return when (value.lowercase()) {
            "space" -> inputText(" ")
            "enter" -> inputText("\n")
            "backspace" -> deleteLastCharacter()
            "escape" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            else -> false
        }
    }

    fun goHome(): Boolean {
        return performGlobalAction(GLOBAL_ACTION_HOME)
    }

    private fun ensureCursorOverlay() {
        if (cursorView != null) {
            return
        }

        val manager = getSystemService(WINDOW_SERVICE) as WindowManager
        val size = cursorSize
        val view = CursorOverlayView(this).apply {
            visibility = View.GONE
        }
        val params = WindowManager.LayoutParams(
            size,
            size,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = 0
            y = 0
        }

        runCatching {
            manager.addView(view, params)
            windowManager = manager
            cursorView = view
            cursorParams = params
        }
    }

    private fun scheduleCursorAnimation() {
        if (cursorAnimationRunning) {
            return
        }

        cursorAnimationRunning = true
        animationHandler.postDelayed(cursorAnimation, 16)
    }

    private fun updateCursorLayout(): Boolean {
        val params = cursorParams ?: return false
        val size = cursorSize
        params.x = (displayCursorX - size * 0.18).roundToInt()
        params.y = (displayCursorY - size * 0.08).roundToInt()

        return runCatching {
            windowManager?.updateViewLayout(cursorView, params)
            true
        }.getOrDefault(false)
    }

    private fun dispatchPointGesture(
        x: Double,
        y: Double,
        durationMs: Int,
    ): Boolean {
        val path = Path().apply {
            moveTo(x.toFloat(), y.toFloat())
        }
        val gesture = GestureDescription.Builder()
            .addStroke(
                GestureDescription.StrokeDescription(
                    path,
                    0,
                    durationMs.toLong(),
                ),
            )
            .build()
        return dispatchGesture(gesture, null, null)
    }

    private fun dispatchFallbackScroll(x: Double, y: Double, delta: Double): Boolean {
        val metrics = resources.displayMetrics
        val distance = min(420f, metrics.heightPixels * 0.24f)
        val startY = y.toFloat()
        val endY = if (delta < 0) {
            startY - distance
        } else {
            startY + distance
        }.coerceIn(1f, metrics.heightPixels - 1f)
        val startX = x.toFloat().coerceIn(1f, metrics.widthPixels - 1f)
        val path = Path().apply {
            moveTo(startX, startY.coerceIn(1f, metrics.heightPixels - 1f))
            lineTo(startX, endY)
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 180))
            .build()
        return dispatchGesture(gesture, null, null)
    }

    private fun clampX(x: Double): Double {
        val width = resources.displayMetrics.widthPixels.toDouble()
        return x.coerceIn(1.0, max(1.0, width - 1))
    }

    private fun clampY(y: Double): Double {
        val height = resources.displayMetrics.heightPixels.toDouble()
        return y.coerceIn(1.0, max(1.0, height - 1))
    }

    private fun focusedEditableNode(): AccessibilityNodeInfo? {
        val root = rootInActiveWindow ?: return null
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        if (focused != null && focused.isEditable) {
            return focused
        }
        return findFirstEditable(root)
    }

    private fun findFirstEditable(node: AccessibilityNodeInfo?): AccessibilityNodeInfo? {
        if (node == null) {
            return null
        }
        if (node.isEditable) {
            return node
        }
        for (index in 0 until node.childCount) {
            val match = findFirstEditable(node.getChild(index))
            if (match != null) {
                return match
            }
        }
        return null
    }

    private fun deleteLastCharacter(): Boolean {
        val node = focusedEditableNode() ?: return false
        val current = node.text?.toString().orEmpty()
        if (current.isEmpty()) {
            return false
        }
        return setNodeText(node, current.dropLast(1))
    }

    private fun setNodeText(node: AccessibilityNodeInfo, value: String): Boolean {
        val bundle = Bundle().apply {
            putCharSequence(
                AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                value,
            )
        }
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, bundle)
    }

    private fun findScrollableAt(
        node: AccessibilityNodeInfo?,
        x: Int,
        y: Int,
    ): AccessibilityNodeInfo? {
        if (node == null) {
            return null
        }

        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        if (!bounds.contains(x, y)) {
            return null
        }

        for (index in 0 until node.childCount) {
            val match = findScrollableAt(node.getChild(index), x, y)
            if (match != null) {
                return match
            }
        }

        return if (node.isScrollable || node.hasScrollAction()) node else null
    }

    private fun AccessibilityNodeInfo.hasScrollAction(): Boolean {
        return actionList.any { action ->
            action.id == AccessibilityNodeInfo.ACTION_SCROLL_FORWARD ||
                action.id == AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        }
    }
}
