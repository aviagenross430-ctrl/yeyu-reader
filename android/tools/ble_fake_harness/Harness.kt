package com.fqapp.fqapp

import android.bluetooth.*
import android.content.Context
import android.os.Build
import android.os.Handler
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

const val ADDR = "AA:BB:CC:DD:EE:FF"
val CCCD: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

class FakeGatt(val cb: BluetoothGattCallback, private val svcs: List<BluetoothGattService>) : BluetoothGatt() {
    val calls = CopyOnWriteArrayList<String>()
    @Volatile var mtuStarts = true
    @Volatile var writeApi33: () -> Int = { 0 }
    @Volatile var writeLegacy: () -> Boolean = { true }
    override fun requestMtu(mtu: Int): Boolean { calls.add("requestMtu"); return mtuStarts }
    override fun discoverServices(): Boolean { calls.add("discoverServices"); return true }
    override fun getServices(): List<BluetoothGattService> = svcs
    override fun readCharacteristic(c: BluetoothGattCharacteristic): Boolean { calls.add("read"); return true }
    override fun writeCharacteristic(c: BluetoothGattCharacteristic, v: ByteArray, t: Int): Int { val r = writeApi33(); calls.add("write:${v.size}:t$t:r$r"); return r }
    @Suppress("DEPRECATION")
    override fun writeCharacteristic(c: BluetoothGattCharacteristic): Boolean { val r = writeLegacy(); calls.add("writeL:${c.value?.size}:t${c.writeType}:$r"); return r }
    override fun writeDescriptor(d: BluetoothGattDescriptor, v: ByteArray): Int { calls.add("cccd33"); return 0 }
    @Suppress("DEPRECATION")
    override fun writeDescriptor(d: BluetoothGattDescriptor): Boolean { calls.add("cccdL"); return true }
    override fun setCharacteristicNotification(c: BluetoothGattCharacteristic, e: Boolean): Boolean { calls.add("notify:$e"); return true }
    override fun disconnect() { calls.add("disconnect") }
    override fun close() { calls.add("close") }
    fun count(prefix: String) = calls.count { it.startsWith(prefix) }
}

class Res : MethodChannel.Result {
    val latch = CountDownLatch(1)
    @Volatile var ok: Any? = null
    @Volatile var code: String? = null
    @Volatile var msg: String? = null
    override fun success(o: Any?) { ok = o; latch.countDown() }
    override fun error(c: String?, m: String?, d: Any?) { code = c; msg = m; latch.countDown() }
    override fun notImplemented() {}
    fun await(ms: Long = 3000) = latch.await(ms, TimeUnit.MILLISECONDS)
    @Suppress("UNCHECKED_CAST") val map get() = ok as Map<String, Any?>
}

internal class Env(sdk: Int, services: ((BluetoothGattCallback) -> List<BluetoothGattService>)? = null) {
    val events = CopyOnWriteArrayList<Map<String, Any?>>()
    val gatts = CopyOnWriteArrayList<FakeGatt>()
    lateinit var probe: BluetoothGattCharacteristic
    lateinit var c5e: BluetoothGattCharacteristic
    lateinit var c5f: BluetoothGattCharacteristic
    val gattConfig: (FakeGatt) -> Unit = {}
    var configure: (FakeGatt) -> Unit = {}

    fun defaultServices(): List<BluetoothGattService> {
        probe = BluetoothGattCharacteristic(BleLinkPolicy.CHAR_PROBE, BleLinkPolicy.PROPERTY_READ)
        c5e = BluetoothGattCharacteristic(BleLinkPolicy.CHAR_5E, BleLinkPolicy.PROPERTY_NOTIFY)
        c5e.descriptors[CCCD] = BluetoothGattDescriptor()
        c5f = BluetoothGattCharacteristic(BleLinkPolicy.CHAR_5F, BleLinkPolicy.PROPERTY_WRITE_NO_RESPONSE)
        return listOf(BluetoothGattService(BleLinkPolicy.XIAOMI_SERVICE, listOf(probe, c5e, c5f)))
    }
    var serviceList: List<BluetoothGattService> = defaultServices()

    val device = object : BluetoothDevice(ADDR) {
        override fun connectGatt(c: Context?, auto: Boolean, cb: BluetoothGattCallback?, transport: Int): BluetoothGatt {
            val g = FakeGatt(cb!!, serviceList); configure(g); gatts.add(g); return g
        }
    }
    val fakeAdapter = object : BluetoothAdapter() {
        override fun getRemoteDevice(a: String?): BluetoothDevice = device
    }
    val btManager = object : BluetoothManager() { override fun getAdapter(): BluetoothAdapter = fakeAdapter }
    val ctx = object : Context() { override fun getSystemService(n: String?): Any = btManager }
    internal val mgr: DirectBluetoothManager

