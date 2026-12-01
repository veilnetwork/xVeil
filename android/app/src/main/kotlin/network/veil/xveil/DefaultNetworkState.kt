package network.veil.xveil

import java.net.InetAddress

internal data class DefaultNetworkLink(
    val interfaceName: String?,
    val addresses: Set<InetAddress>,
)

/** Network equality stays native. The channel receives only a local revision. */
internal class DefaultNetworkState<N : Any>(
    private val reportsBlockedStatus: Boolean = false,
    private val publish: (Map<String, Any>) -> Unit,
) {
    private var announced: N? = null
    private var announcedKind: String? = null
    private var blocked: Boolean? = null
    private var announcedLink: DefaultNetworkLink? = null
    private var observed: N? = null
    private var kind = "offline"
    private var revision = 0L
    private var closed = false

    fun snapshot(): Map<String, Any> = mapOf("kind" to kind, "revision" to revision)

    fun seed(network: N?, type: String) {
        if (closed) return
        announced = network
        announcedKind = if (network == null) null else type
        // A non-null ConnectivityManager.activeNetwork is usable by this app.
        blocked = if (network == null) null else false
        announcedLink = null
        update(network, if (network == null) "offline" else type)
    }

    fun available(network: N) {
        if (closed || announced == network) return
        announced = network
        announcedKind = null
        announcedLink = null
        // Android 10+ supplies the initial policy status after capabilities
        // and link properties. Keep those updates pending until then.
        blocked = if (reportsBlockedStatus) null else false
    }

    fun capabilities(network: N, type: String) {
        if (closed || announced != network) return
        announcedKind = type
        updateUsability()
    }

    fun blockedStatusChanged(network: N, blocked: Boolean) {
        if (closed || announced != network) return
        this.blocked = blocked
        updateUsability()
    }

    fun linkChanged(network: N, link: DefaultNetworkLink) {
        if (closed || announced != network) return
        val previous = announcedLink
        announcedLink = link
        // Android sends the first link snapshot after capabilities. Later,
        // a removed address may have been in use by an active connection.
        if (observed != network || previous == null) return
        if (previous.interfaceName != link.interfaceName ||
            !link.addresses.containsAll(previous.addresses) ||
            (previous.addresses.isEmpty() && link.addresses.isNotEmpty())
        ) advanceRevision()
    }

    fun lost(network: N) {
        if (closed || announced != network) return
        seed(null, "offline")
    }

    private fun updateUsability() {
        when (blocked) {
            true -> update(null, "offline")
            false -> announcedKind?.let { update(announced, it) }
            null -> Unit
        }
    }

    private fun update(network: N?, type: String) {
        if (observed == network && kind == type) return
        observed = network
        kind = type
        advanceRevision()
    }

    private fun advanceRevision() {
        revision++
        publish(snapshot())
    }

    fun close() { closed = true }
}
