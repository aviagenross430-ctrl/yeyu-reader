package com.fqapp.fqapp

import java.util.ArrayDeque
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Runs GATT operations strictly one at a time.
 *
 * Android's GATT client accepts a single outstanding operation. Starting a
 * second one before the first one's callback fired makes the call fail
 * immediately (a `false` return, or ERROR_GATT_WRITE_REQUEST_BUSY on API 33+).
 * For the Xiaomi link that is destructive: the L1/SAR layer reads a failed
 * write as a lost frame, resets the session and retries, which tends to repeat.
 *
 * Every read, descriptor write and characteristic write therefore goes through
 * this queue. An operation is "started" by the caller-supplied [Op.start]
 * lambda, and finishes when [complete] is called from the matching
 * `BluetoothGattCallback` method, when [Op.timeoutMs] passes, or when the queue
 * is cancelled.
 *
 * The class has no Android dependency so its behaviour can be unit tested on
 * the JVM. All internal state lives on one scheduler thread; [enqueue],
 * [complete], [cancelAll] and [shutdown] are safe to call from any thread, and
 * [Op.onResult] is invoked on that scheduler thread, so it must stay short
 * (hop to another thread for real work).
 */
internal class GattOperationQueue(
    private val executor: ScheduledExecutorService = newExecutor(),
    private val ownsExecutor: Boolean = true,
) {
    /** What [Op.start] reports after trying to launch the GATT call. */
    enum class Start {
        /** The stack accepted the call; a callback (or the timeout) will finish it. */
        STARTED,

        /** The stack is busy with something else; try again shortly. */
        BUSY,

        /** The call cannot work (disconnected, bad state); do not retry. */
        FAILED,
    }

    /** Callback families. A callback only finishes an operation of the same kind. */
    enum class Kind { WRITE, READ, DESCRIPTOR }

    enum class Outcome { SUCCESS, FAILED, START_FAILED, BUSY_EXHAUSTED, TIMEOUT, CANCELLED }

    data class Result(
        val outcome: Outcome,
        /** GATT status from the callback, when there was one. */
        val status: Int = 0,
        /** True when the operation was ended by its timeout (even if that counts as success). */
        val timedOut: Boolean = false,
    ) {
        val ok: Boolean get() = outcome == Outcome.SUCCESS
    }

    class Op(
        val name: String,
        val kind: Kind,
        /** How long to wait for the callback once the stack accepted the call. */
        val timeoutMs: Long,
        /** How many times a BUSY start is retried before giving up. */
        val busyRetries: Int = DEFAULT_BUSY_RETRIES,
        val busyDelayMs: Long = DEFAULT_BUSY_DELAY_MS,
        /** Quiet time after this operation finishes before the next one starts. */
        val settleMs: Long = 0,
        /**
         * Treat a timeout as success. Used for write-without-response, where some
         * stacks never report completion; the pacing delay still applies.
         */
        val timeoutIsSuccess: Boolean = false,
        val start: () -> Start,
        val onResult: (Result) -> Unit,
    )

    // ---- state: touched only on the executor thread -----------------------

    private val pending = ArrayDeque<Op>()
    private var current: Op? = null
    private var currentStarted = false
    private var timeoutFuture: ScheduledFuture<*>? = null
    private var busyAttempts = 0
    private var settling = false
    private var closed = false

    fun enqueue(op: Op) = post {
        if (closed) {
            deliver(op, Result(Outcome.CANCELLED))
            return@post
        }
        pending.addLast(op)
        pump()
    }

    /**
     * Reports a GATT callback. Ignored unless an operation of [kind] has been
     * started and is still waiting, which also discards late callbacks of an
     * operation that already timed out.
     */
    fun complete(kind: Kind, status: Int) = post {
        val op = current ?: return@post
        if (!currentStarted || op.kind != kind) return@post
        finish(op, Result(if (status == 0) Outcome.SUCCESS else Outcome.FAILED, status))
    }

    /** Fails the running operation and everything waiting, then keeps accepting new work. */
    fun cancelAll() = post { cancelEverything() }

    /** Cancels everything and stops accepting work. */
    fun shutdown() {
        post {
            closed = true
            cancelEverything()
        }
        if (ownsExecutor) {
            try {
                executor.shutdown()
            } catch (_: SecurityException) {
            }
        }
    }

    // ---- executor-thread internals ----------------------------------------

    private fun pump() {
        if (closed || current != null || settling) return
        val op = pending.pollFirst() ?: return
        current = op
        currentStarted = false
        busyAttempts = 0
        tryStart(op)
    }

    private fun tryStart(op: Op) {
        if (closed || current !== op) return
        val started = try {
            op.start()
        } catch (_: Throwable) {
            Start.FAILED
        }
        when (started) {
            Start.STARTED -> {
                currentStarted = true
                timeoutFuture = schedule(op.timeoutMs) { onTimeout(op) }
            }
            Start.BUSY -> {
                if (busyAttempts < op.busyRetries) {
                    busyAttempts++
                    schedule(op.busyDelayMs) { tryStart(op) }
                } else {
                    finish(op, Result(Outcome.BUSY_EXHAUSTED))
                }
            }
            Start.FAILED -> finish(op, Result(Outcome.START_FAILED))
        }
    }

    private fun onTimeout(op: Op) {
        if (current !== op || !currentStarted) return
        finish(
            op,
            if (op.timeoutIsSuccess) Result(Outcome.SUCCESS, timedOut = true)
            else Result(Outcome.TIMEOUT, timedOut = true),
        )
    }

    private fun finish(op: Op, result: Result) {
        timeoutFuture?.cancel(false)
        timeoutFuture = null
        current = null
        currentStarted = false
        deliver(op, result)
        if (op.settleMs > 0 && !closed) {
            settling = true
            schedule(op.settleMs) {
                settling = false
                pump()
            }
        } else {
            pump()
        }
    }

    private fun cancelEverything() {
        timeoutFuture?.cancel(false)
        timeoutFuture = null
        settling = false
        val running = current
        current = null
        currentStarted = false
        if (running != null) deliver(running, Result(Outcome.CANCELLED))
        while (true) {
            val op = pending.pollFirst() ?: break
            deliver(op, Result(Outcome.CANCELLED))
        }
    }

    private fun deliver(op: Op, result: Result) {
        try {
            op.onResult(result)
        } catch (_: Throwable) {
            // A faulty listener must not stall the queue.
        }
    }

    private fun post(block: () -> Unit) {
        try {
            executor.execute(block)
        } catch (_: RejectedExecutionException) {
            // Executor already shut down: the queue is closed.
        }
    }

    private fun schedule(delayMs: Long, block: () -> Unit): ScheduledFuture<*>? = try {
        executor.schedule(block, delayMs, TimeUnit.MILLISECONDS)
    } catch (_: RejectedExecutionException) {
        null
    }

    companion object {
        const val DEFAULT_BUSY_RETRIES = 50
        const val DEFAULT_BUSY_DELAY_MS = 10L

        private fun newExecutor(): ScheduledExecutorService =
            ScheduledThreadPoolExecutor(1) { runnable ->
                Thread(runnable, "Yeyu-GattQueue").apply { isDaemon = true }
            }.apply {
                setExecuteExistingDelayedTasksAfterShutdownPolicy(false)
                removeOnCancelPolicy = true
            }
    }
}
