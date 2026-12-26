package com.remoteeverything.core.pathselect

import com.remoteeverything.core.model.Node
import com.remoteeverything.core.model.Path

object PathSelector {
    fun choose(paths: List<Path>): Path? =
        paths.filter { it.reachable == true }
            .minWithOrNull(compareBy({ !it.isPrivate }, { it.latencyMs ?: Long.MAX_VALUE }))

    class Cache {
        private var networkKey: String? = null
        private val choices = LinkedHashMap<String, Path>()

        // Prefer a newly reachable LAN path while keeping the same route within each class.
        fun resolve(node: Node, currentNetworkKey: String): Path? {
            if (networkKey != currentNetworkKey) {
                networkKey = currentNetworkKey
                choices.clear()
            }
            val best = choose(node.paths)
            val remembered = choices[node.id]?.let { cached ->
                node.paths.firstOrNull { it.origin == cached.origin && it.reachable == true }
            }
            val chosen = when {
                best == null -> null
                remembered == null -> best
                remembered.isPrivate == best.isPrivate -> remembered
                else -> best
            }
            if (chosen != null) choices[node.id] = chosen else choices.remove(node.id)
            return chosen
        }

        fun invalidate(nodeId: String) {
            choices.remove(nodeId)
        }
    }
}
