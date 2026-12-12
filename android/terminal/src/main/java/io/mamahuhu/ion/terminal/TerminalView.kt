package io.mamahuhu.ion.terminal

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Editable
import android.text.InputType
import android.text.SpannableStringBuilder
import android.view.GestureDetector
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Pixel renderer for real Ghostty VT cells; Compose never owns terminal cells. */
class TerminalView(context: Context) : View(context) {
    var buffer: TerminalBuffer? = null
        set(value) {
            if (field === value) return
            field?.stopObserving(this)
            field = value
            if (isAttachedToWindow) value?.observe(this) { postInvalidateOnAnimation() }
            updateSize()
            invalidate()
        }

    var send: (ByteArray) -> Unit = {}
    var controlModifier = false
    var altModifier = false
    var modifierUsed: () -> Unit = {}

    private fun committed(text: String, hardwareControl: Boolean = false, hardwareAlt: Boolean = false) {
        var bytes =
            if ((controlModifier || hardwareControl) && text.length == 1 && text[0].code in 32..127)
                byteArrayOf((text[0].code and 31).toByte())
            else text.toByteArray()
        if (altModifier || hardwareAlt) bytes = byteArrayOf(27) + bytes
        send(bytes)
        consumeModifiers()
    }

    private fun consumeModifiers() {
        if (!controlModifier && !altModifier) return
        controlModifier = false
        altModifier = false
        modifierUsed()
    }

    private fun sendSpecial(code: Int, event: KeyEvent? = null) {
        val mods = (if (controlModifier || event?.isCtrlPressed == true) 2 else 0) or
            (if (altModifier || event?.isAltPressed == true) 4 else 0) or
            (if (event?.isShiftPressed == true) 1 else 0)
        buffer?.key(code, mods)?.let(send)
        consumeModifiers()
    }

