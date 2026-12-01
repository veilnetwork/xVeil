package network.veil.xveil

import java.util.concurrent.atomic.AtomicInteger

/** Main-thread coordinator for independent mic/camera requests sharing one OS prompt. */
internal class MediaPermissionQueue(
    private val granted: (String) -> Boolean,
    private val launch: (String, Int) -> Unit,
) {
    enum class Outcome { ALLOWED, DENIED, UNAVAILABLE }

    data class PendingPrompt(val permission: String, val code: Int)

    private class Prompt(
        val pending: PendingPrompt,
        var waiters: MutableList<(Outcome) -> Unit>?,
    )

    private var active: Prompt? = null
    private val queued = linkedMapOf<String, MutableList<(Outcome) -> Unit>>()
    private var closed = false
    private var pumping = false
    private var completing = false

    val pendingPrompt: PendingPrompt? get() = active?.pending

    fun restorePendingPrompt(prompt: PendingPrompt) {
        if (closed || active != null || prompt.code !in FIRST_CODE..LAST_CODE) return
        active = Prompt(prompt, null)
        nextRequestCode.compareAndSet(prompt.code, advanceCode(prompt.code))
    }

    fun request(permission: String, result: (Outcome) -> Unit) {
        if (closed) { deliver(listOf(result), Outcome.UNAVAILABLE); return }
        if (isGranted(permission)) { deliver(listOf(result), Outcome.ALLOWED); return }
        val waiters = active?.takeIf { it.pending.permission == permission }?.waiters
            ?: queued[permission]
        if (waiters != null) {
            if (waiters.size < MAX_WAITERS) waiters.add(result)
            else deliver(listOf(result), Outcome.UNAVAILABLE)
            return
        }
        // MainActivity only maps to RECORD_AUDIO/CAMERA. Keep the bound here
        // too, so repeated starts while an OS sheet is open retain no unbounded work.
        if (queued.size + (if (active?.waiters == null) 0 else 1) >= MAX_PERMISSIONS) {
            deliver(listOf(result), Outcome.UNAVAILABLE)
            return
        }
        queued[permission] = mutableListOf(result)
        pump()
    }

    fun complete(requestCode: Int, readOutcome: (String) -> Outcome) {
        val prompt = active?.takeIf { it.pending.code == requestCode } ?: return
        val outcome = try { readOutcome(prompt.pending.permission) }
            catch (_: Exception) { Outcome.UNAVAILABLE }
        active = null
        completing = true
        try { deliver(prompt.waiters.orEmpty(), outcome) }
        finally { completing = false }
        pump()
    }

    /** Release the Flutter replies while Android still owns the open permission sheet. */
    fun detachWaiters() {
        val waiters = active?.waiters.orEmpty() + queued.values.flatten()
        active?.waiters = null
        queued.clear()
        deliver(waiters, Outcome.UNAVAILABLE)
    }

    fun close() {
        if (closed) return
        closed = true
        detachWaiters()
        active = null
    }

    private fun isGranted(permission: String) = try { granted(permission) } catch (_: Exception) { false }

    private fun pump() {
        if (closed || pumping || completing || active != null) return
        pumping = true
        try {
            while (!closed && active == null && queued.isNotEmpty()) {
                val (permission, waiters) = queued.entries.first()
                queued.remove(permission)
                if (isGranted(permission)) {
                    deliver(waiters, Outcome.ALLOWED)
                } else {
                    val code = nextRequestCode.getAndUpdate(::advanceCode)
                    active = Prompt(PendingPrompt(permission, code), waiters)
                    try { launch(permission, code) }
                    catch (_: Exception) { complete(code) { Outcome.UNAVAILABLE } }
                }
            }
        } finally { pumping = false }
    }

    private fun deliver(results: List<(Outcome) -> Unit>, outcome: Outcome) {
        for (result in results) {
            // A detached Flutter reply must not orphan the other waiters.
            try { result(outcome) } catch (_: Exception) { }
        }
    }

    private companion object {
        const val MAX_PERMISSIONS = 2
        const val MAX_WAITERS = 16
        // A recreated Activity can receive the previous Activity's permission result.
        const val FIRST_CODE = 0x4D00
        const val LAST_CODE = 0x4FFF
        val nextRequestCode = AtomicInteger(FIRST_CODE)
        fun advanceCode(code: Int): Int = if (code == LAST_CODE) FIRST_CODE else code + 1
    }
}
