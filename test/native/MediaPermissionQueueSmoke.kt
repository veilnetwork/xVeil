package network.veil.xveil

import network.veil.xveil.MediaPermissionQueue.Outcome
import network.veil.xveil.MediaPermissionQueue.Outcome.ALLOWED
import network.veil.xveil.MediaPermissionQueue.Outcome.DENIED
import network.veil.xveil.MediaPermissionQueue.Outcome.UNAVAILABLE

private class TestQueue(
    granted: (String) -> Boolean = { false },
    launch: (String) -> Unit = {},
) {
    var lastCode: Int = 0
        private set
    private val queue = MediaPermissionQueue(granted) { permission, code ->
        lastCode = code
        launch(permission)
    }

    fun request(permission: String, result: (Outcome) -> Unit) = queue.request(permission, result)
    fun complete(outcome: Outcome, code: Int = lastCode) = queue.complete(code) { outcome }
    val pendingPrompt get() = queue.pendingPrompt
    fun restorePendingPrompt(prompt: MediaPermissionQueue.PendingPrompt) = queue.restorePendingPrompt(prompt)
    fun detachWaiters() = queue.detachWaiters()
    fun close() = queue.close()
}

fun main() {
    var checks = 0
    fun test(block: () -> Unit) { block(); checks++ }
    test {
        val launched = mutableListOf<String>()
        val results = mutableListOf<Pair<String, Outcome>>()
        val queue = TestQueue({ false }, { launched.add(it) })
        queue.request("audio") { results.add("audio" to it) }
        queue.request("video") { results.add("video" to it) }
        check(launched == listOf("audio"))
        check(results.isEmpty()) { "concurrent camera was falsely reported denied" }
        queue.complete(ALLOWED)
        check(launched == listOf("audio", "video"))
        check(results == listOf("audio" to ALLOWED))
        queue.complete(ALLOWED)
        check(results == listOf("audio" to ALLOWED, "video" to ALLOWED))
    }
    test {
        val launched = mutableListOf<String>(); val results = mutableListOf<Outcome>()
        val queue = TestQueue({ false }, { launched.add(it) })
        queue.request("audio") { results.add(it) }; queue.request("video") { results.add(it) }
        queue.complete(DENIED)
        check(launched.last() == "video") { "mic denial suppressed camera prompt" }
        queue.complete(ALLOWED)
        check(results == listOf(DENIED, ALLOWED))
    }
    test {
        val launched = mutableListOf<String>(); val results = mutableListOf<Outcome>()
        val queue = TestQueue({ false }, { launched.add(it) })
        repeat(2) { queue.request("audio") { results.add(it) } }
        check(launched.size == 1 && results.isEmpty())
        queue.complete(ALLOWED); check(results == listOf(ALLOWED, ALLOWED))
    }
    test {
        val granted = mutableSetOf("video"); val launched = mutableListOf<String>()
        val results = mutableListOf<Outcome>()
        val queue = TestQueue({ it in granted }, { launched.add(it) })
        queue.request("video") { results.add(it) }
        check(results == listOf(ALLOWED) && launched.isEmpty())
        queue.request("audio") { results.add(it) }; granted.remove("video")
        queue.request("video") { results.add(it) }; granted.add("video")
        queue.complete(DENIED)
        check(launched == listOf("audio") && results == listOf(ALLOWED, DENIED, ALLOWED))
    }
    test {
        val launched = mutableListOf<String>(); val results = mutableListOf<Outcome>()
        val queue = TestQueue({ false }, { launched.add(it) })
        queue.request("audio") { results.add(it) }; queue.request("video") { results.add(it) }
        queue.close(); queue.close(); queue.complete(ALLOWED)
        queue.request("audio") { results.add(it) }
        check(results == listOf(UNAVAILABLE, UNAVAILABLE, UNAVAILABLE))
        check(launched == listOf("audio"))
    }
    test {
        val launched = mutableListOf<String>(); val results = mutableListOf<Outcome>()
        val queue = TestQueue({ false }, { if (it == "audio") error("launcher unavailable") else launched.add(it) })
        queue.request("audio") { results.add(it) }; queue.request("video") { results.add(it) }
        check(results == listOf(UNAVAILABLE) && launched == listOf("video"))
        queue.complete(ALLOWED); check(results == listOf(UNAVAILABLE, ALLOWED))
    }
    test {
        val results = mutableListOf<Outcome>()
        val queue = TestQueue({ false }, {})
        repeat(17) { queue.request("audio") { results.add(it) } }
        check(results == listOf(UNAVAILABLE)) { "permission waiters are not bounded" }
        queue.close(); check(results.size == 17 && results.all { it == UNAVAILABLE })
    }
    test {
        val order = mutableListOf<String>()
        val queue = TestQueue({ false }, { order.add("launch-$it") })
        queue.request("audio") { queue.request("video") { }; order.add("audio-1") }
        queue.request("audio") { order.add("audio-2") }
        queue.complete(ALLOWED)
        check(order == listOf("launch-audio", "audio-1", "audio-2", "launch-video"))
        queue.close()
    }
    test {
        var completed = 0
        val queue = TestQueue({ false }, {})
        queue.request("audio") { error("detached listener") }
        queue.request("audio") { completed++ }
        queue.complete(ALLOWED); check(completed == 1)
    }
    test {
        val results = mutableListOf<Outcome>()
        val queue = TestQueue()
        queue.request("audio", results::add)
        val audioCode = queue.lastCode
        queue.request("video", results::add)
        queue.complete(UNAVAILABLE)
        check(queue.lastCode != audioCode)
        queue.complete(DENIED, audioCode)
        check(results == listOf(UNAVAILABLE))
        queue.complete(ALLOWED)
        check(results == listOf(UNAVAILABLE, ALLOWED))
    }
    test {
        val launched = mutableListOf<String>()
        val retired = mutableListOf<Outcome>()
        val current = mutableListOf<Outcome>()
        val queue = TestQueue(launch = launched::add)
        queue.request("audio", retired::add)
        queue.request("video", retired::add)
        val retiredCode = queue.lastCode
        queue.detachWaiters()
        check(retired == listOf(UNAVAILABLE, UNAVAILABLE))
        queue.request("audio", current::add)
        queue.request("video", current::add)
        check(launched == listOf("audio") && current.isEmpty())
        queue.complete(DENIED, retiredCode)
        check(launched == listOf("audio", "audio") && current.isEmpty())
        queue.complete(ALLOWED)
        queue.complete(DENIED)
        check(launched == listOf("audio", "audio", "video"))
        check(current == listOf(ALLOWED, DENIED))
        check(retired == listOf(UNAVAILABLE, UNAVAILABLE))
    }
    test {
        var granted = false
        val launched = mutableListOf<String>()
        val retired = mutableListOf<Outcome>()
        val current = mutableListOf<Outcome>()
        val queue = TestQueue({ granted }, launched::add)
        queue.request("audio", retired::add)
        queue.detachWaiters()
        queue.request("audio", current::add)
        granted = true
        queue.complete(ALLOWED)
        check(launched == listOf("audio") && current == listOf(ALLOWED))
        check(retired == listOf(UNAVAILABLE))
    }
    test {
        val retired = mutableListOf<Outcome>()
        val oldActivity = TestQueue()
        oldActivity.request("audio", retired::add)
        oldActivity.close()
        check(retired == listOf(UNAVAILABLE))
        val results = mutableListOf<Outcome>()
        val newActivity = TestQueue()
        newActivity.request("audio", results::add)
        newActivity.complete(ALLOWED, oldActivity.lastCode)
        check(results.isEmpty())
        newActivity.complete(DENIED)
        check(results == listOf(DENIED))
    }
    test {
        val oldActivity = TestQueue()
        oldActivity.request("audio") {}
        val pending = checkNotNull(oldActivity.pendingPrompt)
        oldActivity.close()
        val launched = mutableListOf<String>()
        val results = mutableListOf<Outcome>()
        val newActivity = TestQueue(launch = launched::add)
        newActivity.restorePendingPrompt(pending)
        newActivity.request("video", results::add)
        check(launched.isEmpty())
        newActivity.complete(DENIED, pending.code)
        check(launched == listOf("video") && results.isEmpty())
        newActivity.complete(ALLOWED, pending.code)
        check(results.isEmpty())
        newActivity.complete(ALLOWED)
        check(results == listOf(ALLOWED))
        check(newActivity.pendingPrompt == null)
    }
    println("$checks media permission queue checks passed")
}
