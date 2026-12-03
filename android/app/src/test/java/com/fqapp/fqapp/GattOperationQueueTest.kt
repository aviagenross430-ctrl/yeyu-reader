package com.fqapp.fqapp

import com.fqapp.fqapp.GattOperationQueue.Kind
import com.fqapp.fqapp.GattOperationQueue.Op
import com.fqapp.fqapp.GattOperationQueue.Outcome
import com.fqapp.fqapp.GattOperationQueue.Result
import com.fqapp.fqapp.GattOperationQueue.Start
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Behaviour tests for [GattOperationQueue]. They run on the JVM with real (short)
 * delays; the queue has no Android dependency.
 */
class GattOperationQueueTest {
    private val queue = GattOperationQueue()

    @After
    fun tearDown() = queue.shutdown()

    private class Recorder {
        val events = ConcurrentLinkedQueue<String>()
        val results = ConcurrentLinkedQueue<Pair<String, Result>>()
        fun log(e: String) { events.add(e) }
    }

    private fun op(
        name: String,
        rec: Recorder,
        kind: Kind = Kind.WRITE,
        timeoutMs: Long = 2_000,
        busyRetries: Int = 5,
        busyDelayMs: Long = 5,
        settleMs: Long = 0,
        timeoutIsSuccess: Boolean = false,
        done: CountDownLatch? = null,
        start: () -> Start = { Start.STARTED },
    ) = Op(
        name = name, kind = kind, timeoutMs = timeoutMs, busyRetries = busyRetries,
        busyDelayMs = busyDelayMs, settleMs = settleMs, timeoutIsSuccess = timeoutIsSuccess,
        start = { rec.log("start:$name"); start() },
        onResult = { r -> rec.results.add(name to r); rec.log("done:$name"); done?.countDown() },
    )

    private fun await(latch: CountDownLatch) =
        assertTrue("timed out waiting", latch.await(3, TimeUnit.SECONDS))

    @Test
    fun secondOperationWaitsForTheFirstCallback() {
        val rec = Recorder()
        val both = CountDownLatch(2)
        queue.enqueue(op("a", rec, done = both))
        queue.enqueue(op("b", rec, done = both))
        Thread.sleep(150)
        // b must not have started while a is still waiting for its callback.
        assertEquals(listOf("start:a"), rec.events.toList())
        queue.complete(Kind.WRITE, 0)
        Thread.sleep(50)
        queue.complete(Kind.WRITE, 0)
        await(both)
        assertEquals(listOf("start:a", "done:a", "start:b", "done:b"), rec.events.toList())
        assertTrue(rec.results.all { it.second.ok })
    }

    @Test
    fun busyStartIsRetriedUntilTheStackAccepts() {
        val rec = Recorder()
        val calls = AtomicInteger()
        val done = CountDownLatch(1)
        queue.enqueue(op("w", rec, done = done) {
            if (calls.incrementAndGet() < 4) Start.BUSY else Start.STARTED
        })
        Thread.sleep(150)
        queue.complete(Kind.WRITE, 0)
        await(done)
        assertEquals(4, calls.get())
        assertEquals(Outcome.SUCCESS, rec.results.first().second.outcome)
    }

    @Test
    fun busyGivesUpAfterTheRetryBudget() {
        val rec = Recorder()
        val calls = AtomicInteger()
        val done = CountDownLatch(1)
        queue.enqueue(op("w", rec, busyRetries = 3, done = done) { calls.incrementAndGet(); Start.BUSY })
        await(done)
        assertEquals(1 + 3, calls.get())
        assertEquals(Outcome.BUSY_EXHAUSTED, rec.results.first().second.outcome)
    }

    @Test
    fun hardStartFailureDoesNotBlockLaterOperations() {
        val rec = Recorder()
        val done = CountDownLatch(2)
        queue.enqueue(op("bad", rec, done = done) { Start.FAILED })
        queue.enqueue(op("good", rec, done = done))
        Thread.sleep(100)
        queue.complete(Kind.WRITE, 0)
        await(done)
        val byName = rec.results.toMap()
        assertEquals(Outcome.START_FAILED, byName.getValue("bad").outcome)
        assertEquals(Outcome.SUCCESS, byName.getValue("good").outcome)
    }

    @Test
    fun throwingStartIsTreatedAsFailure() {
        val rec = Recorder()
        val done = CountDownLatch(1)
        queue.enqueue(op("boom", rec, done = done) { throw IllegalStateException("dead object") })
        await(done)
        assertEquals(Outcome.START_FAILED, rec.results.first().second.outcome)
    }

    @Test
    fun nonZeroStatusIsReportedAsFailureWithThatStatus() {
        val rec = Recorder()
        val done = CountDownLatch(1)
        queue.enqueue(op("w", rec, done = done))
        Thread.sleep(50)
        queue.complete(Kind.WRITE, 133)
        await(done)
        val r = rec.results.first().second
        assertEquals(Outcome.FAILED, r.outcome)
        assertEquals(133, r.status)
        assertFalse(r.ok)
    }