    var resized: (Int, Int) -> Unit = { _, _ -> }
    var copyRequested: (String) -> Unit = {}
    private val paint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface =
                runCatching {
                        Typeface.createFromAsset(
                            context.assets,
                            "fonts/JetBrainsMonoNerdFont-Regular.ttf",
                        )
                    }
                    .getOrDefault(Typeface.MONOSPACE)
        }
    private var cellWidth = 9f
    private var cellHeight = 20f
    private var baseline = 16f
    private var columns = 80
    private var rows = 24
    private var scrollRemainder = 0f
    private val ime = SpannableStringBuilder()
    var fontSize: Float = 15f
        set(value) {
            val next = value.coerceIn(9f, 32f)
            if (field == next) return
            field = next
            updateMetrics()
            updateSize()
            invalidate()
        }

    private val gestures =
        GestureDetector(
            context,
            object : GestureDetector.SimpleOnGestureListener() {
                override fun onDown(e: MotionEvent) = true

                override fun onSingleTapUp(e: MotionEvent): Boolean {
                    requestFocus()
                    (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager)
                        .showSoftInput(this@TerminalView, InputMethodManager.SHOW_IMPLICIT)
                    return true
                }

                override fun onLongPress(e: MotionEvent) {
                    buffer?.text()?.let(copyRequested)
                }

                override fun onScroll(
                    e1: MotionEvent?,
                    e2: MotionEvent,
                    dx: Float,
                    dy: Float,
                ): Boolean {
                    scrollRemainder += dy
                    val delta = (scrollRemainder / cellHeight).toInt()
                    if (delta != 0) {
                        buffer?.scroll(delta)
                        scrollRemainder -= delta * cellHeight
                    }
                    return true
                }
            },
        )

    init {
        isFocusable = true
        isFocusableInTouchMode = true
        contentDescription =
            if (resources.configuration.locales[0].language == "zh") "SSH 终端，点击输入，滑动查看历史，长按复制文本"
            else "SSH terminal. Tap to type, scroll for history, long press to copy."
        updateMetrics()
    }

    private fun updateMetrics() {
        paint.textSize = fontSize * resources.displayMetrics.scaledDensity
        cellWidth = paint.measureText("M")
        val fm = paint.fontMetrics
        cellHeight = fm.descent - fm.ascent + 2
        baseline = -fm.ascent
    }

    private fun updateSize() {
        if (width <= 0 || height <= 0) return
        val c = ((width - paddingLeft - paddingRight) / cellWidth).toInt().coerceIn(2, 512)
        val r = ((height - paddingTop - paddingBottom) / cellHeight).toInt().coerceIn(1, 256)
        if (c != columns || r != rows) {
            columns = c
            rows = r
            buffer?.resize(c, r)
            resized(c, r)
        }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        updateSize()
    }

    private data class Cell(
        val x: Int,
        val y: Int,
        val fg: Int,
        val bg: Int,
        val style: Int,
        val text: String,
    )

    override fun onDraw(canvas: Canvas) {
        val data = buffer?.frame() ?: return
        if (data.size < 40) return
        val frame = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        frame.int
        frame.int
        val cx = frame.int
        val cy = frame.int
        val cursor = frame.int != 0
        val bg = frame.int
        val fg = frame.int
        val cursorStyle = frame.int
        val blinking = frame.int != 0
        val cursorColor = frame.int
        canvas.drawColor(bg)
        val cells = ArrayList<Cell>()
        while (frame.remaining() >= 24) {
            val x = frame.int
            val y = frame.int
            val foreground = frame.int
            val background = frame.int
            val flags = frame.int
            val length = frame.int
            if (length < 0 || length > frame.remaining()) break
            val text = ByteArray(length)
            frame.get(text)
            cells += Cell(x, y, foreground, background, flags, text.toString(Charsets.UTF_8))
        }
        canvas.save()
        canvas.translate(paddingLeft.toFloat(), paddingTop.toFloat())
        cells.forEach { c ->
            if (c.bg != bg) {
                paint.color = c.bg
                canvas.drawRect(
                    c.x * cellWidth,
                    c.y * cellHeight,
                    (c.x + 1) * cellWidth,
                    (c.y + 1) * cellHeight,
                    paint,
                )
            }
        }
        cells.forEach { c ->
            if (c.text.isNotEmpty() && c.style and 8 == 0) {
                paint.color = c.fg
                paint.isFakeBoldText = c.style and 1 != 0
                paint.textSkewX = if (c.style and 2 != 0) -0.2f else 0f
                paint.isUnderlineText = c.style and 4 != 0
                paint.isStrikeThruText = c.style and 16 != 0
                canvas.drawText(c.text, c.x * cellWidth, c.y * cellHeight + baseline, paint)
            }
        }
        paint.isFakeBoldText = false
        paint.textSkewX = 0f
        paint.isUnderlineText = false
        paint.isStrikeThruText = false
        if (
            cursor &&
                (!blinking || !hasFocus() || android.os.SystemClock.uptimeMillis() / 500 % 2 == 0L)
        ) {
            paint.color = cursorColor
            val x = cx * cellWidth
            val y = cy * cellHeight
            when (if (hasFocus()) cursorStyle else 3) {
                0 ->
                    canvas.drawRect(
                        x,
                        y,
                        x + 2 * resources.displayMetrics.density,
                        y + cellHeight,
                        paint,
                    )
                2 ->
                    canvas.drawRect(
                        x,
                        y + cellHeight - 2 * resources.displayMetrics.density,
                        x + cellWidth,
                        y + cellHeight,
                        paint,
                    )
                3 -> {
                    paint.style = Paint.Style.STROKE
                    paint.strokeWidth = resources.displayMetrics.density
                    canvas.drawRect(x, y, x + cellWidth, y + cellHeight, paint)
                    paint.style = Paint.Style.FILL
                }
                else -> {
                    paint.alpha = 135
                    canvas.drawRect(x, y, x + cellWidth, y + cellHeight, paint)
                    paint.alpha = 255
                }
            }
        }
        if (cursor && blinking && isShown && hasFocus()) postInvalidateDelayed(500)
        if (ime.isNotEmpty()) {
            paint.color = fg
            paint.isUnderlineText = true
            canvas.drawText(ime.toString(), cx * cellWidth, cy * cellHeight + baseline, paint)
            paint.isUnderlineText = false
        }
        canvas.restore()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean = gestures.onTouchEvent(event)

    override fun onCheckIsTextEditor() = true

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection {
        outAttrs.inputType =
            InputType.TYPE_CLASS_TEXT or
                InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        outAttrs.imeOptions =
            EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        return object : BaseInputConnection(this, true) {
            override fun getEditable(): Editable = ime

            override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
                ime.replace(0, ime.length, text ?: "")
                invalidate()
                return true
            }

            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                ime.clear()
                committed((text ?: "").toString())
                invalidate()
                return true
            }

            override fun finishComposingText(): Boolean {
                if (ime.isNotEmpty()) committed(ime.toString())
                ime.clear()
                invalidate()
                return true
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                if (ime.isNotEmpty()) {
                    val start = (ime.length - beforeLength).coerceAtLeast(0)
                    ime.delete(start, ime.length)
                    invalidate()
                } else {
                    repeat(beforeLength.coerceIn(0, 256)) { sendSpecial(2) }
                    repeat(afterLength.coerceIn(0, 256)) { sendSpecial(9) }
                }
                return true
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean = dispatchKeyEvent(event)

            override fun performEditorAction(actionCode: Int): Boolean {
                sendSpecial(1)
                return true
            }
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val special =
            when (keyCode) {
                KeyEvent.KEYCODE_ENTER -> 1
                KeyEvent.KEYCODE_DEL -> 2
                KeyEvent.KEYCODE_TAB -> 3
                KeyEvent.KEYCODE_ESCAPE -> 4
                KeyEvent.KEYCODE_DPAD_UP -> 5
                KeyEvent.KEYCODE_DPAD_DOWN -> 6
                KeyEvent.KEYCODE_DPAD_LEFT -> 7
                KeyEvent.KEYCODE_DPAD_RIGHT -> 8
                KeyEvent.KEYCODE_FORWARD_DEL -> 9
                KeyEvent.KEYCODE_MOVE_HOME -> 10
                KeyEvent.KEYCODE_MOVE_END -> 11
                KeyEvent.KEYCODE_PAGE_UP -> 12
                KeyEvent.KEYCODE_PAGE_DOWN -> 13
                KeyEvent.KEYCODE_INSERT -> 14
                in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> 15 + keyCode - KeyEvent.KEYCODE_F1
                else -> 0
            }
        if (special != 0) {
            sendSpecial(special, event)
            return true
        }
        val cp = event.unicodeChar
        if (cp != 0 && cp and android.view.KeyCharacterMap.COMBINING_ACCENT == 0) {
            committed(String(Character.toChars(cp)), event.isCtrlPressed, event.isAltPressed)
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onInitializeAccessibilityNodeInfo(
        info: android.view.accessibility.AccessibilityNodeInfo
    ) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.EditText"
        info.isEditable = true
        info.isScrollable = true
        info.text = buffer?.text()?.takeLast(4096)
        info.addAction(
            android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
                .ACTION_SCROLL_BACKWARD
        )
        info.addAction(
            android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
                .ACTION_SCROLL_FORWARD
        )
    }

    override fun performAccessibilityAction(action: Int, arguments: android.os.Bundle?): Boolean {
        when (action) {
            android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD ->
                buffer?.scroll(-10)
            android.view.accessibility.AccessibilityNodeInfo.ACTION_SCROLL_FORWARD ->
                buffer?.scroll(10)
            else -> return super.performAccessibilityAction(action, arguments)
        }
        return true
    }

    override fun onDetachedFromWindow() {
        buffer?.stopObserving(this)
        super.onDetachedFromWindow()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        buffer?.observe(this) { postInvalidateOnAnimation() }
    }
}
