package io.github.knaka94.tachyon

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

enum class Clip { SEND, DONE, BACK, OFFER }

/** What the window knows and does. Everything here runs on the main thread. */
class Model {
    class Shown(val tile: Tile, val mine: Boolean, val at: Int, val of: Int)

    val stage = Stage()
    var devices: List<Device> = emptyList(); private set
    var strangers: List<Stranger> = emptyList(); private set
    /** The ids of the chosen devices. */
    var to: List<String> = emptyList(); private set
    private var parts: List<Part> = emptyList()
    /** Who paired last while a code was showing. */
    var joined = ""; private set
    var note = ""; private set
    private var left = 0L
    private val offers = mutableListOf<Event>()
    var arrived = false; private set
    private var arrivedFrom = ""
    var receiving = false; private set
    /** True while finished files are being moved to Downloads. */
    var saving = false; private set
    var percent = -1; private set
    private var speed = ""
    private var sentTo = ""
    /** Who we lost touch with in the middle of a transfer. */
    var lost = ""; private set
    var shown: Shown? = null; private set
    var pairing = false; private set
    var code = ""; private set
    var address = ""; private set
    var problem = ""; private set
    var joining = false; private set

    /** Called whenever something the window shows may have changed. */
    var changed: () -> Unit = {}
    var play: (Clip) -> Unit = {}
    var pull: (Double, Double) -> Unit = { _, _ -> }
    /** Moves received files to where the person finds them, then calls back with what to show. */
    var save: (List<String>, (List<Item>, Boolean) -> Unit) -> Unit = { _, done -> done(emptyList(), true) }
    var release: () -> Unit = {}

    private var core: Core? = null
    private val line = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var run = 0
    private val waits = HashMap<String, Runnable>()
    private var lostAt = 0L

    val targets get() = devices.filter { it.id in to }
    val target get() = targets.firstOrNull()
    val who get() = if (targets.size > 1) "${targets.size} devices" else target?.name ?: "the other device"
    val offer get() = offers.firstOrNull()
    val running get() = core != null
    val busy get() = stage.phase == Stage.Phase.FLIGHT || receiving || saving || offer != null
    val canSend get() = target != null && stage.count > 0 && !receiving && stage.phase == Stage.Phase.HOLD
    val weight get() = when {
        lost.isNotEmpty() -> 0.0
        receiving || stage.phase == Stage.Phase.FLIGHT -> 1.0
        stage.count > 0 -> minOf(1.0, 0.5 + stage.count * 0.05)
        else -> 0.0
    }

    // The core. It starts and stops away from the main thread, one after the other.

    fun start(settings: File, folder: File, name: String) {
        stop()
        val turn = ++run
        line.execute {
            val made = Core(settings, folder, name) { event -> main.post { if (run == turn) heard(event) } }
            main.post { if (run == turn && made.alive) { core = made; changed() } else line.execute { made.stop() } }
        }
    }

    fun stop() {
        run++
        core?.let { old -> line.execute { old.stop() } }
        core = null
        offers.clear()
        stage.calling = false
        if (stage.phase == Stage.Phase.FLIGHT && stage.progress < 1) {
            stage.reply(false)
            say("That stopped when you left Tachyon. Send it again to carry on.", false)
        } else if (receiving) say("That stopped when you left Tachyon. It carries on if they send it again.", false)
        found()
        pull(0.0, 0.0)
        receiving = false
        stage.progress = -1.0
        left = 0
        strangers = emptyList()
        code = ""
        devices = devices.map { it.copy(near = false) }
        changed()
    }

    private fun after(seconds: Double, key: String, action: () -> Unit) {
        cancel(key)
        val job = Runnable { waits.remove(key); action(); changed() }
        waits[key] = job
        main.postDelayed(job, (seconds * 1000).toLong())
    }

    private fun cancel(key: String) { waits.remove(key)?.let(main::removeCallbacks) }

    fun say(text: String, briefly: Boolean = true) {
        note = text
        cancel("note")
        if (briefly && text.isNotEmpty()) after(5.0, "note") { note = "" }
        changed()
    }

    // Adding and sending

    fun add(items: List<Item>, from: Pair<Double, Double>? = null) {
        if (items.isEmpty()) return say("There is nothing to add there.")
        if (!stage.add(items, from)) return say("Let this one finish first.")
        sentTo = ""
        putAway()
        say("")
    }

    fun choose(device: Device) { to = listOf(device.id); changed() }

    /** Adds a device to the chosen ones or takes it out. One always stays. */
    fun toggle(device: Device) {
        if (device.id !in to) to = to + device.id else if (targets.size > 1) to = to - device.id
        changed()
    }

    fun send() {
        if (stage.phase != Stage.Phase.HOLD || stage.count == 0) return
        if (target == null) return pair(true)
        if (core?.run("send", "to" to targets.map { it.id }, "paths" to stage.paths) != true) return say("Tachyon isn't ready yet. Try again in a moment.")
        left = 0
        parts = emptyList()
        found()
        resetSpeed()
        shown = null
        stage.reading = false
        stage.send()
        play(Clip.SEND)
        say("")
    }

