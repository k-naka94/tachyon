package io.github.knaka94.tachyon

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.text.InputType
import android.view.DragEvent
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.abs

class Main : Activity() {
    private companion object { const val PHOTOS = 1; const val FILES = 2; const val FOLDER = 3; const val SWAP = 4 }

    private val desk get() = application as Desk
    private val model get() = desk.model
    private val stage get() = model.stage
    private lateinit var p: Parts
    private lateinit var globe: Globe
    private lateinit var orbit: Orbit
    private lateinit var root: FrameLayout
    private lateinit var title: TextView
    private lateinit var sound: TextView
    private lateinit var status: TextView
    private lateinit var actions: LinearLayout
    private lateinit var above: FrameLayout
    private lateinit var over: FrameLayout
    private var showing: Any? = null
    private var buttons = ""
    private var sheet = false

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        p = Parts(this)
        globe = Globe(this)
        orbit = Orbit(this, model, desk.files, globe)
        stage.calm = android.provider.Settings.Global.getFloat(contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

        title = p.text("", 23f, 0xfff6f3fc, true).apply { gravity = Gravity.CENTER; maxLines = 2; accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
        sound = p.round("", "Sounds") { desk.hum.on = !desk.hum.on; refresh() }
        above = FrameLayout(this).apply {
            addView(title, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { setMargins(p.dp(64), p.dp(10), p.dp(64), 0) })
            addView(sound, FrameLayout.LayoutParams(p.dp(48), p.dp(48), Gravity.END).apply { marginEnd = p.dp(14) })
        }
        val scene = FrameLayout(this).apply {
            addView(globe, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            addView(orbit, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            addView(above, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
        }
        status = p.text("", 14f, 0xffd5cee2).apply { gravity = Gravity.CENTER; maxLines = 3; fontFeatureSettings = "tnum" }
        actions = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        val bar = p.column(p.line(), p.column(status, actions, gap = 10).apply { setPadding(p.dp(14), p.dp(2), p.dp(14), p.dp(12)) }, gap = 8).apply { setBackgroundColor(0xff0e0c12.toInt()) }
        over = FrameLayout(this).apply { visibility = View.GONE; setBackgroundColor(0xb8050408.toInt()); setOnClickListener { back() } }
        root = FrameLayout(this).apply {
            setBackgroundColor(0xff0a0a0b.toInt())
            addView(LinearLayout(this@Main).apply {
                orientation = LinearLayout.VERTICAL
                addView(scene, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
                addView(bar, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            })
            addView(over, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            @Suppress("DEPRECATION")
            setOnApplyWindowInsetsListener { _, edges ->
                above.setPadding(edges.systemWindowInsetLeft, edges.systemWindowInsetTop + p.dp(6), edges.systemWindowInsetRight, 0)
                bar.setPadding(edges.systemWindowInsetLeft, 0, edges.systemWindowInsetRight, edges.systemWindowInsetBottom)
                over.setPadding(edges.systemWindowInsetLeft + p.dp(12), edges.systemWindowInsetTop + p.dp(8), edges.systemWindowInsetRight + p.dp(12), edges.systemWindowInsetBottom + p.dp(12))
                edges
            }
            setOnDragListener { _, drag -> drag(drag) }
        }
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        setContentView(root)
        if (saved == null) shared(intent)
    }

    override fun onStart() {
        super.onStart()
        desk.changed = ::refresh
        desk.active(true)
        globe.onResume()
        orbit.run(true)
        refresh()
    }

    override fun onStop() {
        orbit.run(false)
        globe.onPause()
        desk.changed = {}
        desk.active(false)
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); shared(intent) }

    @Deprecated("The newer way needs Android 13")
    override fun onBackPressed() { if (!back()) @Suppress("DEPRECATION") super.onBackPressed() }

    private fun back(): Boolean {
        when {
            sheet -> { sheet = false; refresh() }
            model.offer != null -> {}
            model.shown != null -> model.closePreview()
            model.pairing -> model.pair(false)
            else -> return false
        }
        return true
    }

    // Taking things in

    private fun came(items: List<Item>, failed: Int) {
        if (items.isNotEmpty()) model.add(items)
        else if (failed == 0) model.say("There is nothing to paste yet. Copy something first.")
        if (failed > 0) model.say(if (failed == 1) "One thing could not be read." else "$failed things could not be read.")
    }

    /** Puts what just arrived back around the globe, to choose who gets it next. */
    private fun sendOn() {
        model.say("Getting it ready", false)
        desk.files.take(stage.landed.mapNotNull { it.item.uri }) { items, failed -> model.say(""); came(items, failed) }
    }

    /** What another app shares with Tachyon. Nothing is sent until the person presses Send. */
    private fun shared(from: Intent?) {
        if (from == null || from.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        if (from.action != Intent.ACTION_SEND && from.action != Intent.ACTION_SEND_MULTIPLE) return
        @Suppress("DEPRECATION")
        val uris = try {
            if (from.action == Intent.ACTION_SEND) listOfNotNull(from.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)) else from.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.filterNotNull() ?: emptyList()
        } catch (_: RuntimeException) { emptyList() }
        val words = from.getCharSequenceExtra(Intent.EXTRA_TEXT)
        if (uris.isNotEmpty()) { model.say("Getting it ready", false); desk.files.take(uris) { items, failed -> model.say(""); came(items, failed) } }
        else if (!words.isNullOrBlank()) desk.files.take(words.toString(), ::came)
        from.action = null
    }

    private fun drag(drag: DragEvent): Boolean {
        if (drag.action != DragEvent.ACTION_DROP) return true
        val leave = requestDragAndDropPermissions(drag)
        desk.files.take(drag.clipData) { items, failed -> came(items, failed); leave?.release() }
        return true
    }

    private fun paste() {
        val clip: ClipData? = getSystemService(ClipboardManager::class.java).primaryClip
        if (clip == null) came(emptyList(), 0) else desk.files.take(clip, ::came)
    }

    private fun ask(intent: Intent, code: Int) {
        try { @Suppress("DEPRECATION") startActivityForResult(intent, code) } catch (_: ActivityNotFoundException) { model.say("This phone has no app for picking that.") }
    }

    private fun photos(several: Boolean) = if (Build.VERSION.SDK_INT >= 33) Intent(MediaStore.ACTION_PICK_IMAGES).apply {
        if (several) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, minOf(100, MediaStore.getPickImagesMaxLimit()))
    } else documents(several).putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))

    private fun documents(several: Boolean) = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*").putExtra(Intent.EXTRA_ALLOW_MULTIPLE, several)

    private fun swap() {
        val group = model.shown?.tile?.item?.group
        ask(if (group == "photo" || group == "video") photos(false) else documents(false), SWAP)
    }

    @Deprecated("The newer way needs a library")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        if (result != RESULT_OK || data == null) return
        val many = data.clipData
        val uris = if (many != null) (0 until many.itemCount).mapNotNull { many.getItemAt(it).uri } else listOfNotNull(data.data)
        if (uris.isEmpty()) return
        when (code) {
            SWAP -> desk.files.take(uris.take(1)) { items, failed -> if (failed > 0) came(items, failed) else model.swapShown(items) }
            FOLDER -> { model.say("Getting the folder ready", false); desk.files.takeFolder(uris[0]) { items, failed -> model.say(""); came(items, failed) } }
            else -> {
                model.say(if (uris.size == 1) "Getting it ready" else "Getting ${uris.size} ready", false)
                desk.files.take(uris) { items, failed -> model.say(""); came(items, failed) }
            }
        }
    }

    private fun reveal() {
        val folder = DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", "primary:Download/Tachyon")
        for (intent in listOf(Intent(Intent.ACTION_VIEW).setDataAndType(folder, DocumentsContract.Document.MIME_TYPE_DIR), Intent(android.app.DownloadManager.ACTION_VIEW_DOWNLOADS))) {
            try { return startActivity(intent) } catch (_: Exception) { /* Not every phone has both. */ }
        }
        model.say("Open your Files app, then Downloads, then Tachyon.")
    }

    // Drawing the window

    private fun refresh() {
        title.text = model.title
        status.text = model.status
        sound.text = if (desk.hum.on) "♪" else "♪̸"
        sound.alpha = if (desk.hum.on) 1f else 0.55f
        sound.contentDescription = if (desk.hum.on) "Sounds are on" else "Sounds are off"
        if (model.busy) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        bar()
        cover()
    }

    private fun bar() {
        val flying = stage.phase == Stage.Phase.FLIGHT
        val target = model.target
        val now = listOf(flying, stage.answer, model.percent >= 100, model.arrived, target?.id, model.who, model.canSend, model.devices.size, model.receiving, model.saving).toString()
        if (now == buttons) return
        buttons = now
        // Folders are moved as a whole, so only files can be picked up again.
        val again = target != null && stage.landed.isNotEmpty() && stage.landed.all { it.item.uri != null }
        with(p) {
            fill(actions, when {
                flying -> listOf(button("Cancel") { model.cancelSend() }.share().on(stage.answer != Stage.Answer.NO && model.percent < 100))
                model.arrived -> listOfNotNull(
                    button("Show in Files", !again) { reveal() }.share(),
                    if (again) button("Send on", true) { sendOn() }.share() else null,
                    button("Clear") { model.putAway() },
                )
                else -> listOfNotNull(
                    button("+") { add() }.apply { textSize = 22f; contentDescription = "Add" }.on(!model.receiving && !model.saving),
                    button(if (target == null) "Pair a device" else "Send to ${model.who}", true) { if (target == null) model.pair(true) else model.send() }.share().on(target == null || model.canSend),
                    if (model.devices.isEmpty()) null else button("⋯") { devices() }.apply { contentDescription = "Choose a device" },
                )
            }, 8)
        }
    }

    private fun View.on(yes: Boolean): View = apply { isEnabled = yes; alpha = if (yes) 1f else 0.45f }

    private fun sheet(words: String, options: List<Pair<String, () -> Unit>>) {
        sheet = true
        showing = options
        val list = p.column(*(listOf(p.text(words, 19f, strong = true)) + options.map { (name, action) ->
            p.button(name) { sheet = false; showing = null; action(); refresh() }
        }).toTypedArray(), gap = 10)
        put(p.card(list), Gravity.BOTTOM)
    }

    private fun add() = sheet("Add something to send", listOf(
        "Photos and videos" to { ask(photos(true), PHOTOS) }, "Files" to { ask(documents(true), FILES) },
        "A folder" to { ask(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), FOLDER) }, "Paste" to ::paste,
    ))

    private fun devices() = sheet("Send to", model.devices.map { d -> ((if (d.id in model.to) "✓  " else "") + d.name + (if (d.near) "" else " (not seen)")) to { model.choose(d) } } +
        (if (model.devices.size > 1) listOf<Pair<String, () -> Unit>>("Send to several" to ::several) else emptyList()) +
        listOf<Pair<String, () -> Unit>>("Pair another device" to { model.pair(true) }, "Unpair a device" to ::unpair))

    private fun several() {
        root.post {
            sheet("Send to several. Tap each one.", model.devices.map { d -> ((if (d.id in model.to) "✓  " else "") + d.name + (if (d.near) "" else " (not seen)")) to { model.toggle(d); several() } } + ("Done" to {}))
        }
    }

    private fun unpair() {
        root.post {
            sheet("Unpair which device? You would need a new code to send to it again.", model.devices.map { d -> "Unpair ${d.name}" to { model.forget(d) } } + ("Cancel" to {}))
        }
    }

    private fun put(view: View, where: Int, tall: Boolean = false) {
        over.removeAllViews()
        over.addView(view, FrameLayout.LayoutParams(minOf(resources.displayMetrics.widthPixels - p.dp(24), p.dp(560)), if (tall) MATCH_PARENT else WRAP_CONTENT, where or Gravity.CENTER_HORIZONTAL))
        over.visibility = View.VISIBLE
    }

    private fun cover() {
        val offer = model.offer; val shown = model.shown
        when {
            offer != null -> if (showing !== offer) { sheet = false; showing = offer; put(question(offer), Gravity.CENTER) }
            sheet -> {}
            shown != null -> if (showing !== shown) { showing = shown; preview(shown) }
            model.pairing -> if (showing !is Pairing) Pairing().let { showing = it; put(it.view, Gravity.CENTER); it.refresh() } else (showing as Pairing).refresh()
            over.visibility == View.VISIBLE -> {
                showing = null
                getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(root.windowToken, 0)
                over.removeAllViews(); over.visibility = View.GONE
            }
        }
    }

    private fun question(offer: Event): View = with(p) {
        val middle = Gravity.CENTER
        card(column(
            text("${offer.text("from")} wants to send", 19f, strong = true).apply { gravity = middle },
            text(Model.about(offer), 14f, 0xffcfc8dd).apply { gravity = middle; maxLines = 5 },
            row(button("Decline") { model.decide(false) }.share(), button("Accept", true) { model.decide(true) }.share()),
        ))
    }

    private fun preview(shown: Model.Shown) {
        val item = shown.tile.item
        val content = FrameLayout(this).apply { background = p.plate(0xff120e1b, 0x14ffffff, 10); clipToOutline = true }
        val line = p.text(" ", 13f, 0xffcfc8dd).apply { maxLines = 2 }
        val place = p.text(" ", 13f, 0xffa9a1ba)
        val mark = p.text(item.ext, 48f, 0xffcdbcf7, true).apply { gravity = Gravity.CENTER }
        content.addView(mark, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
        val head = with(p) {
            row(*listOfNotNull(
                if (shown.of > 1) round("‹", "Previous") { model.turn(-1) } else null,
                text(if (shown.of > 1) "${shown.at + 1} of ${shown.of}" else "", 14f, 0xffd5cee2).apply { gravity = Gravity.CENTER }.share(),
                if (shown.of > 1) round("›", "Next") { model.turn(1) } else null,
                round("✕", "Close") { model.closePreview() },
            ).toTypedArray())
        }
        val foot = with(p) {
            if (shown.mine) row(button("Remove") { model.removeShown() }.share(), button("Swap", true) { swap() }.share())
            else row(button("Show in Files") { reveal() }.share())
        }
        content.layoutParams = LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f)
        val all = p.column(head, content, p.text(item.name, 17f, strong = true).apply { maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.MIDDLE }, line, place, foot, gap = 8)
        val card = p.card(FrameLayout(this)).apply { removeAllViews(); addView(all, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT)) }
        val swipes = GestureDetector(this, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(e: MotionEvent) = true
            override fun onFling(a: MotionEvent?, b: MotionEvent, vx: Float, vy: Float): Boolean {
                if (abs(vx) > abs(vy)) model.turn(if (vx < 0) 1 else -1) else if (vy > 0) model.closePreview()
                return true
            }
        })
        content.setOnTouchListener { v, e -> swipes.onTouchEvent(e).also { if (e.action == MotionEvent.ACTION_UP) v.performClick() } }
        put(card, Gravity.CENTER, true)
        desk.files.details(item) { d ->
            if (showing !== shown) return@details
            line.text = d.line
            place.text = d.place
            if (d.picture != null) {
                content.removeAllViews()
                content.addView(ImageView(this).apply { setImageBitmap(d.picture); scaleType = ImageView.ScaleType.FIT_CENTER; contentDescription = item.name })
            } else if (d.text != null) {
                content.removeAllViews()
                content.addView(ScrollView(this).apply { addView(p.text(d.text, 14f, 0xffe9e4f4).apply { setPadding(p.dp(16), p.dp(16), p.dp(16), p.dp(16)); setTextIsSelectable(true) }) })
            }
        }
    }

    private inner class Pairing {
        private val name = p.field("Name").apply { setText(desk.name); setOnFocusChangeListener { _, on -> if (!on) desk.name = text.toString() } }
        private val code = p.text("", 26f, strong = true).apply { typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD); setTextIsSelectable(true); gravity = Gravity.CENTER }
        private val about = p.text("", 14f, 0xffcfc8dd)
        private val show = p.button("Show code") { desk.name = name.text.toString(); model.showCode() }
        private val near = LinearLayout(this@Main)
        private val at: EditText = p.field("192.168.1.20", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI)
        private val typed = p.field("Code", InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS)
        private val problem = p.text("", 14f, 0xffffb4c0)
        private val go = p.button("Pair", true) { model.join(at.text.toString().trim(), typed.text.toString().trim()) }
        private var seen: List<Stranger>? = null

        val view: View = ScrollView(this@Main).apply {
            isClickable = true
            addView(p.card(with(p) {
                column(
                    row(text("Pair a device", 21f, strong = true).share(), round("✕", "Close") { model.pair(false) }),
                    text("Show a code on one device and type it on the other. You only do this once.", 14f, 0xffcfc8dd),
                    text("Show a code here", 15f, strong = true), code, about, show,
                    row(text("Others see it as", 14f, 0xffcfc8dd), name.share()),
                    line(),
                    text("Type a code from another device", 15f, strong = true), near,
                    row(at.share(1.2f), typed.share()), problem, go,
                )
            }))
        }

        fun refresh() {
            code.visibility = if (model.code.isEmpty()) View.GONE else View.VISIBLE
            code.text = model.code
            show.visibility = if (model.code.isEmpty()) View.VISIBLE else View.GONE
            about.visibility = code.visibility
            about.text = (if (model.joined.isEmpty()) "Works for 5 minutes, for as many devices as you like." else "Paired with ${model.joined}. Type it on the next device, or close this.") + (if (model.address.isEmpty()) "" else " If that device asks for an address, it's ${model.address}.")
            problem.text = model.problem
            problem.visibility = if (model.problem.isEmpty()) View.GONE else View.VISIBLE
            go.text = if (model.joining) "Pairing" else "Pair"
            go.on(!model.joining)
            if (seen != model.strangers) {
                seen = model.strangers
                p.fill(near, model.strangers.take(3).map { s -> p.button(s.name) { at.setText(s.at); typed.requestFocus() } }, 8)
                if (at.text.isEmpty()) model.strangers.singleOrNull { it.pairing }?.let { at.setText(it.at) }
            }
            near.visibility = if (model.strangers.isEmpty()) View.GONE else View.VISIBLE
        }
    }
}
