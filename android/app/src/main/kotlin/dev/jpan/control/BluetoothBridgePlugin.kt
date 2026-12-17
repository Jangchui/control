package dev.jpan.control

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Native Android Bluetooth RFCOMM bridge for encrypted fallback connectivity
 * and pair-only proximity identification.
 */
class BluetoothBridgePlugin(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newCachedThreadPool()

    private var frameSink: EventChannel.EventSink? = null
    private var serverSocket: BluetoothServerSocket? = null
    private var activeSocket: BluetoothSocket? = null
    private var outputStream: DataOutputStream? = null

    fun attachSink(sink: EventChannel.EventSink?) {
        frameSink = sink
    }

    private fun adapter(): BluetoothAdapter? {
        val mgr = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        return mgr?.adapter
    }

    fun hasConnectPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED
    }

    @SuppressLint("MissingPermission")
    fun getStatus(): Map<String, Any?> {
        val bt = adapter() ?: return mapOf(
            "supported" to false,
            "enabled" to false,
            "connected" to false,
            "bondedDevices" to emptyList<Map<String, Any?>>()
        )
        val enabled = bt.isEnabled
        val bonded = if (enabled && hasConnectPermission()) {
            bt.bondedDevices.orEmpty().map { dev ->
                mapOf(
                    "name" to (dev.name ?: "Bluetooth Device"),
                    "address" to dev.address,
                    "bonded" to true
                )
            }
        } else {
            emptyList()
        }
        val localName = if (hasConnectPermission()) bt.name else null
        val remoteAddr = if (activeSocket?.isConnected == true) {
            activeSocket?.remoteDevice?.address
        } else {
            null
        }
        return mapOf(
            "supported" to true,
            "enabled" to enabled,
            "connected" to (activeSocket?.isConnected == true),
            "localAddress" to null,
            "localName" to localName,
            "connectedAddress" to remoteAddr,
            "bondedDevices" to bonded
        )
    }

    @SuppressLint("MissingPermission")
    fun startServer(uuidStr: String): Boolean {
        val bt = adapter() ?: return false
        if (!bt.isEnabled || !hasConnectPermission()) return false
        return try {
            serverSocket?.close()
            val uuid = UUID.fromString(uuidStr)
            val srv = bt.listenUsingRfcommWithServiceRecord("ControlBridge", uuid)
            serverSocket = srv
            ioExecutor.execute {
                try {
                    val client = srv.accept()
                    attachClientSocket(client)
                } catch (_: IOException) {
                }
            }
            true
        } catch (_: IOException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    fun connect(address: String, uuidStr: String): Boolean {
        val bt = adapter() ?: return false
        if (!bt.isEnabled || !hasConnectPermission()) return false
        return try {
            disconnect()
            val device = bt.getRemoteDevice(address)
            val socket = device.createRfcommSocketToServiceRecord(UUID.fromString(uuidStr))
            bt.cancelDiscovery()
            socket.connect()
            attachClientSocket(socket)
            true
        } catch (_: IOException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    fun sendFrame(bytes: ByteArray): Boolean {
        val out = outputStream ?: return false
        return try {
            synchronized(out) {
                out.writeInt(bytes.size)
                out.write(bytes)
                out.flush()
            }
            true
        } catch (_: IOException) {
            false
        }
    }

    fun disconnect() {
        try {
            outputStream?.close()
        } catch (_: IOException) {
        }
        try {
            activeSocket?.close()
        } catch (_: IOException) {
        }
        outputStream = null
        activeSocket = null
    }

    fun shutdown() {
        disconnect()
        try {
            serverSocket?.close()
        } catch (_: IOException) {
        }
        serverSocket = null
        ioExecutor.shutdownNow()
    }

    private fun attachClientSocket(socket: BluetoothSocket) {
        activeSocket = socket
        outputStream = DataOutputStream(socket.outputStream)
        val input = DataInputStream(socket.inputStream)
        ioExecutor.execute {
            try {
                while (socket.isConnected) {
                    val length = input.readInt()
                    if (length <= 0 || length > 16 * 1024 * 1024) break
                    val payload = ByteArray(length)
                    input.readFully(payload)
                    mainHandler.post {
                        frameSink?.success(payload)
                    }
                }
            } catch (_: IOException) {
            } finally {
                if (activeSocket === socket) {
                    disconnect()
                }
            }
        }
    }
}
