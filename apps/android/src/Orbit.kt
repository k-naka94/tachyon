package io.github.knaka94.tachyon

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.view.Choreographer
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import kotlin.math.abs
import kotlin.math.hypot

/** Draws the cards around the globe, takes the touches, and runs the clock everything moves by. */
class Orbit(context: Context, private val model: Model, private val files: Files, private val globe: Globe) : View(context), Choreographer.FrameCallback {
    private val stage = model.stage
    private val density = resources.displayMetrics.density
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1f }
    private val ink = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private val image = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val box = RectF()
    private val part = Rect()
    private val edge = Path()
    private val bold = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    private var last = 0L
    private var odd = false
    private var running = false
    private var downX = 0f
    private var downY = 0f
    private var moved = false

    init { isClickable = true; contentDescription = "Files waiting to be sent" }

    fun run(on: Boolean) {
        if (running == on) return
        running = on
        last = 0
        if (on) Choreographer.getInstance().postFrameCallback(this) else Choreographer.getInstance().removeFrameCallback(this)
    }

    override fun doFrame(now: Long) {
        if (!running) return
        Choreographer.getInstance().postFrameCallback(this)
        // At rest everything turns so slowly that half the frames are enough, which saves battery.
        odd = !odd
        if (odd && stage.resting && last != 0L) return
        stage.step(if (last == 0L) 1.0 / 60 else ((now - last) / 1e9).coerceIn(0.001, 0.05))
        last = now
        globe.look = Globe.Look(stage.time.toFloat(), stage.flow.toFloat(), stage.lit.toFloat(), stage.radius.toFloat(), stage.progress.toFloat(), stage.cx.toFloat(), stage.cy.toFloat())
        globe.requestRender()
        invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        stage.width = maxOf(200.0, w / density.toDouble())
        stage.height = maxOf(200.0, h / density.toDouble())
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        val x = e.x / density.toDouble(); val y = e.y / density.toDouble()
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> { downX = e.x; downY = e.y; moved = false }
            MotionEvent.ACTION_MOVE -> {
                if (hypot(e.x - downX, e.y - downY) > ViewConfiguration.get(context).scaledTouchSlop) moved = true
                if (moved) stage.slide(x, y)
            }
            MotionEvent.ACTION_UP -> { stage.finger = null; if (!moved) { performClick(); model.tap(x, y) } }
            MotionEvent.ACTION_CANCEL -> stage.finger = null
        }
        return true
    }

    override fun performClick(): Boolean { super.performClick(); return true }

    override fun onDraw(canvas: Canvas) {
        canvas.scale(density, density)
        for (light in stage.lights) if (light.opacity > 0.01) {
            fill.color = Color.argb((74 * light.opacity).toInt(), 0x7c, 0x4d, 0xdb)
            canvas.drawCircle(light.x.toFloat(), light.y.toFloat(), 6.5f, fill)
            fill.color = Color.argb((255 * light.opacity).toInt(), 0xf6, 0xf1, 0xff)
            canvas.drawCircle(light.x.toFloat(), light.y.toFloat(), 3f, fill)
        }
        val cards = (stage.tiles + stage.landed).filter { it.shown && it.pose.opacity > 0.01 }.map { it.pose.depth to { card(canvas, it) } }
        val labels = (stage.piles + stage.arrivals).filter { it.tag.opacity > 0.01 }.map { it.tag.depth to { label(canvas, it) } }
        (cards + labels).sortedBy { it.first }.forEach { it.second() }
    }

    private fun words(text: String, size: Float, width: Float, lines: Int, face: Typeface, color: Int, end: TextUtils.TruncateAt = TextUtils.TruncateAt.END): StaticLayout {
        ink.textSize = size; ink.typeface = face; ink.color = color
        return StaticLayout.Builder.obtain(text, 0, text.length, ink, width.toInt()).setMaxLines(lines).setEllipsize(end)
            .setAlignment(Layout.Alignment.ALIGN_NORMAL).setIncludePad(false).build()
    }

    private fun card(canvas: Canvas, tile: Tile) {
        val item = tile.item; val p = tile.pose
        val picture = if (item.group == "text" || item.group == "folder") null else files.thumb(item)
        val (wd, hd) = stage.size(item, picture?.let { it.width.toDouble() / it.height })
        val w = wd.toFloat(); val h = hd.toFloat()
        val chosen = tile === stage.focused
        canvas.save()
        canvas.translate(p.x.toFloat(), p.y.toFloat())
        canvas.rotate(p.turn.toFloat())
        canvas.scale((p.size * p.stretch).toFloat(), (p.size / p.stretch).toFloat())
        canvas.translate(-w / 2, -h / 2)
        val faded = p.opacity < 0.995
        if (faded) canvas.saveLayerAlpha(-30f, -30f, w + 30, h + 30, (255 * p.opacity).toInt())
        // A soft contact shadow in a few crisp steps.
        fill.color = Color.argb(28, 0, 0, 0)
        for (k in 0..3) { box.set(-k * 2f, 3 - k * 2f, w + k * 2, h + 3 + k * 2); canvas.drawRoundRect(box, 12f + k * 2, 12f + k * 2, fill) }
        box.set(0f, 0f, w, h)
        fill.color = 0xff1f1a30.toInt()
        canvas.drawRoundRect(box, 11f, 11f, fill)
        if (picture != null) {
            canvas.save()
            box.set(3f, 3f, w - 3, h - 3)
            edge.rewind(); edge.addRoundRect(box, 8f, 8f, Path.Direction.CW)
            canvas.clipPath(edge)
            val k = maxOf(box.width() / picture.width, box.height() / picture.height)
            val cw = (box.width() / k).toInt(); val ch = (box.height() / k).toInt()
            part.set((picture.width - cw) / 2, (picture.height - ch) / 2, (picture.width + cw) / 2, (picture.height + ch) / 2)
            canvas.drawBitmap(picture, part, box, image)
            canvas.restore()
        } else if (item.group == "text") {
            canvas.translate(12f, 11f)
            words(item.words, 13f, w - 24, 4, Typeface.DEFAULT, 0xfff4f1fa.toInt()).draw(canvas)
            canvas.translate(-12f, -11f)
        } else {
            canvas.translate(11f, 11f)
            words(item.ext, if (item.ext.length > 4) 17f else 21f, w - 22, 1, Typeface.DEFAULT_BOLD, 0xffcdbcf7.toInt()).draw(canvas)
            val name = words(item.name, 12f, w - 22, 2, Typeface.DEFAULT, 0xfff4f1fa.toInt())
            canvas.translate(0f, h - 22 - name.height)
            name.draw(canvas)
            canvas.translate(-11f, -(h - 11 - name.height))
        }
        box.set(0.5f, 0.5f, w - 0.5f, h - 0.5f)
        line.color = if (chosen) 0xffb9a2ee.toInt() else Color.argb(69, 255, 255, 255)
        canvas.drawRoundRect(box, 10.5f, 10.5f, line)
        if (chosen && stage.open != null) {
            fill.color = 0xff241d33.toInt(); canvas.drawCircle(w, 0f, 14f, fill)
            line.color = Color.argb(70, 255, 255, 255); canvas.drawCircle(w, 0f, 14f, line)
            line.color = Color.WHITE; line.strokeWidth = 1.8f; line.strokeCap = Paint.Cap.ROUND
            canvas.drawLine(w - 4, -4f, w + 4, 4f, line); canvas.drawLine(w + 4, -4f, w - 4, 4f, line)
            line.strokeWidth = 1f
        }
        if (faded) canvas.restore()
        canvas.restore()
    }

    private fun label(canvas: Canvas, pile: Pile) {
        val p = pile.tag; val a = p.opacity
        ink.textSize = 13f; ink.typeface = bold; ink.color = Color.argb((255 * a).toInt(), 0xef, 0xea, 0xf9)
        val w = ink.measureText(pile.label)
        box.set(p.x.toFloat() - w / 2 - 11, p.y.toFloat() - 13, p.x.toFloat() + w / 2 + 11, p.y.toFloat() + 13)
        fill.color = Color.argb((230 * a).toInt(), 0x17, 0x12, 0x1f)
        canvas.drawRoundRect(box, 13f, 13f, fill)
        line.color = Color.argb((43 * abs(a)).toInt(), 255, 255, 255)
        canvas.drawRoundRect(box, 13f, 13f, line)
        canvas.drawText(pile.label, box.left + 11, p.y.toFloat() + 4.5f, ink)
    }
}