    fun cancelSend() { if (stage.phase == Stage.Phase.FLIGHT) core?.run("cancel") }

    fun decide(yes: Boolean) {
        val offer = offer ?: return
        core?.run("answer", "offer" to offer.whole("offer"), "accept" to yes)
        if (yes) { found(); resetSpeed(); receiving = true; putAway() }
        offers.removeAt(0)
        stage.calling = offers.isNotEmpty()
        changed()
    }

    /** Clears what arrived from the window. The files stay where they were saved. */
    fun putAway() {
        arrived = false
        if (shown?.mine == false) closePreview()
        stage.forget()
        changed()
    }

    // Pairing

    fun pair(open: Boolean) {
        pairing = open
        if (!open) {
            if (code.isNotEmpty()) core?.run("hide_code")
            code = ""; problem = ""; joining = false; joined = ""
        }
        changed()
    }

    fun showCode() {
        problem = if (core?.run("show_code") == true) "" else "Tachyon isn't ready yet. Try again in a moment."
        changed()
    }

    fun join(at: String, code: String) {
        if (joining) return
        joining = core?.run("pair", "at" to at, "code" to code) == true
        problem = if (joining) "" else "Tachyon isn't ready yet. Try again in a moment."
        changed()
    }

    fun forget(device: Device) { core?.run("forget", "id" to device.id) }

    // The big preview

    fun show(tile: Tile, mine: Boolean) {
        val all = if (mine) stage.tiles else stage.landed
        val at = all.indexOf(tile)
        if (at < 0) return closePreview()
        shown = Shown(tile, mine, at, all.size)
        stage.reading = true
        changed()
    }

    fun turn(by: Int) {
        val s = shown ?: return
        val all = if (s.mine) stage.tiles else stage.landed
        if (all.size > 1) show(all[Math.floorMod(s.at + by, all.size)], s.mine)
    }

    fun closePreview() { shown = null; stage.reading = false; changed() }

    fun removeShown() {
        val s = shown ?: return
        if (!s.mine) return
        closePreview()
        stage.remove(s.tile)
        changed()
    }

    fun swapShown(items: List<Item>) {
        val s = shown ?: return
        val item = items.firstOrNull() ?: return
        if (stage.swap(s.tile, item)) show(s.tile, true) else { closePreview(); say("${item.name} is already here.") }
    }

    fun tap(x: Double, y: Double) {
        stage.onCross(x, y)?.let { stage.remove(it); return changed() }
        stage.arrivalAt(x, y)?.let { return show(it, false) }
        stage.tap(x, y)?.let { show(it, true) }
    }

    // Words

    companion object {
        fun size(bytes: Long): String {
            var n = bytes.toDouble()
            if (n < 1000) return "$bytes bytes"
            for (unit in listOf("KB", "MB", "GB")) { n /= 1000; if (n < 1000) return String.format(Locale.US, "%.1f %s", n, unit) }
            return String.format(Locale.US, "%.1f TB", n / 1000)
        }

        fun about(offer: Event): String {
            val names = offer.list("names"); val top = offer.whole("top_level"); val files = offer.whole("files")
            val first = if (top == 1L) names.firstOrNull() ?: "" else names.take(3).joinToString(", ")
            val more = if (top > 3) " and ${top - 3} more" else ""
            return first + more + "\n" + (if (files == 1L) "1 file" else "$files files") + ", " + size(offer.whole("bytes"))
        }
    }

    val status: String
        get() {
            val pace = "${maxOf(0, percent)}%" + (if (speed.isEmpty()) "" else ", $speed")
            if (lost.isNotEmpty()) return if (receiving) "Nothing is lost. It carries on when $lost is back." else "Nothing is lost. Trying to reach $lost again."
            if (note.isNotEmpty()) return note
            if (saving) return "Saving to Downloads"
            if (receiving) return if (percent >= 0) "Receiving, $pace" else "Receiving"
            if (stage.phase == Stage.Phase.FLIGHT) return when (stage.answer) {
                Stage.Answer.NO -> "Everything is back."
                Stage.Answer.YES -> if (parts.size > 1) parts.joinToString(", ") { "${it.name}: ${word(it)}" } else if (stage.progress >= 1) "Finishing up on $who" else "Sending, $pace"
                Stage.Answer.NONE -> if (left > 0) "Waiting for $who, $left s" else "Reaching $who"
            }
            if (arrived) return "Saved in Downloads, under Tachyon"
            return if (stage.count > 0) stage.summary else "Add or paste something to send"
        }

    private fun word(part: Part) = when (part.state) {
        "sending" -> "${part.percent}%"
        "sent" -> "done"
        "no_answer" -> "no answer"
        "no_space" -> "no space"
        "lost" -> "reconnecting"
        "waiting", "reaching", "declined" -> part.state
        else -> "couldn't send"
    }

