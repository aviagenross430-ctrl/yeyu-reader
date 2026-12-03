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
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.os.Handler
import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Native Android transport diagnostics for Yeyu's dual connection mode.
 *
 * This class establishes BLE GATT or Classic SPP transports and exposes the
 * discovered Xiaomi service/characteristic layout. It deliberately does NOT
 * claim to authenticate a Xiaomi session: SAR/L1 framing, binding/AuthKey,
 * packet crypto and the RPK interconnect bridge are a separate protocol layer.
 *
 * BLE link setup mirrors what a working Xiaomi host does, in this order:
 * resolve the device (scan cache or a targeted scan), connect (one retry on an
 * immediate failure such as status 133), negotiate the MTU, discover services,
 * enable notifications, then read the 0050 probe so pairing/encryption has
 * finished before any protocol frame is written. Every GATT read/write after
 * the connect goes through [GattOperationQueue] because the stack only takes
 * one operation at a time.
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
    @Volatile private var bleSession: BleSession? = null
    private val deviceCache = ConcurrentHashMap<String, CachedDevice>()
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
                rememberDevice(device)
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
        if (!android.bluetooth.BluetoothAdapter.checkBluetoothAddress(address)) {
            result.error("bad_address", "올바르지 않은 Bluetooth 주소입니다.", null)
            return
        }
        if (bluetoothAdapter() == null) {
            result.error("bluetooth_unavailable", "Bluetooth 어댑터를 사용할 수 없습니다.", null)
            return
        }
        disconnect()
        val session = BleSession(address, result)
        bleSession = session
        // Resolving may need a short scan, so it must not run on the main thread.
        worker.execute {
            val device = try { resolveDevice(address) } catch (_: Exception) { null }
            main.post {
                if (session.closed || bleSession !== session) return@post
                if (device == null) session.fail("device_unavailable", "Bluetooth 기기를 찾지 못했습니다.")
                else session.connect(device, 1)
            }
        }
    }

    private class CachedDevice(val device: BluetoothDevice, val seenAtMs: Long)

    @SuppressLint("MissingPermission")
    private fun rememberDevice(device: BluetoothDevice) {
        deviceCache[device.address.uppercase()] = CachedDevice(device, System.currentTimeMillis())
    }

    /**
     * A device object that came out of a recent scan carries the right address
     * type; one built with getRemoteDevice() does not, and connecting to it is a
     * common source of immediate status 133 failures. Use a fresh scan result if
     * there is one, otherwise run a short scan filtered to this address, and only
     * then fall back to getRemoteDevice().
     */
    @SuppressLint("MissingPermission")
    private fun resolveDevice(address: String): BluetoothDevice? {
        val key = address.uppercase()
        deviceCache[key]?.let { cached ->
            if (System.currentTimeMillis() - cached.seenAtMs <= DEVICE_CACHE_TTL_MS) return cached.device
        }
        val adapter = bluetoothAdapter() ?: return null
        val direct = try { adapter.getRemoteDevice(address) } catch (_: Exception) { null }
        val scanner = adapter.bluetoothLeScanner ?: return direct

        val latch = CountDownLatch(1)
        val found = AtomicReference<BluetoothDevice?>(null)
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, scanResult: ScanResult) {
                found.set(scanResult.device)
                rememberDevice(scanResult.device)
                latch.countDown()
            }

            override fun onScanFailed(errorCode: Int) {
                Log.w(LOG_TAG, "targeted scan failed code=$errorCode")
                latch.countDown()
            }
        }
        try {
            val filters = listOf(ScanFilter.Builder().setDeviceAddress(key).build())
            val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
            scanner.startScan(filters, settings, callback)
        } catch (_: Exception) {
            return direct
        }
        try { latch.await(RESOLVE_SCAN_TIMEOUT_MS, TimeUnit.MILLISECONDS) } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        try { scanner.stopScan(callback) } catch (_: Exception) {}
        return found.get() ?: direct
    }

    private enum class Stage { CONNECTING, RETRY_WAIT, MTU, DISCOVERING, SETUP, READY }

    private class SetupState {
        @Volatile var notifyEnabled = false
        @Volatile var notifyStatus: Int? = null
        @Volatile var probeRead = false
        @Volatile var probeStatus: Int? = null
    }

    /**
     * One BLE connection from connectGatt() to teardown.
     *
     * Stage changes happen on the main thread: every GATT callback hops there
     * first. GATT operations after setup go through [queue]. Callbacks carry the
     * id of the connect attempt that created them, so a late callback from an
     * attempt we already abandoned (for example before a status-133 retry) is
     * ignored instead of confusing the new one.
     */
    private inner class BleSession(
        val address: String,
        private val result: MethodChannel.Result,
    ) {
        @Volatile var closed = false
            private set
        @Volatile var mtu = BleLinkPolicy.DEFAULT_MTU
            private set
        private val delivered = AtomicBoolean(false)
        private val queue = GattOperationQueue()
        @Volatile private var attemptId = 0
        @Volatile private var stage = Stage.CONNECTING
        @Volatile private var activeGatt: BluetoothGatt? = null
        @Volatile private var writeChar: BluetoothGattCharacteristic? = null
        @Volatile private var probeBytes = 0
        private var device: BluetoothDevice? = null
        private var attempt = 0
        private var timeout: Runnable? = null
        private var retry: Runnable? = null

        val isReady: Boolean get() = !closed && stage == Stage.READY && writeChar != null

        // Only the last two octets: logcat is readable by other tools on some builds.
        private fun note(message: String) = Log.i(LOG_TAG, "[..${address.takeLast(5)}] $message")

        private fun armTimeout(ms: Long, action: () -> Unit) {
            disarmTimeout()
            val runnable = Runnable { timeout = null; if (!closed) action() }
            timeout = runnable
            main.postDelayed(runnable, ms)
        }

        private fun disarmTimeout() {
            timeout?.let { main.removeCallbacks(it) }
            timeout = null
        }

        // ---- connect --------------------------------------------------------

        @SuppressLint("MissingPermission")
        fun connect(target: BluetoothDevice, attemptNo: Int) {
            if (closed) return
            device = target
            attempt = attemptNo
            val id = ++attemptId
            stage = Stage.CONNECTING
            note("connect attempt=$attemptNo")
            armTimeout(GATT_CONNECT_TIMEOUT_MS) { fail("gatt_timeout", "GATT 연결 시간이 초과되었습니다.") }
            try { bluetoothAdapter()?.cancelDiscovery() } catch (_: Exception) {}
            val callback = newCallback(id)
            try {
                val g = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
                    target.connectGatt(context, false, callback, BluetoothDevice.TRANSPORT_LE)
                else target.connectGatt(context, false, callback)
                if (g == null) fail("gatt_connect_failed", "connectGatt가 null을 반환했습니다.")
                else activeGatt = g
            } catch (error: SecurityException) {
                fail("permission_denied", "Bluetooth 연결 권한이 없습니다: ${error.message}")
            } catch (error: Exception) {
                fail("gatt_connect_failed", error.message)
            }
        }

        @SuppressLint("MissingPermission")
        private fun handleConnectionState(id: Int, g: BluetoothGatt, status: Int, newState: Int) {
            if (closed || id != attemptId) return
            if (status == BluetoothGatt.GATT_SUCCESS && newState == BluetoothProfile.STATE_CONNECTED) {
                if (stage != Stage.CONNECTING) return
                disarmTimeout()
                activeGatt = g
                gatt = g
                connectedAddress = address
                transport = "ble"
                note("connected")
                startMtu(g)
                return
            }
            if (status == BluetoothGatt.GATT_SUCCESS && newState != BluetoothProfile.STATE_DISCONNECTED) return

            // A failed connect, or a link that dropped. Anything with a non-zero
            // status lands here too, including drops after setup (supervision
            // timeout, peer terminated), which the UI must hear about.
            val wasConnected = stage != Stage.CONNECTING
            note("gatt down status=$status newState=$newState stage=$stage")
            try { g.close() } catch (_: Exception) {}
            if (activeGatt === g) activeGatt = null
            if (gatt === g) gatt = null
            if (!wasConnected) {
                disarmTimeout()
                val target = device
                if (target != null && BleLinkPolicy.shouldRetryConnect(attempt)) {
                    stage = Stage.RETRY_WAIT
                    val next = attempt + 1
                    val runnable = Runnable { retry = null; connect(target, next) }
                    retry = runnable
                    main.postDelayed(runnable, BleLinkPolicy.CONNECT_RETRY_DELAY_MS)
                } else {
                    fail("gatt_connect_failed", "GATT 연결 실패 (status=$status)")
                }
                return
            }
            if (!delivered.get()) {
                fail("gatt_disconnected", "연결을 설정하는 중 기기와의 연결이 끊어졌습니다 (status=$status).")
            } else {
                val addr = address
                teardown()
                emit(mapOf("type" to "disconnected", "transport" to "ble", "address" to addr, "status" to status))
            }
        }

        // ---- MTU, discovery -------------------------------------------------

        @SuppressLint("MissingPermission")
        private fun startMtu(g: BluetoothGatt) {
            stage = Stage.MTU
            val started = try { g.requestMtu(BleLinkPolicy.REQUESTED_MTU) } catch (_: Exception) { false }
            if (!started) {
                note("requestMtu not started; using default MTU")
                startDiscovery(g)
                return
            }
            armTimeout(MTU_TIMEOUT_MS) {
                note("MTU negotiation timed out; using MTU=$mtu")
                startDiscovery(g)
            }
        }

        private fun handleMtu(id: Int, g: BluetoothGatt, newMtu: Int, status: Int) {
            if (closed || id != attemptId) return
            if (status == BluetoothGatt.GATT_SUCCESS) mtu = newMtu
            note("mtu=$mtu status=$status")
            if (stage == Stage.MTU) {
                disarmTimeout()
                startDiscovery(g)
            }
        }

        @SuppressLint("MissingPermission")
        private fun startDiscovery(g: BluetoothGatt) {
            if (closed || stage != Stage.MTU) return
            stage = Stage.DISCOVERING
            val started = try { g.discoverServices() } catch (_: Exception) { false }
            if (!started) {
                fail("gatt_discovery_start_failed", "GATT 서비스 검색을 시작하지 못했습니다.")
                return
            }
            armTimeout(DISCOVERY_TIMEOUT_MS) { fail("gatt_timeout", "GATT 서비스 검색 시간이 초과되었습니다.") }
        }

        private fun handleServices(id: Int, g: BluetoothGatt, status: Int) {
            if (closed || id != attemptId || stage != Stage.DISCOVERING) return
            disarmTimeout()
            if (status != BluetoothGatt.GATT_SUCCESS) {
                fail("gatt_services_failed", "GATT 서비스 검색 실패 (status=$status)")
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

            // The 16-bit id sits at the START of the canonical UUID
            // (0000005e-0000-1000-8000-00805f9b34fb), so compare whole UUIDs.
            val xiaomiService = g.services.firstOrNull { it.uuid == BleLinkPolicy.XIAOMI_SERVICE }
            val chars = xiaomiService?.characteristics.orEmpty()
            val selection = BleLinkPolicy.selectXiaomiChannel(chars.map { GattCharInfo(it.uuid, it.properties) })
            fun actual(info: GattCharInfo?): BluetoothGattCharacteristic? =
                info?.let { i -> chars.firstOrNull { it.uuid == i.uuid } }

            val notifyChar = actual(selection.notify)
            val txChar = actual(selection.write)
            val probeChar = actual(selection.probe)
            val matched = xiaomiService != null && selection.usable && notifyChar != null && txChar != null
            writeChar = if (matched) txChar else null
            fun prop(uuid: UUID): Int? = chars.firstOrNull { it.uuid == uuid }?.properties
            val base = mapOf<String, Any?>(
                "transport" to "ble",
                "address" to address,
                "state" to "gatt_connected",
                "protocolMatched" to matched,
                "xiaomiServiceUuid" to xiaomiService?.uuid?.toString(),
                "rxCharacteristicUuid" to notifyChar?.uuid?.toString(),
                "txCharacteristicUuid" to txChar?.uuid?.toString(),
                "probeCharacteristicUuid" to probeChar?.uuid?.toString(),
                "notifyCharacteristicUuids" to listOfNotNull(notifyChar).map { it.uuid.toString() },
                "characteristicSelection" to mapOf(
                    "0050Properties" to prop(BleLinkPolicy.CHAR_PROBE),
                    "005EProperties" to prop(BleLinkPolicy.CHAR_5E),
                    "005FProperties" to prop(BleLinkPolicy.CHAR_5F),
                    "rxProperties" to notifyChar?.properties,
                    "txProperties" to txChar?.properties,
                ),
                "services" to services,
            )
            if (!matched) {
                stage = Stage.SETUP
                finishSetup(base, SetupState(), matched = false)
                return
            }
            stage = Stage.SETUP
            runSetup(g, notifyChar, probeChar, base)
        }

        // ---- setup: notifications, then the 0050 probe ----------------------

        @SuppressLint("MissingPermission")
        private fun runSetup(
            g: BluetoothGatt,
            rx: BluetoothGattCharacteristic,
            probe: BluetoothGattCharacteristic?,
            base: Map<String, Any?>,
        ) {
            val state = SetupState()
            val done = { main.post { if (!closed) finishSetup(base, state, matched = true) }; Unit }

            // GATT takes one operation at a time. Starting protocol traffic while this
            // read is still pending makes the first frame's write fail to start, which
            // the SAR layer treats as a lost frame. When encryption is needed the read
            // also waits for pairing, so frames only flow once the link is secured.
            val readProbe = {
                if (probe == null) {
                    done()
                } else {
                    queue.enqueue(GattOperationQueue.Op(
                        name = "probe-read",
                        kind = GattOperationQueue.Kind.READ,
                        timeoutMs = PROBE_TIMEOUT_MS,
                        start = {
                            if (g.readCharacteristic(probe)) GattOperationQueue.Start.STARTED
                            else GattOperationQueue.Start.BUSY
                        },
                        onResult = { r ->
                            state.probeRead = r.ok
                            state.probeStatus = r.status
                            note("probe read ok=${r.ok} outcome=${r.outcome} status=${r.status} bytes=$probeBytes")
                            done()
                        },
                    ))
                }
            }

            val cccd = rx.getDescriptor(CCCD_UUID)
            val subscribed = try { g.setCharacteristicNotification(rx, true) } catch (_: Exception) { false }
            if (!subscribed || cccd == null) {
                note("no CCCD to write (subscribed=$subscribed)")
                emit(mapOf(
                    "type" to "gattNotificationSetupError",
                    "characteristic" to rx.uuid.toString(),
                    "message" to "알림 구독을 설정할 수 없습니다.",
                ))
                readProbe()
                return
            }
            val value = if (BleLinkPolicy.usesNotification(rx.properties))
                BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            else BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
            queue.enqueue(GattOperationQueue.Op(
                name = "cccd",
                kind = GattOperationQueue.Kind.DESCRIPTOR,
                timeoutMs = CCCD_TIMEOUT_MS,
                start = { startDescriptorWrite(g, cccd, value) },
                onResult = { r ->
                    state.notifyEnabled = r.ok
                    state.notifyStatus = r.status
                    note("cccd ok=${r.ok} outcome=${r.outcome} status=${r.status}")
                    if (!r.ok) {
                        emit(mapOf(
                            "type" to "gattNotificationSetupError",
                            "characteristic" to rx.uuid.toString(),
                            "message" to "알림 구독(CCCD) 실패: ${r.outcome} status=${r.status}",
                        ))
                    }
                    readProbe()
                },
            ))
        }

        @SuppressLint("MissingPermission")
        private fun startDescriptorWrite(
            g: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            value: ByteArray,
        ): GattOperationQueue.Start =
            if (Build.VERSION.SDK_INT >= 33) {
                BleLinkPolicy.startFromStatusCode(g.writeDescriptor(descriptor, value))
            } else {
                @Suppress("DEPRECATION")
                descriptor.value = value
                @Suppress("DEPRECATION")
                if (g.writeDescriptor(descriptor)) GattOperationQueue.Start.STARTED else GattOperationQueue.Start.BUSY
            }

        private fun finishSetup(base: Map<String, Any?>, state: SetupState, matched: Boolean) {
            if (closed) return
            stage = Stage.READY
            val noteText = when {
                !matched -> "FE95 서비스는 확인했지만 알림 수신 또는 쓰기 가능한 데이터 특성을 찾지 못했습니다."
                !state.notifyEnabled ->
                    "Xiaomi GATT 특성은 확인했지만 알림 구독(CCCD)에 실패했습니다 (status=${state.notifyStatus}). 페어링 또는 암호화가 필요할 수 있습니다."
                else -> "Xiaomi GATT 특성 구조를 확인하고 알림을 구독했습니다. 인증 전 단계입니다."
            }
            val payload = base + mapOf<String, Any?>(
                "mtu" to mtu,
                "maxPayload" to BleLinkPolicy.maxPayload(mtu),
                "notifyEnabled" to state.notifyEnabled,
                "probeRead" to state.probeRead,
                "probeStatus" to state.probeStatus,
                "probeBytes" to probeBytes,
                "note" to noteText,
            )
            if (delivered.compareAndSet(false, true)) result.success(payload)
            emit(mapOf(
                "type" to "connected", "transport" to "ble", "address" to address,
                "protocolMatched" to matched, "mtu" to mtu,
            ))
        }

        // ---- write ----------------------------------------------------------

        fun write(data: ByteArray, reply: MethodChannel.Result) {
            val g = activeGatt
            val characteristic = writeChar
            if (closed || g == null || characteristic == null || stage != Stage.READY) {
                reply.error("send_unavailable", "Xiaomi 송신 특성을 찾지 못했습니다.", null)
                return
            }
            val limit = BleLinkPolicy.maxPayload(mtu)
            if (data.size > limit) {
                // One protocol frame must travel in one GATT write; splitting would corrupt it.
                reply.error(
                    "payload_exceeds_mtu",
                    "패킷 ${data.size}바이트가 현재 MTU 한도($limit)를 넘습니다. MTU 협상이 완료되지 않았습니다.",
                    null,
                )
                return
            }
            val noResponse = BleLinkPolicy.prefersNoResponse(characteristic.properties)
            val writeType = if (noResponse) BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
            else BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
            queue.enqueue(GattOperationQueue.Op(
                name = "write",
                kind = GattOperationQueue.Kind.WRITE,
                timeoutMs = if (noResponse) WRITE_NO_RESPONSE_TIMEOUT_MS else WRITE_TIMEOUT_MS,
                // A short gap between frames keeps the controller queue from overflowing.
                settleMs = if (noResponse) WRITE_PACING_MS else 0L,
                timeoutIsSuccess = noResponse,
                start = { startWrite(g, characteristic, data, writeType) },
                onResult = { r ->
                    main.post {
                        if (r.ok) reply.success(mapOf("queuedBytes" to data.size, "transport" to "ble", "mtu" to mtu))
                        else reply.error(writeErrorCode(r), writeErrorMessage(r), null)
                    }
                },
            ))
        }

        @SuppressLint("MissingPermission")
        private fun startWrite(
            g: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            data: ByteArray,
            writeType: Int,
        ): GattOperationQueue.Start =
            if (Build.VERSION.SDK_INT >= 33) {
                BleLinkPolicy.startFromStatusCode(g.writeCharacteristic(characteristic, data, writeType))
            } else {
                @Suppress("DEPRECATION")
                characteristic.writeType = writeType
                @Suppress("DEPRECATION")
                characteristic.value = data
                @Suppress("DEPRECATION")
                if (g.writeCharacteristic(characteristic)) GattOperationQueue.Start.STARTED
                else GattOperationQueue.Start.BUSY
            }

        private fun writeErrorCode(r: GattOperationQueue.Result): String = when (r.outcome) {
            GattOperationQueue.Outcome.CANCELLED -> "not_connected"
            GattOperationQueue.Outcome.BUSY_EXHAUSTED -> "send_busy"
            GattOperationQueue.Outcome.TIMEOUT -> "send_timeout"
            else -> "send_failed"
        }

        private fun writeErrorMessage(r: GattOperationQueue.Result): String = when (r.outcome) {
            GattOperationQueue.Outcome.CANCELLED -> "연결이 끊어져 전송하지 못했습니다."
            GattOperationQueue.Outcome.BUSY_EXHAUSTED -> "GATT가 계속 사용 중이라 쓰기를 시작하지 못했습니다."
            GattOperationQueue.Outcome.TIMEOUT -> "GATT 쓰기 응답 시간이 초과되었습니다."
            GattOperationQueue.Outcome.START_FAILED -> "GATT 쓰기 요청을 시작하지 못했습니다."
            else -> "GATT 쓰기 실패 (status=${r.status})"
        }

        // ---- teardown -------------------------------------------------------

        fun fail(code: String, message: String?) {
            if (delivered.compareAndSet(false, true)) result.error(code, message, null)
            teardown()
        }

        @SuppressLint("MissingPermission")
        fun teardown() {
            if (closed) return
            closed = true
            disarmTimeout()
            retry?.let { main.removeCallbacks(it) }
            retry = null
            queue.shutdown()
            val g = activeGatt
            activeGatt = null
            writeChar = null
            try { g?.disconnect() } catch (_: Exception) {}
            try { g?.close() } catch (_: Exception) {}
            if (gatt === g) gatt = null
            if (bleSession === this) {
                bleSession = null
                if (transport == "ble" && connectedAddress == address) {
                    transport = null
                    connectedAddress = null
                    connectedGattServices = emptyList()
                }
            }
        }

        // ---- GATT callback --------------------------------------------------

        private fun newCallback(id: Int) = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
                main.post { handleConnectionState(id, g, status, newState) }
            }

            override fun onMtuChanged(g: BluetoothGatt, newMtu: Int, status: Int) {
                main.post { handleMtu(id, g, newMtu, status) }
            }

            override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
                main.post { handleServices(id, g, status) }
            }

            override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
                if (id == attemptId) queue.complete(GattOperationQueue.Kind.WRITE, status)
            }

            override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
                if (id == attemptId) queue.complete(GattOperationQueue.Kind.DESCRIPTOR, status)
            }

            override fun onCharacteristicRead(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
                if (id != attemptId) return
                probeBytes = value.size
                queue.complete(GattOperationQueue.Kind.READ, status)
            }

            @Suppress("DEPRECATION")
            override fun onCharacteristicRead(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
                if (id != attemptId) return
                probeBytes = characteristic.value?.size ?: 0
                queue.complete(GattOperationQueue.Kind.READ, status)
            }

            override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
                if (id != attemptId || closed) return
                emit(mapOf("type" to "data", "transport" to "ble", "address" to address, "characteristic" to characteristic.uuid.toString(), "dataBase64" to Base64.encodeToString(value, Base64.NO_WRAP), "length" to value.size))
            }

            @Suppress("DEPRECATION")
            override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
                val value = characteristic.value ?: return
                onCharacteristicChanged(g, characteristic, value)
            }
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
                val session = bleSession
                if (session == null || !session.isReady) {
                    result.error("send_unavailable", "Xiaomi 송신 특성을 찾지 못했습니다.", null)
                    return
                }
                session.write(data, result)
            }
            else -> result.error("not_connected", "Direct Bluetooth 연결이 없습니다.", null)
        }
    }

    fun status(): Map<String, Any?> = mapOf(
        "connected" to (transport != null),
        "transport" to transport,
        "address" to connectedAddress,
        "services" to connectedGattServices,
        "mtu" to bleSession?.mtu,
        "maxPayload" to bleSession?.let { BleLinkPolicy.maxPayload(it.mtu) },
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
        bleSession?.teardown()
        bleSession = null
        try { gatt?.disconnect() } catch (_: Exception) {}
        try { gatt?.close() } catch (_: Exception) {}
        gatt = null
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
        const val LOG_TAG = "YeyuBle"

        /** Waiting for STATE_CONNECTED. A longer silence means the watch is not in range. */
        const val GATT_CONNECT_TIMEOUT_MS = 15_000L
        const val MTU_TIMEOUT_MS = 4_000L
        const val DISCOVERY_TIMEOUT_MS = 10_000L
        const val CCCD_TIMEOUT_MS = 5_000L

        /** Generous: with encryption required the read waits for the user to confirm pairing. */
        const val PROBE_TIMEOUT_MS = 15_000L
        const val WRITE_TIMEOUT_MS = 5_000L

        /** Some stacks never call back for write-without-response; do not stall on it. */
        const val WRITE_NO_RESPONSE_TIMEOUT_MS = 500L
        const val WRITE_PACING_MS = 12L

        const val DEVICE_CACHE_TTL_MS = 60_000L
        const val RESOLVE_SCAN_TIMEOUT_MS = 8_000L
        const val SPP_CONNECT_TIMEOUT_MS = 6_000L
        val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }
}