    init {
        Build.VERSION.SDK_INT = sdk
        mgr = DirectBluetoothManager(ctx, Handler()) { events.add(it) }
    }

    fun waitFor(what: String, ms: Long = 2000, cond: () -> Boolean) {
        val end = System.currentTimeMillis() + ms
        while (System.currentTimeMillis() < end) { if (cond()) return; Thread.sleep(5) }
        throw AssertionError("timeout waiting for: $what")
    }

    val sdk33 get() = Build.VERSION.SDK_INT >= 33

    /** Drives a complete healthy connect. Returns (gatt, result). */
    fun connectHealthy(mtu: Int = 247): Pair<FakeGatt, Res> {
        val res = Res()
        mgr.connectGatt(ADDR, res)
        waitFor("gatt created") { gatts.isNotEmpty() }
        val g = gatts.last()
        g.cb.onConnectionStateChange(g, 0, 2)
        waitFor("requestMtu") { g.count("requestMtu") == 1 }
        g.cb.onMtuChanged(g, mtu, 0)
        waitFor("discoverServices") { g.count("discoverServices") == 1 }
        g.cb.onServicesDiscovered(g, 0)
        waitFor("cccd") { g.count("cccd") == 1 }
        check(g.count("read") == 0) { "probe read must wait for the CCCD callback" }
        g.cb.onDescriptorWrite(g, c5e.getDescriptor(CCCD), 0)
        waitFor("probe read") { g.count("read") == 1 }
        if (sdk33) g.cb.onCharacteristicRead(g, probe, byteArrayOf(1, 2, 3), 0)
        else { probe.setValue(byteArrayOf(1, 2, 3)); g.cb.onCharacteristicRead(g, probe, 0) }
        check(res.await()) { "connect result never delivered" }
        return g to res
    }
}

val failures = CopyOnWriteArrayList<String>()
var passed = 0
fun scenario(name: String, body: () -> Unit) {
    try { body(); passed++; println("PASS  $name") }
    catch (t: Throwable) { failures.add("$name: ${t.message ?: t.toString()}"); println("FAIL  $name -> ${t.message ?: t}"); if (t !is AssertionError) t.printStackTrace(System.out) }
}
fun expect(c: Boolean, msg: String) { if (!c) throw AssertionError(msg) }

