package io.github.knaka94.tachyon

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import java.io.File

/** Ties the window to this phone. It outlives the window, so a transfer carries on without it. */
class Desk : Application() {
    val model = Model()
    lateinit var files: Files; private set
    lateinit var hum: Hum; private set
    private lateinit var ear: WifiManager.MulticastLock
    private val main = Handler(Looper.getMainLooper())
    private val rest = Runnable { if (!active && !model.busy) sleep() }
    private var active = false
    private var holding = false
    /** What the window wants to know. */
    var changed: () -> Unit = {}

    /** What other devices call this phone. */
    var name: String
        get() = getSharedPreferences("look", MODE_PRIVATE).getString("name", null)
            ?: Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)?.ifBlank { null } ?: Build.MODEL
        set(value) {
            val plain = value.trim()
            if (plain.isEmpty() || plain == name) return
            getSharedPreferences("look", MODE_PRIVATE).edit().putString("name", plain).apply()
            if (model.running && !model.busy) wake()
        }

    override fun onCreate() {
        super.onCreate()
        files = Files(this)
        hum = Hum(this)
        ear = getSystemService(WifiManager::class.java).createMulticastLock("tachyon").apply { setReferenceCounted(false) }
        files.sweep()
        model.play = hum::play
        model.pull = hum::pull
        model.save = files::save
        model.release = { files.tidy(model.stage.paths) }
        model.changed = ::refresh
    }

    private fun wake() {
        // Needed to hear other devices announce themselves on Wi-Fi.
        ear.acquire()
        model.start(File(filesDir, "settings"), files.inbox, name)
    }

    private fun sleep() { model.stop(); if (ear.isHeld) ear.release() }

    fun active(on: Boolean) {
        active = on
        main.removeCallbacks(rest)
        if (on) { if (!model.running) wake() } else main.postDelayed(rest, 60_000)
        refresh()
    }

    private fun refresh() {
        hum.orbit(active, model.weight)
        if (model.busy != holding) {
            holding = model.busy
            val hold = Intent(this, Hold::class.java)
            // A phone only allows this while the app is open. The transfer itself doesn't depend on it.
            if (holding) try { startForegroundService(hold) } catch (_: IllegalStateException) {} else {
                stopService(hold)
                if (!active) { main.removeCallbacks(rest); main.postDelayed(rest, 60_000) }
            }
        }
        changed()
    }
}

/** Keeps a transfer going while the person uses another app. */
class Hold : Service() {
    private var awake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, id: Int): Int {
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("going", "Transfers", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, Main::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        val note = Notification.Builder(this, "going").setSmallIcon(R.drawable.note).setContentTitle("Tachyon is sending or receiving").setContentIntent(open).setOngoing(true).build()
        try { startForeground(1, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) } catch (_: IllegalStateException) { stopSelf(); return START_NOT_STICKY }
        if (awake == null) {
            awake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tachyon:transfer").apply { acquire(6 * 3600_000L) }
            @Suppress("DEPRECATION")
            wifi = getSystemService(WifiManager::class.java).createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "tachyon").apply { acquire() }
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(id: Int, type: Int) = stopSelf()

    override fun onDestroy() {
        awake?.let { if (it.isHeld) it.release() }
        wifi?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }
}
