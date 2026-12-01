package network.veil.xveil

import java.net.InetAddress

internal data class DefaultNetworkLink(
    val interfaceName: String?,
    val addresses: Set<InetAddress>,
)

/** Network equality stays native. The channel receives only a local revision. */
internal class DefaultNetworkState<N : Any>(private val publish: (Map<String, Any>) -> Unit) {
    private var announced: N? = null
    private var observed: N? = null
    private var kind = "offline"
    private var observedLink: DefaultNetworkLink? = null
    private var revision = 0L
    private var closed = false

    fun snapshot(): Map<String, Any> = mapOf("kind" to kind, "revision" to revision)

    fun seed(network: N?, type: String) {
        if (closed) return
        announced = network
        update(network, if (network == null) "offline" else type)
    }

    fun available(network: N) {
        if (!closed) announced = network
    }

    fun capabilities(network: N, type: String) {
        if (!closed && announced == network) update(network, type)
    }

    fun linkChanged(network: N, link: DefaultNetworkLink) {
        if (closed || announced != network || observed != network) return
        val previous = observedLink
        observedLink = link
        // Android sends the first link snapshot after capabilities. Later,
        // a removed address may have been in use by an active connection.
        if (previous == null) return
        if (previous.interfaceName != link.interfaceName ||
            !link.addresses.containsAll(previous.addresses) ||
            (previous.addresses.isEmpty() && link.addresses.isNotEmpty())
        ) advanceRevision()
    }

    fun lost(network: N) {
        if (closed || announced != network) return
        announced = null
        update(null, "offline")
    }

    private fun update(network: N?, type: String) {
        if (observed == network && kind == type) return
        if (observed != network) observedLink = null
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
