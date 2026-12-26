package com.remoteeverything.app

import com.remoteeverything.core.api.GatewayClient
import com.remoteeverything.core.api.NodesResponse
import com.remoteeverything.core.api.mergeNodes
import com.remoteeverything.core.diag.LinkAttempt
import com.remoteeverything.core.diag.LinkAttemptsKept
import com.remoteeverything.core.diag.LinkFailure
import com.remoteeverything.core.diag.LinkTrouble
import com.remoteeverything.core.diag.classifyFailure
import com.remoteeverything.core.model.Identity
import com.remoteeverything.core.model.Node
import com.remoteeverything.core.model.NodeStatus
import com.remoteeverything.core.model.Path
import com.remoteeverything.core.pathselect.PathSelector
import com.remoteeverything.core.store.NodeCacheStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update

class NodesController(
    private val clientFactory: (Identity) -> GatewayClient?,
    private val cache: NodeCacheStore? = null,
    private val clock: () -> Long = System::currentTimeMillis,
    private val offline: () -> Boolean = { false },
    private val onPathChanged: (String, String, Boolean) -> Unit = { _, _, _ -> },
) {
    private val selector = PathSelector.Cache()

    private val lock = Any()

    private val lastGoodAnswers = mutableMapOf<String, NodesResponse>()

    private val lastAnswerAt = mutableMapOf<String, Long>()

    private val troubleState = MutableStateFlow<Map<String, LinkTrouble>>(emptyMap())
    val trouble: StateFlow<Map<String, LinkTrouble>> = troubleState

    private val failedProbes = mutableMapOf<String, MutableList<LinkAttempt>>()

    private var cacheLoaded = false
    private val epochs = mutableMapOf<String, Long>()
    private val liveIdentities = mutableMapOf<String, Identity>()
    private val pathResults = mutableMapOf<Pair<String, String>, Boolean>()

    private fun loadCacheLocked() {
        if (!cacheLoaded) {
            lastGoodAnswers.putAll(cache?.load().orEmpty())
            cacheLoaded = true
        }
    }

    private class Probe(val origin: String, val response: NodesResponse?, val latencyMs: Long?)

    suspend fun refresh(identities: List<Identity>, networkKey: String): List<Node> = coroutineScope {
        val versions = synchronized(lock) {
            loadCacheLocked()
            identities.forEach { identity ->
                if (liveIdentities[identity.origin] != identity) {
                    epochs[identity.origin] = (epochs[identity.origin] ?: 0) + 1
                    liveIdentities[identity.origin] = identity
                }
            }
            pathResults.clear()
            identities.associate { it.origin to (epochs[it.origin] ?: 0) }
        }
        val probes = identities.map { identity ->
            async(Dispatchers.IO) { probe(identity, versions.getValue(identity.origin)) }
        }.awaitAll().associateBy { it.origin }
        val answers = identities.filter { identity -> synchronized(lock) {
            epochs[identity.origin] == versions[identity.origin] && liveIdentities[identity.origin] == identity
        } }.map { identity ->
            val probe = probes[identity.origin]
            val response = probe?.response
                ?: lastGoodAnswerFor(identity.origin)
                ?: NodesResponse(ok = true, nodes = emptyList())
            identity to response
        }
        mergeNodes(answers).map { node ->
            node.copy(paths = node.paths.map { path -> annotated(path, probes[path.origin]) })
        }
    }

    private fun lastGoodAnswerFor(origin: String): NodesResponse? = synchronized(lock) {
        lastGoodAnswers[origin]
    }

    private suspend fun probe(identity: Identity, epoch: Long): Probe {
        val client = clientFactory(identity) ?: return Probe(identity.origin, response = null, latencyMs = null)
        val started = clock()
        return try {
            val response = client.nodes()
            recordAnswer(identity.origin, epoch, response)
            Probe(identity.origin, response, clock() - started)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            recordFailure(identity.origin, epoch, classifyFailure(e, offline()))
            Probe(identity.origin, response = null, latencyMs = null)
        }
    }

    private fun recordAnswer(origin: String, epoch: Long, response: NodesResponse) {
        synchronized(lock) {
            if (epochs[origin] != epoch) return
            loadCacheLocked()
            lastGoodAnswers[origin] = response
            lastAnswerAt[origin] = clock()
            failedProbes.remove(origin)
            // Concurrent gateway probes share a single temporary cache file. Hold the lock through the write.
            cache?.save(HashMap(lastGoodAnswers))
        }
        troubleState.update { current ->
            if (current.containsKey(origin)) current - origin else current
        }
    }

    private fun recordFailure(origin: String, epoch: Long, failure: LinkFailure) {
        val now = clock()
        val lastGood: Long?
        synchronized(lock) {
            if (epochs[origin] != epoch) return
            val log = failedProbes.getOrPut(origin) { mutableListOf() }
            log.add(0, LinkAttempt(now, failure.kind))
            while (log.size > LinkAttemptsKept) log.removeAt(log.lastIndex)
            lastGood = lastAnswerAt[origin]
        }
        troubleState.update { current ->
            if (synchronized(lock) { epochs[origin] != epoch }) return@update current
            val previous = current[origin]
            current + (
                origin to LinkTrouble(
                    kind = failure.kind,
                    at = now,
                    since = previous?.since ?: now,
                    attempts = (previous?.attempts ?: 0) + 1,
                    code = failure.code,
                    httpStatus = failure.httpStatus,
                    detail = failure.detail,
                    lastGoodAt = lastGood,
                )
            )
        }
    }

    fun failedProbesFor(origin: String): List<LinkAttempt> = synchronized(lock) {
        failedProbes[origin]?.toList().orEmpty()
    }

    fun lastAnswerFor(origin: String): Long? = synchronized(lock) {
        lastAnswerAt[origin]
    }

    private fun annotated(path: Path, probe: Probe?): Path = path.copy(
        reachable = probe?.response != null,
        latencyMs = probe?.latencyMs,
    )

    fun choosePath(node: Node, networkKey: String): Path? = selector.resolve(withPathResults(node), networkKey)

    fun pathsFor(node: Node, networkKey: String): List<Path> {
        val current = withPathResults(node)
        val first = selector.resolve(current, networkKey)
        return listOfNotNull(first) + current.paths.filter { it.reachable == true && it.origin != first?.origin }
    }

    fun markPath(nodeId: String, origin: String, reachable: Boolean) {
        synchronized(lock) { pathResults[nodeId to origin] = reachable }
        selector.invalidate(nodeId)
        onPathChanged(nodeId,origin,reachable)
    }

    private fun withPathResults(node: Node): Node = synchronized(lock) {
        node.copy(paths = node.paths.map { path ->
            pathResults[node.id to path.origin]?.let { path.copy(reachable = it) } ?: path
        })
    }

    fun pathFor(node: Node, networkKey: String): Path? = choosePath(node, networkKey)

    fun originFor(node: Node, networkKey: String): String? = pathFor(node, networkKey)?.origin

    fun statusOf(node: Node, networkKey: String): NodeStatus = when (val path = pathFor(node, networkKey)) {
        null -> NodeStatus.OFFLINE
        else -> when {
            path.reachable != true -> NodeStatus.OFFLINE
            path.isPrivate -> NodeStatus.ONLINE_LAN
            else -> NodeStatus.ONLINE_TUNNEL
        }
    }

    fun clientFor(identity: Identity): GatewayClient? = clientFactory(identity)

    fun dropChoice(nodeId: String) {
        selector.invalidate(nodeId)
    }

    fun drop(origin: String) {
        synchronized(lock) {
            epochs[origin] = (epochs[origin] ?: 0) + 1
            liveIdentities.remove(origin)
            pathResults.keys.removeAll { it.second == origin }
            loadCacheLocked()
            lastGoodAnswers.remove(origin)
            lastAnswerAt.remove(origin)
            failedProbes.remove(origin)
            cache?.save(HashMap(lastGoodAnswers))
        }
        troubleState.update { current ->
            if (current.containsKey(origin)) current - origin else current
        }
    }
}
