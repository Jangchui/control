package dev.jpan.control

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.projection.MediaProjectionManager
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val nativeChannelName = "control.bridge/native"
    private val networkChannelName = "control.bridge/network"
    private val bluetoothFrameChannelName = "control.bridge/bluetooth_frames"
    private val hardwareEventChannelName = "control.bridge/hardware_events"
    private val mediaProjectionRequestCode = 45822
    private val runtimePermissionRequestCode = 45823

    private var pendingMirrorResult: MethodChannel.Result? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var networkSink: EventChannel.EventSink? = null
    private var hardwareEventSink: EventChannel.EventSink? = null
    private var hardwareSyncActive: Boolean = false
    private var lastObservedVolume: Int = -1
    private var lastRockerKeyMs: Long = 0L
    private var volumeReceiver: BroadcastReceiver? = null
    private var notifControlReceiver: BroadcastReceiver? = null
    private var mediaSession: MediaSession? = null
    private var wifiCallback: ConnectivityManager.NetworkCallback? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private lateinit var bluetoothBridge: BluetoothBridgePlugin

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bluetoothBridge = BluetoothBridgePlugin(applicationContext)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, networkChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    networkSink = events
                    registerWifiCallback()
                    events?.success(readWifiStateMap())
                }

                override fun onCancel(arguments: Any?) {
                    networkSink = null
                    unregisterWifiCallback()
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, bluetoothFrameChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    bluetoothBridge.attachSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    bluetoothBridge.attachSink(null)
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, hardwareEventChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    hardwareEventSink = events
                    updateHardwareHooks()
                }

                override fun onCancel(arguments: Any?) {
                    hardwareEventSink = null
                    updateHardwareHooks()
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, nativeChannelName)
            .setMethodCallHandler { call, result ->
                val args = call.arguments as? Map<*, *>
                when (call.method) {
                    "checkPermissions" -> {
                        result.success(buildPermissionMap())
                    }
                    "requestPermissions" -> {
                        val needed = mutableListOf<String>()
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                                PackageManager.PERMISSION_GRANTED
                        ) {
                            needed.add(Manifest.permission.POST_NOTIFICATIONS)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) !=
                                PackageManager.PERMISSION_GRANTED
                            ) {
                                needed.add(Manifest.permission.BLUETOOTH_CONNECT)
                            }
                            if (checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) !=
                                PackageManager.PERMISSION_GRANTED
                            ) {
                                needed.add(Manifest.permission.BLUETOOTH_SCAN)
                            }
                        }
                        if (needed.isNotEmpty()) {
                            pendingPermissionResult = result
                            requestPermissions(needed.toTypedArray(), runtimePermissionRequestCode)
                        } else {
                            result.success(buildPermissionMap())
                        }
                    }
                    "network.getWifiState" -> {
                        result.success(readWifiStateMap())
                    }
                    "background.setService" -> {
                        val active = (args?.get("active") as? Boolean) ?: false
                        val title = (args?.get("title") as? String) ?: "Control Active"
                        val statusText = (args?.get("statusText") as? String) ?: ""
                        ControlBackgroundService.update(applicationContext, active, title, statusText)
                        result.success(null)
                    }
                    "bluetooth.getStatus" -> {
                        result.success(bluetoothBridge.getStatus())
                    }
                    "bluetooth.startServer" -> {
                        val uuid = (args?.get("uuid") as? String) ?: ""
                        result.success(bluetoothBridge.startServer(uuid))
                    }
                    "bluetooth.connect" -> {
                        val address = (args?.get("address") as? String) ?: ""
                        val uuid = (args?.get("uuid") as? String) ?: ""
                        Thread {
                            val ok = bluetoothBridge.connect(address, uuid)
                            mainHandler.post { result.success(ok) }
                        }.start()
                    }
                    "bluetooth.sendFrame" -> {
                        val bytes = args?.get("bytes") as? ByteArray
                        result.success(if (bytes != null) bluetoothBridge.sendFrame(bytes) else false)
                    }
                    "bluetooth.disconnect" -> {
                        bluetoothBridge.disconnect()
                        result.success(null)
                    }
                    "media.command" -> {
                        val action = args?.get("action") as? String
                        dispatchMediaAction(action)
                        result.success(null)
                    }
                    "device.volume" -> {
                        val level = (args?.get("level") as? Number)?.toFloat()?.coerceIn(0f, 1f) ?: 0.5f
                        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val maxVol = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        audio.setStreamVolume(
                            AudioManager.STREAM_MUSIC,
                            (level * maxVol).roundToInt(),
                            0
                        )
                        result.success(null)
                    }
                    "mirror.start" -> {
                        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                        pendingMirrorResult = result
                        @Suppress("DEPRECATION")
                        startActivityForResult(mgr.createScreenCaptureIntent(), mediaProjectionRequestCode)
                    }
                    "mirror.stop" -> {
                        result.success(null)
                    }
                    "hardware.setSyncActive" -> {
                        hardwareSyncActive = (args?.get("active") as? Boolean) ?: false
                        updateHardwareHooks()
                        result.success(null)
                    }
                    else -> result.success(null)
                }
            }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (hardwareSyncActive && event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            when (event.keyCode) {
                KeyEvent.KEYCODE_VOLUME_UP -> {
                    lastRockerKeyMs = SystemClock.uptimeMillis()
                    emitHardwareEvent("volume", "volumeUp", readNormalizedMusicVolume())
                }
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    lastRockerKeyMs = SystemClock.uptimeMillis()
                    emitHardwareEvent("volume", "volumeDown", readNormalizedMusicVolume())
                }
                KeyEvent.KEYCODE_VOLUME_MUTE -> {
                    emitHardwareEvent("media", "mute")
                }
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
                KeyEvent.KEYCODE_MEDIA_PLAY,
                KeyEvent.KEYCODE_MEDIA_PAUSE,
                KeyEvent.KEYCODE_HEADSETHOOK -> {
                    emitHardwareEvent("media", "playPause")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_NEXT -> {
                    emitHardwareEvent("media", "next")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_PREVIOUS -> {
                    emitHardwareEvent("media", "previous")
                    return true
                }
                KeyEvent.KEYCODE_MEDIA_STOP -> {
                    emitHardwareEvent("media", "stop")
                    return true
                }
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onDestroy() {
        unregisterHardwareHooks()
        unregisterWifiCallback()
        if (::bluetoothBridge.isInitialized) {
            bluetoothBridge.shutdown()
        }
        super.onDestroy()
    }

    private fun registerWifiCallback() {
        if (wifiCallback != null) return
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                emitWifiState()
            }

            override fun onLost(network: Network) {
                emitWifiState()
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                emitWifiState()
            }
        }
        wifiCallback = cb
        cm.registerNetworkCallback(request, cb)
    }

    private fun unregisterWifiCallback() {
        val cb = wifiCallback ?: return
        wifiCallback = null
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        try {
            cm.unregisterNetworkCallback(cb)
        } catch (_: IllegalArgumentException) {
        }
    }

    private fun updateHardwareHooks() {
        if (hardwareSyncActive && hardwareEventSink != null) {
            registerHardwareHooks()
        } else {
            unregisterHardwareHooks()
        }
    }

    private fun registerHardwareHooks() {
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        lastObservedVolume = audio.getStreamVolume(AudioManager.STREAM_MUSIC)

        if (volumeReceiver == null) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (!hardwareSyncActive || intent?.action != "android.media.VOLUME_CHANGED_ACTION") {
                        return
                    }
                    val stream = intent.getIntExtra("android.media.EXTRA_VOLUME_STREAM_TYPE", -1)
                    if (stream != AudioManager.STREAM_MUSIC) return
                    val newVol = intent.getIntExtra("android.media.EXTRA_VOLUME_STREAM_VALUE", -1)
                    if (newVol < 0) return

                    val prevVol = lastObservedVolume
                    lastObservedVolume = newVol
                    if (SystemClock.uptimeMillis() - lastRockerKeyMs < 250) {
                        return
                    }
                    if (prevVol >= 0 && newVol != prevVol) {
                        val action = if (newVol > prevVol) "volumeUp" else "volumeDown"
                        emitHardwareEvent("volume", action, readNormalizedMusicVolume())
                    }
                }
            }
            volumeReceiver = receiver
            val filter = IntentFilter("android.media.VOLUME_CHANGED_ACTION")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(receiver, filter)
            }
        }

        if (notifControlReceiver == null) {
            val ctrlReceiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (intent?.action != ControlBackgroundService.ACTION_NOTIFICATION_CONTROL) {
                        return
                    }
                    val type = intent.getStringExtra(ControlBackgroundService.EXTRA_CONTROL_TYPE)
                        ?: return
                    val action = intent.getStringExtra(ControlBackgroundService.EXTRA_CONTROL_ACTION)
                        ?: return
                    emitHardwareEvent(type, action)
                }
            }
            notifControlReceiver = ctrlReceiver
            val ctrlFilter = IntentFilter(ControlBackgroundService.ACTION_NOTIFICATION_CONTROL)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(ctrlReceiver, ctrlFilter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(ctrlReceiver, ctrlFilter)
            }
        }

        if (mediaSession == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            val session = MediaSession(applicationContext, "ControlMediaSync")
            session.setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    emitHardwareEvent("media", "playPause")
                }

                override fun onPause() {
                    emitHardwareEvent("media", "playPause")
                }

                override fun onSkipToNext() {
                    emitHardwareEvent("media", "next")
                }

                override fun onSkipToPrevious() {
                    emitHardwareEvent("media", "previous")
                }

                override fun onStop() {
                    emitHardwareEvent("media", "stop")
                }
            })
            val actions = PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_PLAY or
                PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                PlaybackState.ACTION_STOP
            session.setPlaybackState(
                PlaybackState.Builder()
                    .setActions(actions)
                    .setState(PlaybackState.STATE_PAUSED, 0L, 1f)
                    .build()
            )
            session.isActive = true
            mediaSession = session
        }
    }

    private fun unregisterHardwareHooks() {
        val receiver = volumeReceiver
        if (receiver != null) {
            volumeReceiver = null
            try {
                unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {
            }
        }
        val ctrlReceiver = notifControlReceiver
        if (ctrlReceiver != null) {
            notifControlReceiver = null
            try {
                unregisterReceiver(ctrlReceiver)
            } catch (_: IllegalArgumentException) {
            }
        }
        val session = mediaSession
        if (session != null) {
            mediaSession = null
            try {
                session.isActive = false
                session.release()
            } catch (_: RuntimeException) {
            }
        }
    }

    private fun readNormalizedMusicVolume(): Double {
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val cur = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        return (cur.toDouble() / max.toDouble()).coerceIn(0.0, 1.0)
    }

    private fun emitHardwareEvent(type: String, action: String, level: Double? = null) {
        val payload = mutableMapOf<String, Any>(
            "type" to type,
            "action" to action,
        )
        if (level != null) {
            payload["level"] = level
        }
        mainHandler.post {
            hardwareEventSink?.success(payload)
        }
    }

    private fun emitWifiState() {
        val payload = readWifiStateMap()
        mainHandler.post {
            networkSink?.success(payload)
        }
    }

    @Suppress("DEPRECATION")
    private fun readWifiStateMap(): Map<String, Any?> {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val active = cm.activeNetwork
        val caps = if (active != null) cm.getNetworkCapabilities(active) else null
        val wifiConnected = caps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        var ssid: String? = null
        if (wifiConnected) {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            val raw = wm.connectionInfo?.ssid?.trim()?.removePrefix("\"")?.removeSuffix("\"")
            if (!raw.isNullOrEmpty() && raw != "<unknown ssid>") {
                ssid = raw
            }
        }
        return mapOf(
            "connected" to wifiConnected,
            "ssid" to ssid
        )
    }

    private fun buildPermissionMap(): Map<String, Boolean> {
        val notificationsGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        val bluetoothGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        return mapOf(
            "localNetwork" to true,
            "accessibility" to false,
            "notifications" to notificationsGranted,
            "screenCapture" to false,
            "bluetooth" to bluetoothGranted,
        )
    }

    private fun dispatchMediaAction(action: String?) {
        val keyCode = when (action) {
            "playPause" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            "stop" -> KeyEvent.KEYCODE_MEDIA_STOP
            "mute" -> KeyEvent.KEYCODE_VOLUME_MUTE
            "volumeUp" -> KeyEvent.KEYCODE_VOLUME_UP
            "volumeDown" -> KeyEvent.KEYCODE_VOLUME_DOWN
            else -> return
        }
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, keyCode))
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == runtimePermissionRequestCode) {
            pendingPermissionResult?.success(buildPermissionMap())
            pendingPermissionResult = null
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == mediaProjectionRequestCode) {
            pendingMirrorResult?.success(resultCode == Activity.RESULT_OK && data != null)
            pendingMirrorResult = null
        }
    }
}
