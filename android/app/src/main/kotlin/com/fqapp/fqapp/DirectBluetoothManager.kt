package com.fqapp.fqapp

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.content.Context
import android.os.Build
import android.os.Handler
import android.util.Base64
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android transport diagnostics for Yeyu's dual connection mode.
 *
 * This class establishes BLE GATT or Classic SPP transports and exposes the
 * discovered Xiaomi service/characteristic layout. It deliberately does NOT
 * claim to authenticate a Xiaomi session: SAR/L1 framing, binding/AuthKey,
 * packet crypto and the RPK interconnect bridge are a separate protocol layer.
 */
internal class DirectBluetoothManager(
    private val context: Context,
    private val main: Handler,
    private val emit: (Map<String, Any?>) -> Unit,
) {
    private var scanCallback: ScanCallback? = null
    private val scanResults = linkedMapOf<String, Map<String, Any?>>()
    private val worker = Executors.newCachedThreadPool()
    @Volatile private var gatt: BluetoothGatt? = null
    @Volatile private var sppSocket: BluetoothSocket? = null
    @Volatile private var sppInput: InputStream? = null
    @Volatile private var sppOutput: OutputStream? = null
    @Volatile private var connectedAddress: String? = null
    @Volatile private var transport: String? = null
    @Volatile private var rxCharacteristic: BluetoothGattCharacteristic? = null
    @Volatile private var txCharacteristic: BluetoothGattCharacteristic? = null
    @Volatile private var connectedGattServices: List<Map<String, Any?>> = emptyList()
    private val sppReadRunning = AtomicBoolean(false)

    @SuppressLint("MissingPermission")
    fun scan(result: MethodChannel.Result) {
        val adapter = bluetoothAdapter()
        if (adapter == null || !adapter.isEnabled) {
            result.error("bluetooth_off", "휴대폰 블루투스를 켜고 다시 검색해 주세요.", null)
            return
        }
        val scanner = adapter.bluetoothLeScanner
        if (scanner == null) {
            result.error("ble_unavailable", "이 휴대폰에서는 BLE 검색을 사용할 수 없습니다.", null)
            return
        }
        stopScan()
        synchronized(scanResults) { scanResults.clear() }
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, scanResult: ScanResult) {
                val device = scanResult.device
                val name = try {
                    device.name ?: scanResult.scanRecord?.deviceName ?: "알 수 없는 기기"
                } catch (_: SecurityException) {
                    scanResult.scanRecord?.deviceName ?: "알 수 없는 기기"
                }
                val record = scanResult.scanRecord
                val item = mapOf<String, Any?>(
                    "name" to name,
                    "address" to device.address,
                    "rssi" to scanResult.rssi,
                    "serviceUuids" to (record?.serviceUuids?.map { it.uuid.toString() } ?: emptyList<String>()),
                    "manufacturerData" to record?.manufacturerSpecificData?.let { data ->
                        (0 until data.size()).associate { index ->
                            data.keyAt(index).toString() to data.valueAt(index).joinToString("") { b -> "%02X".format(b) }
                        }
                    }.orEmpty(),
                )
                synchronized(scanResults) { scanResults[device.address] = item }
            }

            override fun onScanFailed(errorCode: Int) {
                main.post {
                    if (scanCallback === this) scanCallback = null
                    result.error("scan_failed", "BLE 검색 실패 (코드 $errorCode)", null)
                }
            }
        }
        scanCallback = callback
        try {
            scanner.startScan(callback)
        } catch (error: SecurityException) {
            scanCallback = null
            result.error("permission_denied", "블루투스 검색 권한이 없습니다: ${error.message}", null)
            return
        } catch (error: Exception) {
            scanCallback = null
            result.error("scan_failed", error.message, null)
            return
        }
        main.postDelayed({
            if (scanCallback === callback) {
                try { scanner.stopScan(callback) } catch (_: Exception) {}
                scanCallback = null
                val devices = synchronized(scanResults) { scanResults.values.toList() }
                    .sortedByDescending { (it["rssi"] as? Int) ?: -127 }
                result.success(devices)
            }
        }, SCAN_DURATION_MS)
    }

    @SuppressLint("MissingPermission")
    fun connectGatt(address: String, result: MethodChannel.Result) {
        val device = getRemoteDevice(address, result) ?: return
        disconnect()
        val completed = AtomicBoolean(false)
        val connectionTimeout = Runnable {
            if (completed.compareAndSet(false, true)) {
                try { gatt?.disconnect() } catch (_: Exception) {}
                try { gatt?.close() } catch (_: Exception) {}
                gatt = null
                result.error("gatt_timeout", "GATT 연결 또는 서비스 검색 시간이 초과되었습니다.", null)
            }
        }
        main.postDelayed(connectionTimeout, GATT_CONNECT_TIMEOUT_MS)
        val callback = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    g.close()
                    if (gatt === g) gatt = null
                    main.post {
                        main.removeCallbacks(connectionTimeout)
                        if (completed.compareAndSet(false, true)) result.error("gatt_connect_failed", "GATT 연결 실패 (status=$status)", null)
                    }
                    return
                }
                if (newState == BluetoothProfile.STATE_CONNECTED) {
                    if (completed.get()) {
                        try { g.disconnect() } catch (_: Exception) {}
                        try { g.close() } catch (_: Exception) {}
                        return
                    }
                    gatt = g
                    connectedAddress = address
                    transport = "ble"
                    val started = try { g.discoverServices() } catch (_: Exception) { false }
                    if (!started) {
                        main.post {
                            main.removeCallbacks(connectionTimeout)
                            if (completed.compareAndSet(false, true)) result.error("gatt_discovery_start_failed", "GATT 서비스 검색을 시작하지 못했습니다.", null)
                        }
                    }
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    if (gatt === g) {
                        gatt = null
                        rxCharacteristic = null
                        txCharacteristic = null
                        transport = null
                        connectedAddress = null
                    }
                    g.close()
                    emit(mapOf("type" to "disconnected", "transport" to "ble", "address" to address, "status" to status))
                }
            }

            override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
                if (completed.get()) {
                    try { g.disconnect() } catch (_: Exception) {}
                    try { g.close() } catch (_: Exception) {}
                    return
                }
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    main.post {
                        main.removeCallbacks(connectionTimeout)
                        if (completed.compareAndSet(false, true)) result.error("gatt_services_failed", "GATT 서비스 검색 실패 (status=$status)", null)
                    }
                    return
                }
                val services = g.services.map { service ->
                    val characteristics = service.characteristics.map { characteristic ->
                        mapOf(
                            "uuid" to characteristic.uuid.toString(),
                            "properties" to characteristic.properties,
                            "read" to characteristic.supports(BluetoothGattCharacteristic.PROPERTY_READ),
                            "write" to characteristic.supports(BluetoothGattCharacteristic.PROPERTY_WRITE),
                            "writeWithoutResponse" to characteristic.supports(BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE),
                            "notify" to characteristic.supports(BluetoothGattCharacteristic.PROPERTY_NOTIFY),
                            "indicate" to characteristic.supports(BluetoothGattCharacteristic.PROPERTY_INDICATE),
                        )
                    }
                    mapOf("uuid" to service.uuid.toString(), "characteristics" to characteristics)
                }
                connectedGattServices = services
                // UUIDs such as 0000005e-0000-1000-8000-00805f9b34fb place
                // the 16-bit characteristic identifier at the START of the
                // canonical UUID, not at its end. Compare exact UUIDs instead
                // of using endsWith("005e"), which never matches this layout.
                val xiaomiService = g.services.firstOrNull {
                    it.uuid == UUID.fromString("0000fe95-0000-1000-8000-00805f9b34fb")
                }
                val chars = xiaomiService?.characteristics.orEmpty()
                fun isUuid(characteristic: BluetoothGattCharacteristic, shortId: String): Boolean =
                    characteristic.uuid == UUID.fromString("$shortId-0000-1000-8000-00805f9b34fb")

                val char50 = chars.firstOrNull { isUuid(it, "00000050") }
                val char5e = chars.firstOrNull { isUuid(it, "0000005e") }
                val char5f = chars.firstOrNull { isUuid(it, "0000005f") }
                val notifyMask = BluetoothGattCharacteristic.PROPERTY_NOTIFY or BluetoothGattCharacteristic.PROPERTY_INDICATE
                val writeMask = BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE

                // Prefer the conventional Xiaomi FE95 direction (005F notify,
                // 005E write), but validate against the properties reported by
                // Android. This avoids declaring a match based on UUID alone.
                rxCharacteristic = listOfNotNull(char5f, char5e)
                    .firstOrNull { it.properties and notifyMask != 0 }
                txCharacteristic = listOfNotNull(char5e, char5f)
                    .firstOrNull { it.properties and writeMask != 0 }
                val probe = char50

                // Subscribe every FE95 data characteristic that advertises
                // notifications/indications. Some firmware exposes both.
                val notifyChars = listOfNotNull(rxCharacteristic)
                notifyChars.forEach { characteristic ->
                    try {
                        g.setCharacteristicNotification(characteristic, true)
                        val descriptor = characteristic.getDescriptor(CCCD_UUID)
                        if (descriptor != null) {
                            val value = if (characteristic.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE != 0)
                                BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
                            else BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                            if (Build.VERSION.SDK_INT >= 33) {
                                g.writeDescriptor(descriptor, value)
                            } else {
                                @Suppress("DEPRECATION")
                                descriptor.value = value
                                @Suppress("DEPRECATION")
                                g.writeDescriptor(descriptor)
                            }
                        }
                    } catch (error: Exception) {
                        emit(mapOf(
                            "type" to "gattNotificationSetupError",
                            "characteristic" to characteristic.uuid.toString(),
                            "message" to (error.message ?: "notification setup failed")
                        ))
                    }
                }
                val matched = xiaomiService != null && rxCharacteristic != null && txCharacteristic != null
                val payload = mapOf<String, Any?>(
                    "transport" to "ble",
                    "address" to address,
                    "state" to "gatt_connected",
                    "protocolMatched" to matched,
                    "xiaomiServiceUuid" to xiaomiService?.uuid?.toString(),
                    "rxCharacteristicUuid" to rxCharacteristic?.uuid?.toString(),
                    "txCharacteristicUuid" to txCharacteristic?.uuid?.toString(),
                    "probeCharacteristicUuid" to probe?.uuid?.toString(),
                    "notifyCharacteristicUuids" to notifyChars.map { it.uuid.toString() },
                    "characteristicSelection" to mapOf(
                        "0050Properties" to char50?.properties,
                        "005EProperties" to char5e?.properties,
                        "005FProperties" to char5f?.properties,
                        "rxProperties" to rxCharacteristic?.properties,
                        "txProperties" to txCharacteristic?.properties
                    ),
                    "services" to services,
                    "note" to if (matched) "Xiaomi GATT 특성 구조를 확인했습니다. 인증 전 단계입니다." else "FE95 서비스는 확인했지만 알림 수신 또는 쓰기 가능한 데이터 특성을 찾지 못했습니다.",
                )
                main.post {
                    main.removeCallbacks(connectionTimeout)
                    if (completed.compareAndSet(false, true)) result.success(payload)
                }
                emit(mapOf("type" to "connected", "transport" to "ble", "address" to address, "protocolMatched" to matched))
            }

            override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
                emit(mapOf("type" to "data", "transport" to "ble", "address" to address, "characteristic" to characteristic.uuid.toString(), "dataBase64" to Base64.encodeToString(value, Base64.NO_WRAP), "length" to value.size))
            }

            @Suppress("DEPRECATION")
            override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
                val value = characteristic.value ?: return
                onCharacteristicChanged(g, characteristic, value)
            }
        }
        try {
            val connected = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
                device.connectGatt(context, false, callback, android.bluetooth.BluetoothDevice.TRANSPORT_LE)
            else device.connectGatt(context, false, callback)
            if (connected == null) {
                main.removeCallbacks(connectionTimeout)
                if (completed.compareAndSet(false, true)) result.error("gatt_connect_failed", "connectGatt가 null을 반환했습니다.", null)
            } else gatt = connected
        } catch (error: SecurityException) {
            main.removeCallbacks(connectionTimeout)
            if (completed.compareAndSet(false, true)) result.error("permission_denied", "Bluetooth 연결 권한이 없습니다: ${error.message}", null)
        } catch (error: Exception) {
            main.removeCallbacks(connectionTimeout)
            if (completed.compareAndSet(false, true)) result.error("gatt_connect_failed", error.message, null)
        }
    }

    @SuppressLint("MissingPermission")
    fun connectSpp(address: String, result: MethodChannel.Result) {
        val device = getRemoteDevice(address, result) ?: return
        disconnect()
        worker.execute {
            var socket: BluetoothSocket? = null
            var lastError: Throwable? = null
            val adapter = bluetoothAdapter()
            try { if (adapter?.isDiscovering == true) adapter.cancelDiscovery() } catch (_: Exception) {}

            // SDP UUID discovery: Android updates BluetoothDevice.uuids asynchronously.
            try { device.fetchUuidsWithSdp() } catch (error: Throwable) { lastError = error }
            var sppUuid: UUID? = null
            for (attempt in 0 until 20) {
                sppUuid = try {
                    device.uuids?.firstOrNull { it.uuid.toString().startsWith("00001101", ignoreCase = true) }?.uuid
                } catch (_: Exception) { null }
                if (sppUuid != null) break
                try { Thread.sleep(100) } catch (_: InterruptedException) { Thread.currentThread().interrupt(); break }
            }

            if (sppUuid != null) {
                // Some OEM ROMs accept insecure RFCOMM only; try it before secure RFCOMM.
                for (secure in listOf(false, true)) {
                    try {
                        socket = if (secure) device.createRfcommSocketToServiceRecord(sppUuid!!)
                        else device.createInsecureRfcommSocketToServiceRecord(sppUuid!!)
                        if (socket?.let { connectSocketWithTimeout(it, SPP_CONNECT_TIMEOUT_MS) } == true) break
                    } catch (error: Throwable) {
                        lastError = error
                        try { socket?.close() } catch (_: Exception) {}
                        socket = null
                    }
                }
            }

            // Last-resort RFCOMM channel fallback used by several Xiaomi-compatible hosts.
            if (socket?.isConnected != true) {
                for (channel in listOf(5, 1)) {
                    for (insecure in listOf(true, false)) {
                        try {
                            val methodName = if (insecure) "createInsecureRfcommSocket" else "createRfcommSocket"
                            val method = device.javaClass.getMethod(methodName, Int::class.javaPrimitiveType)
                            socket = method.invoke(device, channel) as BluetoothSocket
                            if (socket?.let { connectSocketWithTimeout(it, SPP_CONNECT_TIMEOUT_MS) } == true) break
                        } catch (error: Throwable) {
                            lastError = error
                            try { socket?.close() } catch (_: Exception) {}
                            socket = null
                        }
                    }
                    if (socket?.isConnected == true) break
                }
            }

            val connectedSocket = socket
            if (connectedSocket == null || !connectedSocket.isConnected) {
                main.post { result.error("spp_connect_failed", "Bluetooth Classic SPP 연결 실패: ${lastError?.message ?: "SDP UUID 및 RFCOMM 채널 5/1을 찾지 못했습니다."}", null) }
                return@execute
            }
            sppSocket = connectedSocket
            sppInput = connectedSocket.inputStream
            sppOutput = connectedSocket.outputStream
            connectedAddress = address
            transport = "spp"
            startSppReader(address)
            main.post {
                result.success(mapOf(
                    "transport" to "spp", "address" to address, "state" to "spp_connected",
                    "protocolMatched" to false, "note" to "SPP 소켓 연결 성공. Xiaomi 인증 및 패킷 세션은 아직 시작되지 않았습니다."
                ))
            }
            emit(mapOf("type" to "connected", "transport" to "spp", "address" to address, "protocolMatched" to false))
        }
    }

    private fun connectSocketWithTimeout(socket: BluetoothSocket, timeoutMs: Long): Boolean {
        val task = FutureTask<Boolean> {
            socket.connect()
            socket.isConnected
        }
        Thread(task, "Yeyu-SppConnect").start()
        return try {
            val connected = task.get(timeoutMs, TimeUnit.MILLISECONDS)
            if (!connected) throw IllegalStateException("RFCOMM socket did not connect")
            true
        } catch (error: Exception) {
            task.cancel(true)
            try { socket.close() } catch (_: Exception) {}
            throw error
        }
    }

    @SuppressLint("MissingPermission")
    private fun startSppReader(address: String) {
        if (!sppReadRunning.compareAndSet(false, true)) return
        worker.execute {
            val buffer = ByteArray(4096)
            try {
                while (sppReadRunning.get()) {
                    val count = sppInput?.read(buffer) ?: -1
                    if (count <= 0) break
                    val data = buffer.copyOf(count)
                    emit(mapOf("type" to "data", "transport" to "spp", "address" to address, "dataBase64" to Base64.encodeToString(data, Base64.NO_WRAP), "length" to count))
                }
            } catch (error: Exception) {
                emit(mapOf("type" to "transportError", "transport" to "spp", "message" to (error.message ?: "SPP read error")))
            } finally {
                sppReadRunning.set(false)
                if (transport == "spp" && connectedAddress == address) {
                    try { sppSocket?.close() } catch (_: Exception) {}
                    sppSocket = null
                    sppInput = null
                    sppOutput = null
                    connectedAddress = null
                    transport = null
                }
                emit(mapOf("type" to "disconnected", "transport" to "spp", "address" to address))
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun send(data: ByteArray, result: MethodChannel.Result) {
        when (transport) {
            "spp" -> worker.execute {
                try {
                    val output = sppOutput ?: throw IllegalStateException("SPP output stream is unavailable")
                    synchronized(output) {
                        output.write(data)
                        output.flush()
                    }
                    main.post { result.success(mapOf("sentBytes" to data.size, "transport" to "spp")) }
                } catch (error: Exception) {
                    main.post { result.error("send_failed", error.message, null) }
                }
            }
            "ble" -> {
                val activeGatt = gatt
                val characteristic = txCharacteristic
                if (activeGatt == null || characteristic == null) {
                    result.error("send_unavailable", "Xiaomi 송신 특성을 찾지 못했습니다.", null)
                    return
                }
                try {
                    val writeType = if (characteristic.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE != 0)
                        BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE else BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                    val status = if (Build.VERSION.SDK_INT >= 33) {
                        activeGatt.writeCharacteristic(characteristic, data, writeType)
                    } else {
                        @Suppress("DEPRECATION")
                        characteristic.writeType = writeType
                        @Suppress("DEPRECATION")
                        characteristic.value = data
                        @Suppress("DEPRECATION")
                        if (activeGatt.writeCharacteristic(characteristic)) BluetoothGatt.GATT_SUCCESS else BluetoothGatt.GATT_FAILURE
                    }
                    if (status == BluetoothGatt.GATT_SUCCESS) result.success(mapOf("queuedBytes" to data.size, "transport" to "ble"))
                    else result.error("send_failed", "GATT 쓰기 요청 실패 (status=$status)", null)
                } catch (error: Exception) {
                    result.error("send_failed", error.message, null)
                }
            }
            else -> result.error("not_connected", "Direct Bluetooth 연결이 없습니다.", null)
        }
    }

    fun status(): Map<String, Any?> = mapOf(
        "connected" to (transport != null),
        "transport" to transport,
        "address" to connectedAddress,
        "services" to connectedGattServices,
        "protocolReady" to false,
        "authenticated" to false,
        "note" to "전송 계층 연결 상태만 확인합니다. Xiaomi 인증 세션은 아직 구현되지 않았습니다."
    )

    @SuppressLint("MissingPermission")
    fun disconnect() {
        sppReadRunning.set(false)
        try { sppSocket?.close() } catch (_: Exception) {}
        sppSocket = null
        sppInput = null
        sppOutput = null
        try { gatt?.disconnect() } catch (_: Exception) {}
        try { gatt?.close() } catch (_: Exception) {}
        gatt = null
        rxCharacteristic = null
        txCharacteristic = null
        connectedGattServices = emptyList()
        connectedAddress = null
        transport = null
    }

    @SuppressLint("MissingPermission")
    fun stopScan() {
        val callback = scanCallback ?: return
        try { bluetoothAdapter()?.bluetoothLeScanner?.stopScan(callback) } catch (_: Exception) {}
        scanCallback = null
    }

    private fun getRemoteDevice(address: String, result: MethodChannel.Result): BluetoothDevice? {
        if (!android.bluetooth.BluetoothAdapter.checkBluetoothAddress(address)) {
            result.error("bad_address", "올바르지 않은 Bluetooth 주소입니다.", null)
            return null
        }
        return try {
            bluetoothAdapter()?.getRemoteDevice(address) ?: run {
                result.error("bluetooth_unavailable", "Bluetooth 어댑터를 사용할 수 없습니다.", null)
                null
            }
        } catch (error: Exception) {
            result.error("device_unavailable", error.message, null)
            null
        }
    }

    private fun bluetoothAdapter() =
        (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    private fun compact(uuid: UUID): String = uuid.toString().replace("-", "").lowercase()

    private fun BluetoothGattCharacteristic.supports(property: Int): Boolean = properties and property != 0

    fun shutdown() {
        stopScan()
        disconnect()
        worker.shutdownNow()
    }

    private companion object {
        const val SCAN_DURATION_MS = 8_000L
        const val GATT_CONNECT_TIMEOUT_MS = 20_000L
        const val SPP_CONNECT_TIMEOUT_MS = 6_000L
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }
}
