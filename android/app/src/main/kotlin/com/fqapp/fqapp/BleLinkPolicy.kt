package com.fqapp.fqapp

import java.util.UUID

/** A GATT characteristic reduced to what the selection logic needs. */
internal data class GattCharInfo(val uuid: UUID, val properties: Int) {
    fun supports(mask: Int): Boolean = properties and mask != 0
}

/** The Xiaomi FE95 data path chosen from a service's characteristics. */
internal data class XiaomiChannel(
    /** Characteristic the watch notifies on (we subscribe to it). */
    val notify: GattCharInfo?,
    /** Characteristic we write protocol frames to. */
    val write: GattCharInfo?,
    /** 0050: read once before protocol traffic so pairing/encryption finishes first. */
    val probe: GattCharInfo?,
) {
    val usable: Boolean get() = notify != null && write != null
}

/**
 * Constants and decisions for the direct BLE link that do not need Android
 * classes, kept here so they can be unit tested on the JVM.
 */
internal object BleLinkPolicy {
    // Characteristic property bits (same values as BluetoothGattCharacteristic.PROPERTY_*).
    const val PROPERTY_READ = 0x02
    const val PROPERTY_WRITE_NO_RESPONSE = 0x04
    const val PROPERTY_WRITE = 0x08
    const val PROPERTY_NOTIFY = 0x10
    const val PROPERTY_INDICATE = 0x20

    const val GATT_SUCCESS = 0

    /** BluetoothStatusCodes.ERROR_GATT_WRITE_REQUEST_BUSY (API 33+). */
    const val STATUS_GATT_WRITE_REQUEST_BUSY = 201

    /**
     * The core sends 244-byte chunks on BLE, which fits a 247-byte ATT MTU
     * (247 - 3 bytes of ATT header). The default MTU of 23 only carries 20.
     */
    const val REQUESTED_MTU = 247
    const val DEFAULT_MTU = 23
    private const val ATT_HEADER_BYTES = 3

    /** Total tries for a GATT connect that fails immediately (status 133 and friends). */
    const val CONNECT_ATTEMPTS = 2
    const val CONNECT_RETRY_DELAY_MS = 600L

    private val BASE_UUID_SUFFIX = "-0000-1000-8000-00805f9b34fb"

    private fun shortUuid(id: Int): UUID = UUID.fromString("%08x%s".format(id, BASE_UUID_SUFFIX))

    val XIAOMI_SERVICE: UUID = shortUuid(0xfe95)
    val CHAR_PROBE: UUID = shortUuid(0x0050)
    val CHAR_5E: UUID = shortUuid(0x005e)
    val CHAR_5F: UUID = shortUuid(0x005f)

    /** Largest single GATT write that fits the negotiated MTU. Never below the 20-byte default. */
    fun maxPayload(mtu: Int): Int = (mtu - ATT_HEADER_BYTES).coerceAtLeast(DEFAULT_MTU - ATT_HEADER_BYTES)

    /**
     * Whether another connect attempt should follow a failure. Only failures that
     * arrive straight away are retried; a connect that sat out its timeout means
     * the watch is out of range, which retrying does not fix.
     */
    fun shouldRetryConnect(attempt: Int, maxAttempts: Int = CONNECT_ATTEMPTS): Boolean = attempt < maxAttempts

    /** Prefer write-without-response when offered: it is what the reference host uses. */
    fun prefersNoResponse(properties: Int): Boolean = properties and PROPERTY_WRITE_NO_RESPONSE != 0

    /**
     * Notification unless the characteristic only offers indications. Indications
     * need an ATT confirmation per packet, which slows a bulk transfer.
     */
    fun usesNotification(properties: Int): Boolean =
        properties and PROPERTY_NOTIFY != 0 || properties and PROPERTY_INDICATE == 0

    /** Maps the Int returned by API 33+ GATT calls to a queue start state. */
    fun startFromStatusCode(code: Int): GattOperationQueue.Start = when (code) {
        GATT_SUCCESS -> GattOperationQueue.Start.STARTED
        STATUS_GATT_WRITE_REQUEST_BUSY -> GattOperationQueue.Start.BUSY
        else -> GattOperationQueue.Start.FAILED
    }

    /**
     * Picks the FE95 data path.
     *
     * Direction follows the reference host (AstroBox's BTSpp.kt): it subscribes
     * to 005E and writes to 005F. A candidate is only accepted if the properties
     * Android reports allow that direction, so a watch that lays this out
     * differently still resolves to something usable. When a characteristic
     * could serve either way, the write side avoids the notify one if another
     * choice exists.
     */
    fun selectXiaomiChannel(chars: List<GattCharInfo>): XiaomiChannel {
        fun find(uuid: UUID) = chars.firstOrNull { it.uuid == uuid }
        val c5e = find(CHAR_5E)
        val c5f = find(CHAR_5F)
        val notifyMask = PROPERTY_NOTIFY or PROPERTY_INDICATE
        val writeMask = PROPERTY_WRITE or PROPERTY_WRITE_NO_RESPONSE

        val notify = listOfNotNull(c5e, c5f).firstOrNull { it.supports(notifyMask) }
        val writable = listOfNotNull(c5f, c5e).filter { it.supports(writeMask) }
        val write = writable.firstOrNull { it != notify } ?: writable.firstOrNull()
        val probe = find(CHAR_PROBE)?.takeIf { it.supports(PROPERTY_READ) }
        return XiaomiChannel(notify = notify, write = write, probe = probe)
    }
}