    @Test
    fun timeoutFailsTheOperationAndMovesOn() {
        val rec = Recorder()
        val done = CountDownLatch(2)
        queue.enqueue(op("stuck", rec, timeoutMs = 60, done = done))
        queue.enqueue(op("next", rec, done = done))
        Thread.sleep(200)
        queue.complete(Kind.WRITE, 0) // finishes "next"
        await(done)
        val byName = rec.results.toMap()
        assertEquals(Outcome.TIMEOUT, byName.getValue("stuck").outcome)
        assertTrue(byName.getValue("stuck").timedOut)
        assertEquals(Outcome.SUCCESS, byName.getValue("next").outcome)
    }

    @Test
    fun timeoutCanCountAsSuccessForWriteWithoutResponse() {
        val rec = Recorder()
        val done = CountDownLatch(1)
        queue.enqueue(op("nr", rec, timeoutMs = 40, timeoutIsSuccess = true, done = done))
        await(done)
        val r = rec.results.first().second
        assertTrue(r.ok)
        assertTrue(r.timedOut)
    }

    @Test
    fun callbackOfAnotherKindIsIgnored() {
        val rec = Recorder()
        val done = CountDownLatch(1)
        queue.enqueue(op("read", rec, kind = Kind.READ, done = done))
        Thread.sleep(50)
        queue.complete(Kind.WRITE, 0)
        queue.complete(Kind.DESCRIPTOR, 0)
        Thread.sleep(80)
        assertEquals(0, rec.results.size)
        queue.complete(Kind.READ, 0)
        await(done)
        assertTrue(rec.results.first().second.ok)
    }

    @Test
    fun lateCallbackFromATimedOutOperationDoesNotFinishTheNextOneOfAnotherKind() {
        val rec = Recorder()
        val firstDone = CountDownLatch(1)
        val secondDone = CountDownLatch(1)
        queue.enqueue(op("probe", rec, kind = Kind.READ, timeoutMs = 50, done = firstDone))
        queue.enqueue(op("write", rec, kind = Kind.WRITE, done = secondDone))
        await(firstDone) // probe timed out, write is now in flight
        Thread.sleep(30)
        queue.complete(Kind.READ, 0) // the late read callback finally arrives
        Thread.sleep(80)
        assertEquals("write must still be waiting", 1, rec.results.size)
        queue.complete(Kind.WRITE, 0)
        await(secondDone)
        assertEquals(Outcome.SUCCESS, rec.results.toMap().getValue("write").outcome)
    }

    @Test
    fun callbackWhileStillRetryingBusyIsIgnored() {
        val rec = Recorder()
        val calls = AtomicInteger()
        val done = CountDownLatch(1)
        queue.enqueue(op("w", rec, busyRetries = 20, busyDelayMs = 20, done = done) {
            if (calls.incrementAndGet() < 5) Start.BUSY else Start.STARTED
        })
        Thread.sleep(30)
        queue.complete(Kind.WRITE, 0) // belongs to some earlier operation
        Thread.sleep(40)
        assertEquals(0, rec.results.size)
        Thread.sleep(150)
        queue.complete(Kind.WRITE, 0)
        await(done)
        assertTrue(rec.results.first().second.ok)
    }

    @Test
    fun settleDelayPacesConsecutiveOperations() {
        val rec = Recorder()
        val startTimes = ConcurrentLinkedQueue<Long>()
        val done = CountDownLatch(2)
        queue.enqueue(op("a", rec, settleMs = 80, done = done) { startTimes.add(System.nanoTime()); Start.STARTED })
        queue.enqueue(op("b", rec, done = done) { startTimes.add(System.nanoTime()); Start.STARTED })
        Thread.sleep(30)
        val completedAt = System.nanoTime()
        queue.complete(Kind.WRITE, 0)
        Thread.sleep(250)
        queue.complete(Kind.WRITE, 0)
        await(done)
        val bStart = startTimes.toList()[1]
        val gapMs = (bStart - completedAt) / 1_000_000
        assertTrue("expected >= ~80ms pacing, was ${gapMs}ms", gapMs >= 70)
    }

    @Test
    fun cancelAllFailsEverythingAndTheQueueStaysUsable() {
        val rec = Recorder()
        val cancelled = CountDownLatch(3)
        queue.enqueue(op("a", rec, done = cancelled))
        queue.enqueue(op("b", rec, done = cancelled))
        queue.enqueue(op("c", rec, done = cancelled))
        Thread.sleep(50)
        queue.cancelAll()
        await(cancelled)
        assertTrue(rec.results.all { it.second.outcome == Outcome.CANCELLED })
        assertEquals("only the first was ever started", listOf("start:a"), rec.events.filter { it.startsWith("start:") })

        val after = CountDownLatch(1)
        queue.enqueue(op("again", rec, done = after))
        Thread.sleep(50)
        queue.complete(Kind.WRITE, 0)
        await(after)
        assertEquals(Outcome.SUCCESS, rec.results.toMap().getValue("again").outcome)
    }

    @Test
    fun enqueueAfterShutdownIsCancelledOrDropped() {
        val rec = Recorder()
        queue.shutdown()
        queue.enqueue(op("late", rec))
        Thread.sleep(150)
        assertFalse(rec.events.contains("start:late"))
    }
}
