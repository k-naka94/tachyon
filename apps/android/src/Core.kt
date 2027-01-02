package io.github.knaka94.tachyon

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class Device(val id: String, val name: String, val near: Boolean)
/** How one device is doing, when sending to several. */
data class Part(val name: String, val state: String, val percent: Int)
data class Stranger(val name: String, val at: String, val pairing: Boolean)

/** Something the core says. `crates/bridge/src/lib.rs` lists what each kind carries. */
class Event(private val o: JSONObject) {
    val kind: String = o.optString("is")
    fun text(key: String): String = if (o.isNull(key)) "" else o.optString(key)
    fun whole(key: String): Long = o.optLong(key)
    fun part(key: String): Double = o.optDouble(key, 0.0)
    fun list(key: String): List<String> = o.optJSONArray(key)?.let { a -> List(a.length()) { a.getString(it) } } ?: emptyList()
    private fun <T> each(key: String, make: (JSONObject) -> T): List<T> =
        o.optJSONArray(key)?.let { a -> List(a.length()) { make(a.getJSONObject(it)) } } ?: emptyList()
    val paired get() = each("paired") { Device(it.getString("id"), it.getString("name"), it.getBoolean("near")) }
    val parts get() = each("parts") { Part(it.getString("name"), it.getString("state"), it.getInt("percent")) }
    val others get() = each("others") { Stranger(it.getString("name"), it.getString("at"), it.getBoolean("pairing")) }
}

/** The shared Rust core: networking, security and files. `heard` is called on its own threads. */
class Core(settings: File, folder: File, name: String, private val heard: (Event) -> Unit) {
    private val lock = Any()
    private var at = 0L

    init {
        val config = JSONObject().put("settings", settings.path).put("folder", folder.path).put("name", name)
        val made = open(config.toString().toByteArray())
        synchronized(lock) { at = made }
    }

    val alive get() = synchronized(lock) { at != 0L }

    fun run(command: String, vararg more: Pair<String, Any>): Boolean {
        val o = JSONObject().put("do", command)
        for ((key, value) in more) o.put(key, if (value is List<*>) JSONArray(value) else value)
        return synchronized(lock) { at != 0L && tell(at, o.toString().toByteArray()) }
    }

    fun stop() {
        val old = synchronized(lock) { at.also { at = 0L } }
        if (old != 0L) shut(old)
    }

    /** Called from C. */
    @Suppress("unused")
    private fun hear(bytes: ByteArray) {
        val event = try { Event(JSONObject(String(bytes))) } catch (_: org.json.JSONException) { return }
        heard(event)
    }

    private external fun open(config: ByteArray): Long
    private external fun tell(at: Long, command: ByteArray): Boolean
    private external fun shut(at: Long)

    private companion object { init { System.loadLibrary("tachyon") } }
}
