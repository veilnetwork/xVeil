package network.veil.xveil

import java.net.InetAddress

fun main() {
    val events = mutableListOf<Map<String, Any>>()
    val state = DefaultNetworkState<String> { events.add(it) }
    check(state.snapshot() == mapOf("kind" to "offline", "revision" to 0L))
    state.seed("first", "wifi")
    check(events.size == 1)
    state.available("first")
    repeat(20) { state.capabilities("first", "wifi") }
    check(events.size == 1) // Capability churn must not tear down sessions.

    state.available("second")
    state.capabilities("second", "wifi")
    check(events.size == 2 && events.last()["revision"] == 2L)
    state.lost("first")
    state.capabilities("first", "cellular")
    check(events.size == 2) // A superseded network cannot undo the new route.

    state.available("third")
    state.lost("second")
    check(events.size == 2) // New best network announced before capabilities.
    state.capabilities("third", "cellular")
    check(events.size == 3 && events.last()["kind"] == "cellular")
    state.lost("third")
    state.lost("third")
    check(events.size == 4 && events.last()["kind"] == "offline")
    state.available("third")
    state.capabilities("third", "cellular")
    check(events.size == 5 && events.last()["revision"] == 5L)

    state.close()
    state.available("late")
    state.capabilities("late", "wifi")
    state.lost("third")
    state.seed("late", "wifi")
    check(events.size == 5) // Queued callbacks after detach are inert.
    check(events.all { it.keys == setOf("kind", "revision") })
    check(events.none { value -> value.values.any { it in setOf("first", "second", "third") } })

    val linkEvents = mutableListOf<Map<String, Any>>()
    val linkState = DefaultNetworkState<String> { linkEvents.add(it) }
    val original = InetAddress.getByName("192.0.2.1")
    val added = InetAddress.getByName("2001:db8::1")
    linkState.seed("first", "wifi")
    linkState.linkChanged("first", DefaultNetworkLink("wlan0", setOf(original)))
    linkState.linkChanged("first", DefaultNetworkLink("wlan0", setOf(original, added)))
    linkState.linkChanged("first", DefaultNetworkLink("wlan0", setOf(added, original)))
    check(linkEvents.size == 1) // First snapshot, additions and reordering are safe.
    linkState.linkChanged("first", DefaultNetworkLink("wlan0", setOf(added)))
    check(linkEvents.last() == mapOf("kind" to "wifi", "revision" to 2L)) {
        "removing an address on the same default network must report a change"
    }
    linkState.linkChanged("first", DefaultNetworkLink("wlan1", setOf(added)))
    check(linkEvents.last() == mapOf("kind" to "wifi", "revision" to 3L))

    linkState.available("second")
    linkState.linkChanged("first", DefaultNetworkLink("wlan1", emptySet()))
    check(linkEvents.size == 3) // Late updates cannot invalidate the new network.
    linkState.capabilities("second", "cellular")
    linkState.linkChanged("second", DefaultNetworkLink("rmnet0", emptySet()))
    check(linkEvents.last() == mapOf("kind" to "cellular", "revision" to 4L))
    linkState.linkChanged("second", DefaultNetworkLink("rmnet0", setOf(original)))
    check(linkEvents.last() == mapOf("kind" to "cellular", "revision" to 5L))
    linkState.lost("second")
    linkState.linkChanged("second", DefaultNetworkLink("rmnet0", emptySet()))
    check(linkEvents.last() == mapOf("kind" to "offline", "revision" to 6L))
    linkState.close()
    linkState.linkChanged("second", DefaultNetworkLink("rmnet0", setOf(original)))
    check(linkEvents.size == 6)
    println("DefaultNetworkState: replacements, address changes, duplicates, stale events, offline, retirement and privacy passed")
}