    val title: String
        get() = when {
            offer != null || pairing -> ""
            lost.isNotEmpty() -> "Lost the connection to $lost"
            sentTo.isNotEmpty() && stage.count == 0 -> "It's all on $sentTo"
            arrived -> "From $arrivedFrom"
            stage.count == 0 && stage.phase == Stage.Phase.HOLD && !receiving && !saving -> "Ready when you are"
            else -> ""
        }

    private fun resetSpeed() { speed = ""; percent = -1 }

    private fun moved(e: Event) {
        if (lost.isNotEmpty()) { found(); say("Back on. Carrying on from where it stopped.") }
        speed = if (e.whole("speed") > 0) size(e.whole("speed")) + "/s" else ""
        pull(e.part("pull"), e.part("rise"))
        stage.progress = if (e.whole("total") > 0) e.whole("done").toDouble() / e.whole("total") else 1.0
        percent = (stage.progress * 100).toInt()
    }

    /** A dropped connection: said at once, heard once, and plain to see until it is over. */
    private fun dropped(who: String) {
        if (lost.isNotEmpty()) return
        lost = who
        lostAt = SystemClock.elapsedRealtime()
        stage.lost = true
        speed = ""
        say("")
        pull(0.0, 0.0)
        play(Clip.BACK)
    }

    private fun found() { lost = ""; stage.lost = false; cancel("gaveUp") }

    private fun count() {
        after(1.0, "left") { if (left > 1 && stage.phase == Stage.Phase.FLIGHT && stage.answer == Stage.Answer.NONE) { left--; count() } }
    }

    // What the core says

    fun heard(e: Event) {
        val flying = stage.phase == Stage.Phase.FLIGHT
        val other = who
        when (e.kind) {
            "devices" -> {
                devices = e.paired
                strangers = e.others
                to = to.filter { id -> devices.any { it.id == id } }
                if (to.isEmpty()) to = listOfNotNull((devices.find { it.near } ?: devices.firstOrNull())?.id)
            }
            "parts" -> if (flying) parts = e.parts
            "trouble" -> say(e.text("text"), false)
            "waiting" -> { left = e.whole("seconds"); count() }
            "sending" -> if (flying) { stage.reply(true); moved(e) }
            "reconnecting" -> if (flying) dropped(other)
            "stalled" -> if (e.text("from").isNotEmpty()) { if (receiving) dropped(e.text("from")) } else if (flying) dropped(other)
            "skipped" -> say("Left out ${e.text("name")}, which is a link or a special file.")
            "sent" -> {
                found()
                stage.reply(true)
                stage.progress = 1.0
                after(0.9, "sent") {
                    sentTo = other
                    stage.clear()
                    resetSpeed()
                    pull(0.0, 0.0)
                    release()
                    play(Clip.DONE)
                    after(3.2, "sentTo") { sentTo = "" }
                }
            }
            "not_sent" -> {
                // Heard already if the connection was lost only a moment ago.
                val already = lost.isNotEmpty() && SystemClock.elapsedRealtime() - lostAt < 2500
                if (flying && stage.answer != Stage.Answer.NO && !already) play(Clip.BACK)
                found()
                pull(0.0, 0.0)
                stage.progress = -1.0
                left = 0
                stage.reply(false)
                say(e.text("text"), false)
                // The next Send is only for those who missed it.
                if (e.text("why") == "some") to = e.list("missing")
            }
            "offer" -> { offers += e; stage.calling = true; play(Clip.OFFER) }
            "withdrawn" -> offers.find { it.whole("offer") == e.whole("offer") }?.let {
                offers -= it
                stage.calling = offers.isNotEmpty()
                say("${it.text("from")} took it back.")
            }
            "receiving" -> { receiving = true; moved(e) }
            "received" -> {
                found()
                pull(0.0, 0.0)
                receiving = false
                saving = true
                stage.progress = -1.0
                resetSpeed()
                closePreview()
                note = ""
                save(e.list("places")) { items, fine ->
                    saving = false
                    arrived = items.isNotEmpty()
                    arrivedFrom = e.text("from")
                    stage.arrive(items)
                    if (fine) play(Clip.DONE) else say("Some files could not be moved to Downloads. They are kept, and Tachyon tries again next time it opens.", false)
                    changed()
                }
            }
            "interrupted" -> if (receiving) {
                // The sender usually comes back by itself, so wait a little before putting it away.
                dropped(e.text("from"))
                after(15.0, "gaveUp") {
                    found()
                    receiving = false
                    stage.progress = -1.0
                    say("The transfer from ${e.text("from")} stopped. It carries on if they send it again.", false)
                }
            }
            "code" -> { code = e.text("code"); address = e.text("address"); after(e.whole("seconds").toDouble(), "code") { if (code.isNotEmpty()) core?.run("hide_code"); code = "" } }
            "code_closed" -> code = ""
            "paired" -> {
                // A code stays on screen, because more devices can use it. Nothing is chosen behind your back.
                if (pairing || to.isEmpty()) to = listOf(e.text("id"))
                if (joining) pair(false) else joined = e.text("name")
                say("Paired with ${e.text("name")}.")
            }
            "not_paired" -> { joining = false; problem = e.text("text") }
        }
        changed()
    }
}
