package com.fqapp.fqapp

import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BleLinkPolicyTest {
    private val read = BleLinkPolicy.PROPERTY_READ
    private val writeNr = BleLinkPolicy.PROPERTY_WRITE_NO_RESPONSE
    private val write = BleLinkPolicy.PROPERTY_WRITE
    private val notify = BleLinkPolicy.PROPERTY_NOTIFY
    private val indicate = BleLinkPolicy.PROPERTY_INDICATE

    private fun ch(uuid: UUID, props: Int) = GattCharInfo(uuid, props)
    private val c50 = BleLinkPolicy.CHAR_PROBE
    private val c5e = BleLinkPolicy.CHAR_5E
    private val c5f = BleLinkPolicy.CHAR_5F

    @Test
    fun uuidsUseTheBluetoothBaseUuidWithTheShortIdAtTheStart() {
        assertEquals(UUID.fromString("0000fe95-0000-1000-8000-00805f9b34fb"), BleLinkPolicy.XIAOMI_SERVICE)
        assertEquals(UUID.fromString("0000005e-0000-1000-8000-00805f9b34fb"), c5e)
        assertEquals(UUID.fromString("0000005f-0000-1000-8000-00805f9b34fb"), c5f)
        assertEquals(UUID.fromString("00000050-0000-1000-8000-00805f9b34fb"), c50)
    }

    @Test
    fun usesTheReferenceDirectionNotifyOn5eWriteOn5f() {
        val sel = BleLinkPolicy.selectXiaomiChannel(
            listOf(ch(c50, read), ch(c5e, notify or writeNr), ch(c5f, notify or writeNr)),
        )
        assertEquals(c5e, sel.notify?.uuid)
        assertEquals(c5f, sel.write?.uuid)
        assertEquals(c50, sel.probe?.uuid)
        assertTrue(sel.usable)
    }

    @Test
    fun fallsBackToTheOtherDirectionWhenPropertiesDemandIt() {
        // 5f is the only one that can notify, 5e the only one that can be written.
        val sel = BleLinkPolicy.selectXiaomiChannel(listOf(ch(c5e, writeNr), ch(c5f, notify)))
        assertEquals(c5f, sel.notify?.uuid)
        assertEquals(c5e, sel.write?.uuid)
        assertTrue(sel.usable)
    }

    @Test
    fun writeSideAvoidsTheNotifyCharacteristicWhenAnotherWorks() {
        // 5e does both; 5f can only be written: notify must be 5e and write 5f.
        val sel = BleLinkPolicy.selectXiaomiChannel(listOf(ch(c5e, notify or write), ch(c5f, write)))
        assertEquals(c5e, sel.notify?.uuid)
        assertEquals(c5f, sel.write?.uuid)
    }

    @Test
    fun aSingleCharacteristicMayServeBothDirectionsIfNothingElseExists() {
        val sel = BleLinkPolicy.selectXiaomiChannel(listOf(ch(c5f, notify or writeNr)))
        assertEquals(c5f, sel.notify?.uuid)
        assertEquals(c5f, sel.write?.uuid)
        assertTrue(sel.usable)
    }

    @Test
    fun notUsableWithoutAnyNotifyOrWritableCharacteristic() {
        assertFalse(BleLinkPolicy.selectXiaomiChannel(listOf(ch(c5e, write), ch(c5f, write))).usable)
        assertFalse(BleLinkPolicy.selectXiaomiChannel(listOf(ch(c5e, notify), ch(c5f, notify))).usable)
        assertFalse(BleLinkPolicy.selectXiaomiChannel(emptyList()).usable)
    }

    @Test
    fun probeNeedsTheReadProperty() {
        assertNull(BleLinkPolicy.selectXiaomiChannel(listOf(ch(c50, write), ch(c5e, notify), ch(c5f, write))).probe)
        assertNull(BleLinkPolicy.selectXiaomiChannel(listOf(ch(c5e, notify), ch(c5f, write))).probe)
    }

    @Test
    fun maxPayloadIsMtuMinusAttHeaderAndNeverBelowTwenty() {
        assertEquals(244, BleLinkPolicy.maxPayload(247))
        assertEquals(20, BleLinkPolicy.maxPayload(23))
        assertEquals(20, BleLinkPolicy.maxPayload(0))
        assertEquals(514, BleLinkPolicy.maxPayload(517))
    }

    @Test
    fun theCoresBleChunkFitsTheRequestedMtuButNotTheDefault() {
        val coreBleChunk = 244
        assertTrue(coreBleChunk <= BleLinkPolicy.maxPayload(BleLinkPolicy.REQUESTED_MTU))
        assertFalse(coreBleChunk <= BleLinkPolicy.maxPayload(BleLinkPolicy.DEFAULT_MTU))
    }

    @Test
    fun connectIsRetriedOnceThenGivesUp() {
        assertTrue(BleLinkPolicy.shouldRetryConnect(attempt = 1))
        assertFalse(BleLinkPolicy.shouldRetryConnect(attempt = 2))
        assertFalse(BleLinkPolicy.shouldRetryConnect(attempt = 3))
    }

    @Test
    fun writeTypeAndCccdChoices() {
        assertTrue(BleLinkPolicy.prefersNoResponse(writeNr or write))
        assertFalse(BleLinkPolicy.prefersNoResponse(write))
        assertTrue(BleLinkPolicy.usesNotification(notify))
        assertTrue(BleLinkPolicy.usesNotification(notify or indicate))
        assertFalse(BleLinkPolicy.usesNotification(indicate))
    }

    @Test
    fun apiStatusCodesMapToQueueStartStates() {
        assertEquals(GattOperationQueue.Start.STARTED, BleLinkPolicy.startFromStatusCode(0))
        assertEquals(GattOperationQueue.Start.BUSY, BleLinkPolicy.startFromStatusCode(201))
        assertEquals(GattOperationQueue.Start.FAILED, BleLinkPolicy.startFromStatusCode(4))
    }
}
