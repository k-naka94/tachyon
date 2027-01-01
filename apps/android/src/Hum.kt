package io.github.knaka94.tachyon

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Handler
import android.os.Looper
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs

/** The app's sounds, mixed with whatever else is playing and quiet when the phone is silenced. */
class Hum(private val context: Context) {
    private val memory = context.getSharedPreferences("look", Context.MODE_PRIVATE)
    private val system = context.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val loops: List<AudioTrack?> = listOf("orbit-light", "orbit-heavy", "pull").map { load(it, true) }
    private val notes = Clip.entries.associateWith { load(it.name.lowercase(), false) }
    private val now = FloatArray(3)
    private val want = FloatArray(3)
    private var bend = 0.75f
    private var level = 0.0
    private var rise = 0.0
    private var audible = false
    private var weight = 0.0
    private var gliding = false

    var on = memory.getBoolean("sound", true)
        set(value) {
            field = value
            memory.edit().putBoolean("sound", value).apply()
            if (!value) notes.values.forEach { it?.pause() }
            tune()
        }

    private val allowed get() = on && system.ringerMode == AudioManager.RINGER_MODE_NORMAL

    private fun load(name: String, loop: Boolean): AudioTrack? = try {
        val all = context.assets.open("sounds/$name.wav").use { it.readBytes() }
        val b = ByteBuffer.wrap(all).order(ByteOrder.LITTLE_ENDIAN)
        var at = 12
        while (String(all, at, 4, Charsets.US_ASCII) != "data") at += 8 + b.getInt(at + 4)
        val size = b.getInt(at + 4)
        AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_GAME).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
            .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(b.getInt(24)).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(AudioTrack.MODE_STATIC).setBufferSizeInBytes(size).build().apply {
                write(all, at + 8, size)
                if (loop) { setLoopPoints(0, size / 4, -1); setVolume(0f) } else setVolume(0.62f)
            }
    } catch (_: Exception) { null }

    fun play(clip: Clip) {
        if (!allowed) return
        notes[clip]?.run { try { if (playState != AudioTrack.PLAYSTATE_STOPPED) stop(); reloadStaticData(); play() } catch (_: IllegalStateException) {} }
    }

    /** `weight` is 0 for an empty orbit and 1 for a full one. */
    fun orbit(audible: Boolean, weight: Double) {
        if (audible == this.audible && weight == this.weight) return
        this.audible = audible; this.weight = weight
        tune()
    }

    /** The layer that builds up during a longer transfer: how loud, and how far it has risen. */
    fun pull(level: Double, rise: Double) {
        if (level > 0) this.rise = rise
        this.level = level
        tune()
    }

    private fun tune() {
        val orbit = allowed && audible
        want[0] = if (orbit) ((1 - weight * 0.6) * 0.17).toFloat() else 0f
        want[1] = if (orbit) (weight * 0.20).toFloat() else 0f
        want[2] = if (allowed) (level * 0.20).toFloat() else 0f
        if (!gliding) { gliding = true; main.post(::glide) }
    }

    private fun glide() {
        var moving = false
        val goal = (0.75 + 0.25 * rise).toFloat()
        bend = if (now[2] < 0.001f) goal else bend + (goal - bend) * 0.06f
        for (i in 0..2) {
            val track = loops[i] ?: continue
            val next = now[i] + (want[i] - now[i]) * 0.06f
            now[i] = if (abs(want[i] - next) < 0.0005f) want[i] else next
            if (now[i] != want[i]) moving = true
            try {
                if (now[i] > 0 && track.playState != AudioTrack.PLAYSTATE_PLAYING) track.play()
                if (i == 2) track.playbackRate = (track.sampleRate * bend).toInt()
                track.setVolume(now[i])
                if (now[i] == 0f && track.playState == AudioTrack.PLAYSTATE_PLAYING) track.pause()
            } catch (_: IllegalStateException) { /* The phone took the sound away. Silence is fine. */ }
        }
        if (moving || level > 0) main.postDelayed(::glide, 33) else gliding = false
    }
}
