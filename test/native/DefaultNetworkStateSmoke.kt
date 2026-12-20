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

    val checks = mutableListOf<Map<String, Any>>()
    val validation = DefaultNetworkState<String>(reportsBlockedStatus = true) { checks.add(it) }
    validation.seed("first", "wifi", validated = false)
    validation.capabilities("first", "wifi", validated = true)
    validation.capabilities("first", "wifi", validated = true)
    check(checks.map { it["validated"] } == listOf(false, true))
    check(checks.all { it["revision"] == 1L })
    validation.available("second")
    validation.capabilities("second", "wifi", validated = false)
    validation.blockedStatusChanged("second", true)
    check("validated" !in validation.snapshot())
    validation.capabilities("first", "wifi", validated = true)
    validation.blockedStatusChanged("second", false)
    check(validation.snapshot()["validated"] == false)
    validation.lost("second")
    check("validated" !in validation.snapshot())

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

    val accessEvents = mutableListOf<Map<String, Any>>()
    val access = DefaultNetworkState<String>(reportsBlockedStatus = true) { accessEvents.add(it) }
    access.seed("current", "wifi")
    access.available("current")
    access.capabilities("current", "wifi")
    access.blockedStatusChanged("current", false)
    check(accessEvents.size == 1) // Startup snapshot was already usable.
    access.blockedStatusChanged("current", true)
    check(access.snapshot() == mapOf("kind" to "offline", "revision" to 2L)) {
        "Android's restriction must mark the default network unavailable"
    }
    access.blockedStatusChanged("current", true)
    access.capabilities("current", "cellular")
    access.linkChanged("current", DefaultNetworkLink("rmnet0", setOf(original)))
    access.linkChanged("current", DefaultNetworkLink("rmnet0", setOf(added)))
    check(accessEvents.size == 2)
    access.blockedStatusChanged("current", false)
    check(access.snapshot() == mapOf("kind" to "cellular", "revision" to 3L))

    access.available("replacement")
    access.capabilities("replacement", "wifi")
    access.linkChanged("replacement", DefaultNetworkLink("wlan0", setOf(original)))
    access.blockedStatusChanged("current", true)
    check(accessEvents.size == 3) // Await the replacement's own access status.
    access.blockedStatusChanged("replacement", true)
    check(access.snapshot() == mapOf("kind" to "offline", "revision" to 4L))
    access.lost("replacement")
    access.blockedStatusChanged("replacement", false)
    check(accessEvents.size == 4)

    access.available("next")
    access.capabilities("next", "wifi")
    access.blockedStatusChanged("next", false)
    check(access.snapshot() == mapOf("kind" to "wifi", "revision" to 5L))
    access.close()
    access.blockedStatusChanged("next", true)
    check(accessEvents.size == 5)

    val costEvents = mutableListOf<Map<String, Any>>()
    val cost = DefaultNetworkState<String> { costEvents.add(it) }
    cost.seed("wifi", "wifi", false)
    cost.capabilities("wifi", "wifi", true)
    cost.capabilities("wifi", "wifi", true)
    check(costEvents.size == 2)
    check(cost.snapshot() == mapOf("kind" to "wifi", "revision" to 1L, "metered" to true))
    cost.available("cellular")
    cost.capabilities("cellular", "cellular", false)
    cost.capabilities("wifi", "wifi", true)
    check(costEvents.size == 3)
    check(cost.snapshot() == mapOf("kind" to "cellular", "revision" to 2L, "metered" to false))
    cost.lost("cellular")
    check(cost.snapshot() == mapOf("kind" to "offline", "revision" to 3L))
    println("DefaultNetworkState: network replacements, link changes, access, cost, duplicates, stale events, retirement and privacy passed")
}
