package com.fqapp.fqapp

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.xiaomi.xms.wearable.Wearable
import com.xiaomi.xms.wearable.auth.Permission
import com.xiaomi.xms.wearable.message.OnMessageReceivedListener
import com.xiaomi.xms.wearable.node.Node
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 手环传书桥（小米穿戴 SDK / xms-wearable）。
 *
 * 通道：
 * - `fqapp/band-book`：connect / send / disconnect / appInstalled / probe
 * - `fqapp/band-book/events`：手环端下发的 JSON 消息（单条 String）
 *
 * 协议本身（握手 `__hs__`、`file` 命令集、10KB 分片与流控）在 Dart 侧
 * `lib/services/band_book/` 实现，这里只做 Binder 转发，避免两份状态机。
 *
 * 链路控制帧：EventChannel 上偶尔会出现 `tag = "__link__"` 的保留帧，
 * 它不是业务消息，而是平台侧对链路状态的判断（发送失败、节点掉线等），
 * Dart 侧据此触发重连。保留 tag 与手环端协议不冲突。
 *
 * 约束（SDK 硬性要求）：手环快应用的包名与签名必须与本 App 完全一致，
 * 否则 `launchWearApp` 会抛 AppNotInstalledException / 签名校验失败。
 * 因此手环端必须安装用同一 keystore 重签的配套 rpk，详见
 * `tools/band_book/README.md`。
 */
