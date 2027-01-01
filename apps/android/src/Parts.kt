package io.github.knaka94.tachyon

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/** The app's own look: dark glass in flat colors, so there is nothing to band. */
class Parts(val context: Context) {
    private val density = context.resources.displayMetrics.density
    val medium: Typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    fun dp(v: Int) = (v * density + 0.5f).toInt()

    fun plate(color: Long, edge: Long, round: Int) = GradientDrawable().apply {
        setColor(color.toInt()); cornerRadius = dp(round).toFloat(); setStroke(maxOf(1, dp(1)), edge.toInt())
    }

    fun text(words: CharSequence, size: Float, color: Long = 0xffffffff, strong: Boolean = false) = TextView(context).apply {
        text = words; textSize = size; setTextColor(color.toInt()); if (strong) typeface = medium
    }

    private fun press(view: View, plate: GradientDrawable) {
        view.background = RippleDrawable(ColorStateList.valueOf(0x40b9a2ee), plate, null)
    }

    /** Dark glass, or bright for the main action. */
    fun button(words: String, main: Boolean = false, action: () -> Unit) = Button(context, null, 0, 0).apply {
        text = words; isAllCaps = false; textSize = 15f; typeface = medium
        gravity = Gravity.CENTER
        maxLines = 1; ellipsize = TextUtils.TruncateAt.MIDDLE
        minHeight = dp(48); minimumHeight = dp(48); minWidth = dp(48); minimumWidth = dp(48)
        setPadding(dp(16), 0, dp(16), 0)
        setTextColor((if (main) 0xff141118 else 0xffeeebf5).toInt())
        press(this, if (main) plate(0xffece8f3, 0xffffffff, 12) else plate(0x1bffffff, 0x29ffffff, 12))
        isFocusable = true
        setOnClickListener { action() }
    }

    fun round(sign: String, about: String, action: () -> Unit) = button(sign) { action() }.apply {
        contentDescription = about; textSize = 17f; setPadding(0, 0, 0, 0)
        press(this, plate(0xeb241d33, 0x38ffffff, 24))
        layoutParams = LinearLayout.LayoutParams(dp(48), dp(48))
    }

    fun field(hint: String, kind: Int = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS) = EditText(context).apply {
        this.hint = hint; inputType = kind; textSize = 16f; setSingleLine()
        setTextColor(-1); setHintTextColor(0xff9a91ad.toInt())
        background = plate(0x59000000, 0x33ffffff, 12)
        setPadding(dp(12), 0, dp(12), 0); minHeight = dp(48)
    }

    fun row(vararg views: View, gap: Int = 8) = LinearLayout(context).apply {
        gravity = Gravity.CENTER_VERTICAL
        fill(this, views.toList(), gap)
    }

    fun fill(row: LinearLayout, views: List<View>, gap: Int) {
        row.removeAllViews()
        views.forEachIndexed { i, v ->
            val how = v.layoutParams as? LinearLayout.LayoutParams ?: LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT)
            if (row.orientation == LinearLayout.VERTICAL) how.topMargin = if (i > 0) dp(gap) else 0 else how.marginStart = if (i > 0) dp(gap) else 0
            row.addView(v, how)
        }
    }

    fun column(vararg views: View, gap: Int = 12) = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        for (v in views) if (v.layoutParams == null) v.layoutParams = LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT)
        fill(this, views.toList(), gap)
    }

    fun <T : View> T.share(part: Float = 1f): T = apply { layoutParams = LinearLayout.LayoutParams(0, WRAP_CONTENT, part) }

    fun line() = View(context).apply { setBackgroundColor(0x21ffffff); layoutParams = LinearLayout.LayoutParams(MATCH_PARENT, maxOf(1, dp(1))) }

    fun card(inside: View) = FrameLayout(context).apply {
        background = plate(0xf71c1628, 0x30ffffff, 18); setPadding(dp(20), dp(20), dp(20), dp(20)); isClickable = true
        addView(inside, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    }
}