fun runAll(sdk: Int) {
    val tag = "[api$sdk]"

    scenario("$tag healthy connect order: mtu -> discover -> cccd -> probe read -> ready") {
        val env = Env(sdk)
        val (g, res) = env.connectHealthy()
        expect(res.code == null, "unexpected error ${res.code}")
        val m = res.map
        expect(m["mtu"] == 247, "mtu=${m["mtu"]}")
        expect(m["maxPayload"] == 244, "maxPayload=${m["maxPayload"]}")
        expect(m["protocolMatched"] == true, "protocolMatched")
        expect(m["notifyEnabled"] == true, "notifyEnabled")
        expect(m["probeRead"] == true && m["probeBytes"] == 3, "probe read=${m["probeRead"]} bytes=${m["probeBytes"]}")
        expect(m["rxCharacteristicUuid"].toString().startsWith("0000005e"), "rx should be 005e: ${m["rxCharacteristicUuid"]}")
        expect(m["txCharacteristicUuid"].toString().startsWith("0000005f"), "tx should be 005f: ${m["txCharacteristicUuid"]}")
        val order = g.calls.filter { it in listOf("requestMtu", "discoverServices", "read") || it.startsWith("cccd") }
        expect(order.map { it.take(4) } == listOf("requ", "disc", "cccd", "read"), "order=$order")
        expect(env.events.any { it["type"] == "connected" && it["mtu"] == 247 }, "connected event with mtu")
        env.mgr.shutdown()
    }

    scenario("$tag status 133 on the first attempt retries once and then succeeds") {
        val env = Env(sdk)
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("first gatt") { env.gatts.size == 1 }
        val g1 = env.gatts[0]
        val t0 = System.currentTimeMillis()
        g1.cb.onConnectionStateChange(g1, 133, 0)
        env.waitFor("second gatt", 3000) { env.gatts.size == 2 }
        val dt = System.currentTimeMillis() - t0
        expect(dt >= 550, "retry should wait ~600ms, waited ${dt}ms")
        expect(g1.count("close") >= 1, "failed gatt must be closed")
        // A late callback of the abandoned attempt must not drive the new one.
        g1.cb.onConnectionStateChange(g1, 0, 2)
        Thread.sleep(80)
        expect(g1.count("requestMtu") == 0, "stale attempt was acted on")
        val g2 = env.gatts[1]
        g2.cb.onConnectionStateChange(g2, 0, 2)
        env.waitFor("mtu on g2") { g2.count("requestMtu") == 1 }
        g2.cb.onMtuChanged(g2, 247, 0)
        env.waitFor("discover on g2") { g2.count("discoverServices") == 1 }
        g2.cb.onServicesDiscovered(g2, 0)
        env.waitFor("cccd on g2") { g2.count("cccd") == 1 }
        g2.cb.onDescriptorWrite(g2, env.c5e.getDescriptor(CCCD), 0)
        env.waitFor("read on g2") { g2.count("read") == 1 }
        if (env.sdk33) g2.cb.onCharacteristicRead(g2, env.probe, byteArrayOf(9), 0) else { env.probe.setValue(byteArrayOf(9)); g2.cb.onCharacteristicRead(g2, env.probe, 0) }
        expect(res.await() && res.code == null, "connect should succeed, got ${res.code}")
        env.mgr.shutdown()
    }

    scenario("$tag status 133 twice reports gatt_connect_failed") {
        val env = Env(sdk)
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g1") { env.gatts.size == 1 }
        env.gatts[0].let { it.cb.onConnectionStateChange(it, 133, 0) }
        env.waitFor("g2", 3000) { env.gatts.size == 2 }
        env.gatts[1].let { it.cb.onConnectionStateChange(it, 133, 0) }
        expect(res.await(), "no result")
        expect(res.code == "gatt_connect_failed", "code=${res.code}")
        expect(res.msg!!.contains("133"), "message should carry the status: ${res.msg}")
        Thread.sleep(700)
        expect(env.gatts.size == 2, "must not retry a third time")
        env.mgr.shutdown()
    }

    scenario("$tag link dropped after setup with non-zero status emits 'disconnected'") {
        val env = Env(sdk)
        val (g, _) = env.connectHealthy()
        g.cb.onConnectionStateChange(g, 8, 0)
        env.waitFor("disconnected event") { env.events.any { it["type"] == "disconnected" } }
        val e = env.events.first { it["type"] == "disconnected" }
        expect(e["status"] == 8 && e["transport"] == "ble" && e["address"] == ADDR, "event=$e")
        expect(g.count("close") >= 1, "gatt closed")
        val r = Res(); env.mgr.send(ByteArray(10), r)
        expect(r.code != null, "send after drop must fail")
        expect((env.mgr.status()["connected"] as Boolean).not(), "status should say disconnected")
        env.mgr.shutdown()
    }

    scenario("$tag drop during setup fails the connect instead of hanging") {
        val env = Env(sdk)
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g") { env.gatts.isNotEmpty() }
        val g = env.gatts[0]
        g.cb.onConnectionStateChange(g, 0, 2)
        env.waitFor("mtu") { g.count("requestMtu") == 1 }
        g.cb.onConnectionStateChange(g, 19, 0)
        expect(res.await(), "no result")
        expect(res.code == "gatt_disconnected", "code=${res.code}")
        env.mgr.shutdown()
    }

    scenario("$tag writes are serialized: second waits for the first callback") {
        val env = Env(sdk)
        val (g, _) = env.connectHealthy()
        val a = Res(); val b = Res()
        env.mgr.send(ByteArray(100), a)
        env.mgr.send(ByteArray(120), b)
        Thread.sleep(150)
        expect(g.calls.count { it.startsWith("write") } == 1, "only one write may be in flight: ${g.calls}")
        g.cb.onCharacteristicWrite(g, env.c5f, 0)
        expect(a.await(), "first send result")
        env.waitFor("second write") { g.calls.count { it.startsWith("write") } == 2 }
        g.cb.onCharacteristicWrite(g, env.c5f, 0)
        expect(b.await(), "second send result")
        expect(a.code == null && b.code == null, "both should succeed: ${a.code} ${b.code}")
        expect(a.map["queuedBytes"] == 100 && b.map["queuedBytes"] == 120, "queuedBytes")
        env.mgr.shutdown()
    }

    scenario("$tag write uses write-without-response type for a 005f that offers it") {
        val env = Env(sdk)
        val (g, _) = env.connectHealthy()
        val a = Res(); env.mgr.send(ByteArray(50), a)
        env.waitFor("write") { g.calls.any { it.startsWith("write") } }
        val w = g.calls.first { it.startsWith("write") }
        expect(w.contains(":t1"), "expected WRITE_TYPE_NO_RESPONSE(1): $w")
        g.cb.onCharacteristicWrite(g, env.c5f, 0)
        expect(a.await() && a.code == null, "send failed ${a.code}")
        env.mgr.shutdown()
    }

    scenario("$tag busy stack is retried and the write then goes through") {
        val env = Env(sdk)
        val (g, _) = env.connectHealthy()
        var n = 0
        g.writeApi33 = { if (++n <= 3) 201 else 0 }
        g.writeLegacy = { ++n > 3 }
        val a = Res(); env.mgr.send(ByteArray(60), a)
        env.waitFor("4 write attempts") { g.calls.count { it.startsWith("write") } >= 4 }
        g.cb.onCharacteristicWrite(g, env.c5f, 0)
        expect(a.await() && a.code == null, "should succeed after busy retries, got ${a.code} ${a.msg}")
        env.mgr.shutdown()
    }

    scenario("$tag hard write failure reports send_failed and the next write still works") {
        val env = Env(sdk)
        val (g, _) = env.connectHealthy()
        g.writeApi33 = { 4 }          // ERROR_DEVICE_NOT_CONNECTED-ish, not busy
        g.writeLegacy = { false }     // legacy API cannot tell busy from failure, so it exhausts the retry budget
        val a = Res(); env.mgr.send(ByteArray(30), a)
        expect(a.await(3000), "no result")
        expect(a.code == "send_failed" || a.code == "send_busy", "code=${a.code}")
        g.writeApi33 = { 0 }; g.writeLegacy = { true }
        val b = Res(); env.mgr.send(ByteArray(30), b)
        env.waitFor("second write started") { g.calls.count { it.startsWith("write") } >= 2 }
        g.cb.onCharacteristicWrite(g, env.c5f, 0)
        expect(b.await() && b.code == null, "next write should succeed, got ${b.code}")
        env.mgr.shutdown()
    }

    scenario("$tag MTU request refused: payload over 20 bytes is rejected clearly, 20 bytes pass") {
        val env = Env(sdk)
        env.configure = { it.mtuStarts = false }
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g") { env.gatts.isNotEmpty() }
        val g = env.gatts[0]
        g.cb.onConnectionStateChange(g, 0, 2)
        env.waitFor("discover without waiting for mtu") { g.count("discoverServices") == 1 }
        g.cb.onServicesDiscovered(g, 0)
        env.waitFor("cccd") { g.count("cccd") == 1 }
        g.cb.onDescriptorWrite(g, env.c5e.getDescriptor(CCCD), 0)
        env.waitFor("read") { g.count("read") == 1 }
        if (env.sdk33) g.cb.onCharacteristicRead(g, env.probe, byteArrayOf(), 0) else { env.probe.setValue(byteArrayOf()); g.cb.onCharacteristicRead(g, env.probe, 0) }
        expect(res.await(), "no result")
        expect(res.map["mtu"] == 23 && res.map["maxPayload"] == 20, "mtu/maxPayload ${res.map["mtu"]}/${res.map["maxPayload"]}")
        val big = Res(); env.mgr.send(ByteArray(244), big)
        expect(big.await() && big.code == "payload_exceeds_mtu", "code=${big.code}")
        expect(g.calls.none { it.startsWith("write") }, "an oversized frame must never reach the stack")
        val ok = Res(); env.mgr.send(ByteArray(20), ok)
        env.waitFor("20B write") { g.calls.any { it.startsWith("write") } }
        g.cb.onCharacteristicWrite(g, env.c5f, 0)
        expect(ok.await() && ok.code == null, "20B should pass: ${ok.code}")
        env.mgr.shutdown()
    }

    scenario("$tag CCCD failure still reaches the probe read and reports notifyEnabled=false") {
        val env = Env(sdk)
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g") { env.gatts.isNotEmpty() }
        val g = env.gatts[0]
        g.cb.onConnectionStateChange(g, 0, 2)
        env.waitFor("mtu") { g.count("requestMtu") == 1 }
        g.cb.onMtuChanged(g, 247, 0)
        env.waitFor("disc") { g.count("discoverServices") == 1 }
        g.cb.onServicesDiscovered(g, 0)
        env.waitFor("cccd") { g.count("cccd") == 1 }
        g.cb.onDescriptorWrite(g, env.c5e.getDescriptor(CCCD), 5)  // insufficient authentication
        env.waitFor("read") { g.count("read") == 1 }
        if (env.sdk33) g.cb.onCharacteristicRead(g, env.probe, byteArrayOf(), 0) else { env.probe.setValue(byteArrayOf()); g.cb.onCharacteristicRead(g, env.probe, 0) }
        expect(res.await() && res.code == null, "connect still returns diagnostics, got ${res.code}")
        expect(res.map["notifyEnabled"] == false, "notifyEnabled=${res.map["notifyEnabled"]}")
        expect(res.map["note"].toString().contains("CCCD"), "note should explain: ${res.map["note"]}")
        expect(env.events.any { it["type"] == "gattNotificationSetupError" }, "error event")
        env.mgr.shutdown()
    }

    scenario("$tag result is held back until the slow probe read (pairing) finishes") {
        val env = Env(sdk)
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g") { env.gatts.isNotEmpty() }
        val g = env.gatts[0]
        g.cb.onConnectionStateChange(g, 0, 2)
        env.waitFor("mtu") { g.count("requestMtu") == 1 }
        g.cb.onMtuChanged(g, 247, 0)
        env.waitFor("disc") { g.count("discoverServices") == 1 }
        g.cb.onServicesDiscovered(g, 0)
        env.waitFor("cccd") { g.count("cccd") == 1 }
        g.cb.onDescriptorWrite(g, env.c5e.getDescriptor(CCCD), 0)
        env.waitFor("read") { g.count("read") == 1 }
        Thread.sleep(600)  // user is still confirming the pairing dialog
        expect(res.latch.count == 1L, "must not report ready while the probe read is pending")
        val early = Res(); env.mgr.send(ByteArray(10), early)
        expect(early.code == "send_unavailable", "writes before ready must be refused, got ${early.code}")
        expect(g.calls.none { it.startsWith("write") }, "no frame may be written before the probe read returns")
        if (env.sdk33) g.cb.onCharacteristicRead(g, env.probe, byteArrayOf(7), 0) else { env.probe.setValue(byteArrayOf(7)); g.cb.onCharacteristicRead(g, env.probe, 0) }
        expect(res.await() && res.code == null, "ready after read")
        env.mgr.shutdown()
    }

    scenario("$tag device without FE95 reports protocolMatched=false and touches nothing") {
        val env = Env(sdk)
        env.serviceList = listOf(BluetoothGattService(UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb"), emptyList()))
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g") { env.gatts.isNotEmpty() }
        val g = env.gatts[0]
        g.cb.onConnectionStateChange(g, 0, 2)
        env.waitFor("mtu") { g.count("requestMtu") == 1 }
        g.cb.onMtuChanged(g, 247, 0)
        env.waitFor("disc") { g.count("discoverServices") == 1 }
        g.cb.onServicesDiscovered(g, 0)
        expect(res.await() && res.code == null, "diagnostics result expected")
        expect(res.map["protocolMatched"] == false, "protocolMatched")
        expect(g.count("cccd") == 0 && g.count("read") == 0, "no setup traffic: ${g.calls}")
        val w = Res(); env.mgr.send(ByteArray(5), w)
        expect(w.code == "send_unavailable", "send must be refused: ${w.code}")
        env.mgr.shutdown()
    }

    scenario("$tag manual disconnect() mid-setup closes the gatt and emits no event") {
        val env = Env(sdk)
        val res = Res()
        env.mgr.connectGatt(ADDR, res)
        env.waitFor("g") { env.gatts.isNotEmpty() }
        val g = env.gatts[0]
        g.cb.onConnectionStateChange(g, 0, 2)
        env.waitFor("mtu") { g.count("requestMtu") == 1 }
        env.mgr.disconnect()
        Thread.sleep(100)
        expect(g.count("close") >= 1, "gatt closed")
        g.cb.onMtuChanged(g, 247, 0)  // late callback after we gave up
        Thread.sleep(80)
        expect(g.count("discoverServices") == 0, "must not continue after disconnect")
        expect(env.events.none { it["type"] == "disconnected" }, "manual disconnect is silent")
        env.mgr.shutdown()
    }

    scenario("$tag incoming notifications are forwarded as 'data' events") {
        val env = Env(sdk)
        val (g, _) = env.connectHealthy()
        if (env.sdk33) g.cb.onCharacteristicChanged(g, env.c5e, byteArrayOf(1, 2, 3, 4))
        else { env.c5e.setValue(byteArrayOf(1, 2, 3, 4)); g.cb.onCharacteristicChanged(g, env.c5e) }
        env.waitFor("data event") { env.events.any { it["type"] == "data" } }
        val e = env.events.first { it["type"] == "data" }
        expect(e["length"] == 4 && e["transport"] == "ble", "event=$e")
        env.mgr.shutdown()
    }
}

fun main() {
    runAll(34)
    runAll(30)
    println("\n$passed passed, ${failures.size} failed")
    failures.forEach { println("  - $it") }
    System.exit(if (failures.isEmpty()) 0 else 1)
}