class BandBookPlugin : FlutterPlugin, ActivityAware, PluginRegistry.RequestPermissionsResultListener,
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    companion object {
        /** 不支持弦协议的机型（对齐弦电子书手机端 unsupportedDevices 名单）。 */
        private val UNSUPPORTED_DEVICES = listOf("小米手环8")
    }

    private lateinit var context: Context
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingScanResult: MethodChannel.Result? = null
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var directEvents: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var directSink: EventChannel.EventSink? = null
    private var node: Node? = null
    private var listeningNodeId: String? = null
    private val main = Handler(Looper.getMainLooper())
    private val directScanRequestCode = 7812
    private val connectionPrefs by lazy { context.getSharedPreferences("band_book_connection", Context.MODE_PRIVATE) }
    private val connectionModeKey = "connection_mode"
    private val directBluetooth by lazy { DirectBluetoothManager(context, main) { event ->
        main.post { directSink?.success(event) }
    } }

    private val onMessage = OnMessageReceivedListener { _, payload ->
        // SDK 回调线程不保证是主线程，EventSink 必须在主线程使用。
        val text = String(payload, Charsets.UTF_8)
        main.post { sink?.success(text) }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "fqapp/band-book").also {
            it.setMethodCallHandler(this)
        }
        events = EventChannel(binding.binaryMessenger, "fqapp/band-book/events").also {
            it.setStreamHandler(this)
        }
        directEvents = EventChannel(binding.binaryMessenger, "fqapp/band-book/direct-events").also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink?) { directSink = eventSink }
                override fun onCancel(arguments: Any?) { directSink = null }
            })
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        directEvents?.setStreamHandler(null)
        methods = null
        events = null
        directEvents = null
        sink = null
        directSink = null
        detachListener()
        directBluetooth.shutdown()
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        if (requestCode != directScanRequestCode) return false
        val pending = pendingScanResult ?: return true
        pendingScanResult = null
        if (grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }) {
            runDirectScan(pending)
        } else {
            pending.error("permission_denied", "블루투스 검색 권한이 필요합니다. 근처 기기 권한을 허용해 주세요.", null)
        }
        return true
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // 连接整条 Task 链套总超时守卫：xms-wearable 的 Task 在部分机型上
            // 可能永远不回调（对应「有时会连接超时」实际是干等），超时统一报
            // 「连接超时」而不是让 Dart 侧挂在 await 上。
            "getConnectionMode" -> result.success(connectionPrefs.getString(connectionModeKey, "xiaomi") ?: "xiaomi")
            "setConnectionMode" -> {
                val mode = call.argument<String>("mode")
                if (mode != "xiaomi" && mode != "direct") {
                    result.error("bad_args", "지원하지 않는 연결 방식입니다", null)
                } else {
                    connectionPrefs.edit().putString(connectionModeKey, mode).apply()
                    result.success(mode)
                }
            }
            "scanDirectDevices" -> requestDirectScan(result)
            "stopDirectScan" -> {
                stopDirectScan()
                result.success(null)
            }
            "connectDirectDevice" -> {
                val address = call.argument<String>("address")
                val transport = call.argument<String>("transport") ?: "ble"
                if (address.isNullOrBlank()) result.error("bad_args", "Bluetooth 주소가 없습니다.", null)
                else if (!hasDirectConnectPermission()) result.error("permission_denied", "먼저 주변 BLE 기기 검색을 실행해 근처 기기 권한을 허용해 주세요.", null)
                else when (transport) {
                    "ble" -> directBluetooth.connectGatt(address, result)
                    "spp" -> directBluetooth.connectSpp(address, result)
                    else -> result.error("bad_args", "지원하지 않는 전송 방식입니다.", null)
                }
            }
            "disconnectDirectDevice" -> {
                directBluetooth.disconnect()
                result.success(null)
            }
            "getDirectStatus" -> result.success(directBluetooth.status())
            "sendDirectBytes" -> {
                val data = call.argument<ByteArray>("data")
                if (data == null) result.error("bad_args", "전송할 바이트 데이터가 없습니다.", null)
                else directBluetooth.send(data, result)
            }
            "connect" -> connect(TimeoutResult(result, main, 15_000L))
            "send" -> {
                val text = call.argument<String>("message")
                if (text == null) {
                    result.error("bad_args", "message가 없습니다", null)
                } else {
                    send(text, result)
                }
            }
            "disconnect" -> {
                detachListener()
                node = null
                result.success(null)
            }
            "probe" -> probe(result)
            "appInstalled" -> {
                val current = node
                if (current == null) {
                    result.error("no_node", "밴드가 아직 연결되지 않았습니다", null)
                    return
                }
                Wearable.getNodeApi(context).isWearAppInstalled(current.id)
                    .addOnSuccessListener { result.success(it) }
                    .addOnFailureListener { result.error("check_failed", it.message, null) }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * 带总超时的 Result 守卫：任一 Task 链卡死时按超时回错误，
     * 只允许一次回包（后到的 success/error 丢弃）。
     */
    private class TimeoutResult(
        private val delegate: MethodChannel.Result,
        handler: Handler,
        timeoutMs: Long,
    ) : MethodChannel.Result {
        private val done = AtomicBoolean(false)
        private val timeoutRunnable = Runnable {
            if (done.compareAndSet(false, true)) {
                delegate.error(
                    "connect_timeout",
                    "연결 시간 초과: 밴드가 연결 목록에 있고 샤오미 스포츠 헬스가 백그라운드에서 실행 중인지 확인하세요",
                    null,
                )
            }
        }

        init {
            handler.postDelayed(timeoutRunnable, timeoutMs)
        }

        override fun success(result: Any?) {
            if (done.compareAndSet(false, true)) delegate.success(result)
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            if (done.compareAndSet(false, true)) delegate.error(errorCode, errorMessage, errorDetails)
        }

        override fun notImplemented() {
            if (done.compareAndSet(false, true)) delegate.notImplemented()
        }
    }

    /**
     * 幂等连接：已绑定且设备仍在连接列表里就直接复用。
     *
     * 重连本质上只需要重新挂监听 + 重新握手，不该每次把用户手环上的
     * 页面顶到前台；只有首次连接或设备换了才真的 launchWearApp。
     */
    private fun connect(result: MethodChannel.Result) {
        if ((connectionPrefs.getString(connectionModeKey, "xiaomi") ?: "xiaomi") == "direct") {
            result.error(
                "direct_not_ready",
                "직접 연결 모드는 현재 기기 검색 단계입니다. Redmi Watch 6 인증 및 데이터 통신 구현이 완료되기 전까지 Xiaomi SDK 모드로 연결해 주세요.",
                null,
            )
            return
        }
        val bound = node
        if (bound != null) {
            Wearable.getNodeApi(context).connectedNodes
                .addOnSuccessListener { nodes ->
                    val stillThere = nodes?.any { it.id == bound.id } == true
                    if (stillThere) {
                        attachListener(bound.id)
                        result.success(mapOf("id" to bound.id, "name" to bound.name))
                    } else {
                        detachListener()
                        node = null
                        pickAndLaunch(result)
                    }
                }
                .addOnFailureListener {
                    // 读列表失败不代表设备掉了，先按已绑定继续，让握手去判断。
                    attachListener(bound.id)
                    result.success(mapOf("id" to bound.id, "name" to bound.name))
                }
            return
        }
        pickAndLaunch(result)
    }

    private fun pickAndLaunch(result: MethodChannel.Result) {
        Wearable.getNodeApi(context).connectedNodes
            .addOnSuccessListener { nodes ->
                if (nodes.isNullOrEmpty()) {
                    result.error(
                        "no_device",
                        "연결된 밴드를 찾을 수 없습니다. 먼저 샤오미 스포츠 헬스를 열어 밴드를 연결하고 백그라운드 실행 상태를 유지하세요",
                        null,
                    )
                    return@addOnSuccessListener
                }
                // 前置机型检查（对齐弦电子书手机端 unsupportedDevices）：
                // 小米手环 8 的穿戴通道不支持弦协议，提前明说而不是握手超时。
                val target = nodes[0]
                val name = target.name ?: ""
                if (UNSUPPORTED_DEVICES.any { name.contains(it) }) {
                    result.error(
                        "unsupported_device",
                        "${name}은(는) 밴드 책 전송을 지원하지 않습니다 (이 기종의 웨어러블 채널은 弦 프로토콜을 지원하지 않음)",
                        null,
                    )
                    return@addOnSuccessListener
                }
                launchApp(target, result)
            }
            .addOnFailureListener {
                result.error(
                    "node_failed",
                    "기기 목록 읽기 실패: 샤오미 스포츠 헬스가 설치되어 있고 백그라운드에서 실행 중인지 확인하세요",
                    null,
                )
            }
    }

    /**
     * 连接分两条路径，差别只在授权弹窗什么时候出：
     *
     * - 已授权（重连常态）：查安装 → 拉起手环端 → 等接收页立稳 → 挂监听。
     * - 未授权（首连，或换包名/签名后授权被运动健康重置）：isWearAppInstalled
     *   等 NodeApi 调用在授权前一律返回 permission denied，先查安装会把
     *   流程掐死，授权弹窗永远出不来。所以先把「手环端」拉起来把屏幕唤醒，
     *   等约 0.3s 再询问授权（顺序反了用户在手环上确认时弹窗还没准备好），
     *   授权通过后才查安装状态。
     */
    private fun launchApp(target: Node, result: MethodChannel.Result) {
        val auth = Wearable.getAuthApi(context)
        val permissions = arrayOf<Permission?>(Permission.DEVICE_MANAGER)
        auth.checkPermissions(target.id, permissions)
            .addOnSuccessListener { granted ->
                val ok = granted != null && granted.isNotEmpty() && granted[0]
                if (ok) {
                    installAndLaunch(target, result)
                } else {
                    warmUpThenAuth(target, result)
                }
            }
            .addOnFailureListener {
                // 连权限查询都失败就按未授权处理：走拉起+询问，给用户授权的机会。
                warmUpThenAuth(target, result)
            }
    }

    private fun warmUpThenAuth(target: Node, result: MethodChannel.Result) {
        val nodeApi = Wearable.getNodeApi(context)
        // 未授权时 launchWearApp 也可能被拒：忽略失败——它的任务只是唤醒
        // 手环屏幕，让授权弹窗有更大机会被用户看到。
        nodeApi.launchWearApp(target.id, "/pages/push")
            .addOnSuccessListener { askAuthThenFinish(target, result) }
            .addOnFailureListener { askAuthThenFinish(target, result) }
    }

    private fun askAuthThenFinish(target: Node, result: MethodChannel.Result) {
        // 先启动手环端，等约 0.3s 让它站稳，再询问授权。
        main.postDelayed({
            Wearable.getAuthApi(context)
                .requestPermission(target.id, Permission.DEVICE_MANAGER)
                .addOnSuccessListener { installAndLaunch(target, result) }
                .addOnFailureListener {
                    result.error("auth_denied", "밴드 권한이 거부되었습니다. 샤오미 스포츠 헬스에서 이 앱을 허용하세요", null)
                }
        }, 300)
    }

    private fun installAndLaunch(target: Node, result: MethodChannel.Result) {
        val nodeApi = Wearable.getNodeApi(context)
        nodeApi.isWearAppInstalled(target.id)
            .addOnSuccessListener { installed ->
                if (!installed) {
                    result.error(
                        "app_missing",
                        "밴드에 짝이 맞는 예위 밴드 앱이 설치되어 있지 않습니다. 같은 서명의 rpk를 먼저 설치하세요 (프로젝트 tools/band_book/README.md 참고)",
                        null,
                    )
                    return@addOnSuccessListener
                }
                // 手环端的接收页由弦电子书提供：/pages/push。
                nodeApi.launchWearApp(target.id, "/pages/push")
                    .addOnSuccessListener {
                        // 等约 0.3s 让接收页立起来，Dart 握手不会扑空。
                        main.postDelayed({
                            node = target
                            attachListener(target.id)
                            result.success(mapOf("id" to target.id, "name" to target.name))
                        }, 300)
                    }
                    .addOnFailureListener { error ->
                        result.error(
                            "launch_failed",
                            "밴드 앱 열기 실패: ${error.message}. 밴드 화면이 켜져 있고 다른 앱이 실행 중이 아닌지 확인하세요",
                            null,
                        )
                    }
            }
            .addOnFailureListener { error ->
                result.error(
                    "check_failed",
                    "밴드 앱 확인 실패: ${error.message}. 샤오미 스포츠 헬스가 백그라운드에서 실행 중이고 시스템 설정에서 이 앱에 앱 정보 읽기 권한이 부여되었는지 확인하세요",
                    null,
                )
            }
    }

    private fun requiredDirectScanPermissions(): Array<String> = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    } else {
        arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION)
    }

    private fun requestDirectScan(result: MethodChannel.Result) {
        val host = activity
        if (host == null) {
            result.error("no_activity", "블루투스 검색을 시작할 수 없습니다. 앱 화면에서 다시 시도해 주세요.", null)
            return
        }
        val missing = requiredDirectScanPermissions().filter {
            ContextCompat.checkSelfPermission(host, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
            if (pendingScanResult != null) {
                result.error("scan_busy", "이미 블루투스 권한 요청이 진행 중입니다.", null)
                return
            }
            pendingScanResult = result
            ActivityCompat.requestPermissions(host, missing.toTypedArray(), directScanRequestCode)
            return
        }
        runDirectScan(result)
    }

    private fun runDirectScan(result: MethodChannel.Result) {
        directBluetooth.scan(result)
    }

    private fun stopDirectScan() {
        directBluetooth.stopScan()
    }

    private fun hasDirectConnectPermission(): Boolean {
        val host = activity ?: return false
        val required = requiredDirectScanPermissions()
        return required.all { ContextCompat.checkSelfPermission(host, it) == PackageManager.PERMISSION_GRANTED }
    }

    /** 链路探活：仅供 Dart 侧的空闲看门狗兜底确认。 */
    private fun probe(result: MethodChannel.Result) {
        val current = node
        if (current == null) {
            result.success(false)
            return
        }
        Wearable.getNodeApi(context).connectedNodes
            .addOnSuccessListener { nodes ->
                val alive = nodes?.any { it.id == current.id } == true
                if (!alive) {
                    detachListener()
                    node = null
                }
                result.success(alive)
            }
            .addOnFailureListener { result.success(false) }
    }

    private fun attachListener(nodeId: String) {
        if (listeningNodeId == nodeId) return
        detachListener()
        Wearable.getMessageApi(context).addListener(nodeId, onMessage)
            .addOnSuccessListener { listeningNodeId = nodeId }
            .addOnFailureListener { }
    }

    private fun detachListener() {
        val id = listeningNodeId ?: return
        listeningNodeId = null
        Wearable.getMessageApi(context).removeListener(id)
    }

    private fun send(text: String, result: MethodChannel.Result) {
        val current = node
        if (current == null) {
            result.error("no_node", "밴드가 아직 연결되지 않았습니다", null)
            return
        }
        Wearable.getMessageApi(context).sendMessage(current.id, text.toByteArray(Charsets.UTF_8))
            .addOnSuccessListener { result.success(null) }
            .addOnFailureListener { error ->
                // 一条消息发不出去通常意味着节点已经掉了：主动告诉 Dart 侧重连，
                // 而不是让它在 25s 分片超时里干等。
                val current2 = node
                if (current2 != null) {
                    detachListener()
                    node = null
                }
                emitLinkBroken(error.message ?: "send_failed")
                result.error("send_failed", error.message, null)
            }
    }

    /** 向 Dart 侧投递一条链路控制帧（tag 为保留名，不会与手环协议冲突）。 */
    private fun emitLinkBroken(reason: String) {
        val frame = JSONObject()
            .put("tag", "__link__")
            .put("event", "broken")
            .put("reason", reason)
            .toString()
        main.post { sink?.success(frame) }
    }
}
