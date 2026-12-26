package com.remoteeverything.app

import com.remoteeverything.core.api.CatalogOutcome
import com.remoteeverything.core.api.ControlCode
import com.remoteeverything.core.api.ControlResponse
import com.remoteeverything.core.api.GatewayClient
import com.remoteeverything.core.api.toAppInfo
import com.remoteeverything.core.model.AppInfo
import com.remoteeverything.core.model.AppState
import com.remoteeverything.core.model.Cadence
import com.remoteeverything.core.model.ClientError
import com.remoteeverything.core.model.ErrorCode
import com.remoteeverything.core.model.Identity
import com.remoteeverything.core.model.Node
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

class CatalogController(
    private val scope: CoroutineScope,
    private val nodesController: NodesController,
    private val currentNetworkKey: () -> String,
    private val currentIdentities: suspend () -> List<Identity>,
    private val currentNode: (String) -> Node?,
    private val onNotice: (Int) -> Unit,
) {
    private val _catalog = MutableStateFlow<CatalogUiState>(CatalogUiState.Loading)
    val catalog: StateFlow<CatalogUiState> = _catalog.asStateFlow()

    private var catalogJob: Job? = null
    private var watchingNodeId: String? = null
    private var catalogGeneration = 0L
    private var catalogRequest = 0L
    private val _controls = MutableStateFlow<Set<String>>(emptySet())
    val controls = _controls.asStateFlow()

    fun watchNode(node: Node, force: Boolean = false) {
        if (!force && watchingNodeId == node.id && catalogJob?.isActive == true) return
        val nodeId = node.id
        val generation = ++catalogGeneration
        _controls.value = emptySet()
        watchingNodeId = nodeId
        catalogJob?.cancel()
        _catalog.value = CatalogUiState.Loading
        catalogJob = scope.launch {
            while (isCurrent(nodeId, generation)) {
                refreshCatalog(currentNode(nodeId) ?: node, generation)
                delay(Cadence.catalogRefreshMs)
            }
        }
    }

    fun stopWatching() {
        catalogGeneration++
        watchingNodeId = null
        catalogJob?.cancel()
        catalogJob = null
        _controls.value = emptySet()
    }

    private fun isCurrent(nodeId: String, generation: Long): Boolean =
        watchingNodeId == nodeId && catalogGeneration == generation

    private suspend fun refreshCatalog(node: Node, generation: Long) {
        if (!isCurrent(node.id, generation)) return
        val request = ++catalogRequest
        val answer = fetchCatalog(node)
        if (isCurrent(node.id, generation) && request == catalogRequest) {
            val previous = _catalog.value as? CatalogUiState.Ready
            _catalog.value = if (answer is CatalogUiState.Ready && previous != null) {
                CatalogUiState.Ready(answer.apps.map { app ->
                    if (app.id in _controls.value) previous.apps.firstOrNull { it.id == app.id } ?: app else app
                })
            } else answer
        }
    }

    // Try the next path on transport failure. A refusal from the gateway is final.
    suspend fun fetchCatalog(node: Node): CatalogUiState {
        val roads = nodesController.pathsFor(node, currentNetworkKey())
        if (roads.isEmpty()) return CatalogUiState.Offline
        var answer: CatalogUiState = CatalogUiState.Offline
        for (path in roads) {
            val identity = currentIdentities().firstOrNull { it.origin == path.origin } ?: continue
            val client = nodesController.clientFor(identity) ?: continue
            try {
                val outcome = CatalogOutcome.forAnswer(client.catalog(node.id)).toUiState()
                if (currentIdentities().none { it == identity }) continue
                if (outcome is CatalogUiState.Ready) {
                    nodesController.markPath(node.id, path.origin, true)
                    return outcome
                }
                answer = outcome
            } catch (e: CancellationException) {
                throw e
            } catch (e: ClientError) {
                if (currentIdentities().none { it == identity }) continue
                answer = CatalogOutcome.forRefusal(e).toUiState()
                if (answer !is CatalogUiState.Offline) return answer
            } catch (e: Exception) {
                if (currentIdentities().none { it == identity }) continue
                answer = CatalogUiState.Offline
            }
            nodesController.markPath(node.id, path.origin, false)
        }
        return answer
    }

    fun recheckNow() {
        val nodeId = watchingNodeId ?: return
        val node = currentNode(nodeId) ?: return
        watchNode(node, force = true)
    }

    fun recheckAfter(refresh: suspend () -> Unit) {
        val nodeId = watchingNodeId ?: return
        val generation = catalogGeneration
        scope.launch {
            refresh()
            if (isCurrent(nodeId, generation)) recheckNow()
        }
    }

    fun control(node: Node, appId: String, start: Boolean) {
        val generation = catalogGeneration
        if (!isCurrent(node.id, generation) || appId in _controls.value) return
        _controls.value += appId
        applyState(node.id, generation, appId, if (start) AppState.STARTING else AppState.STOPPING)
        scope.launch {
            try {
                if (!isCurrent(node.id, generation)) return@launch
                var chosen: Pair<GatewayClient, Identity>? = null
                for (path in nodesController.pathsFor(currentNode(node.id) ?: node, currentNetworkKey())) {
                    val identity = currentIdentities().firstOrNull { it.origin == path.origin } ?: continue
                    val client = nodesController.clientFor(identity) ?: continue
                    try {
                        val status = client.status(node.id, appId)
                        if (!isCurrent(node.id, generation) || currentIdentities().none { it == identity }) return@launch
                        if (status.code == ControlCode.COMPUTER_OFFLINE) {
                            nodesController.markPath(node.id, path.origin, false)
                            continue
                        }
                        if (status.code == ControlCode.APP_NOT_FOUND) {
                            onNotice(R.string.error_app_gone)
                            return@launch
                        }
                        chosen = client to identity
                        break
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: ClientError) {
                        if (!isCurrent(node.id, generation) || currentIdentities().none { it == identity }) return@launch
                        if (e.code != ErrorCode.COMPUTER_OFFLINE) {
                            onNotice(R.string.error_control_failed)
                            return@launch
                        }
                    } catch (_: Exception) {
                        // A failed preflight can still try another path. No command has been sent yet.
                    }
                    nodesController.markPath(node.id, path.origin, false)
                }
                if (chosen == null) {
                    if (isCurrent(node.id, generation)) _catalog.value = CatalogUiState.Offline
                    return@launch
                }
                val (client, identity) = chosen
                val answer = try {
                    if (start) client.start(node.id, appId) else client.stop(node.id, appId)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    if (!isCurrent(node.id, generation) || currentIdentities().none { it == identity }) return@launch
                    val goal = if (start) ControlCode.READY else ControlCode.STOPPED
                    pollUntilSettled(node, appId, generation, lostReplyGoal = goal)
                    return@launch
                }
                if (!isCurrent(node.id, generation) || currentIdentities().none { it == identity }) return@launch
                if (answer.code == ControlCode.STATE_UPDATE_FAILED) {
                    onNotice(if (start) R.string.error_control_failed else R.string.error_stop_failed)
                    return@launch
                }
                if (answer.error_code == "stop_command_failed") {
                    onNotice(R.string.error_stop_failed)
                }
                if (answer.code == ControlCode.COMPUTER_OFFLINE) {
                    _catalog.value = CatalogUiState.Offline
                    return@launch
                }
                if (answer.code == ControlCode.APP_NOT_FOUND) {
                    onNotice(R.string.error_app_gone)
                    return@launch
                }
                pollUntilSettled(node, appId, generation)
            } finally {
                if (isCurrent(node.id, generation)) {
                    _controls.value -= appId
                    refreshCatalog(currentNode(node.id) ?: node, generation)
                }
            }
        }
    }

    private suspend fun pollUntilSettled(
        node: Node,
        appId: String,
        generation: Long,
        lostReplyGoal: ControlCode? = null,
    ) {
        val nodeId = node.id
        var interval = Cadence.controlPollMs
        val settled = withTimeoutOrNull(Cadence.controlPollTimeoutMs) {
            while (isCurrent(nodeId, generation)) {
                delay(interval)
                if (!isCurrent(nodeId, generation)) return@withTimeoutOrNull true
                for (path in nodesController.pathsFor(currentNode(nodeId) ?: node, currentNetworkKey())) {
                    val identity = currentIdentities().firstOrNull { it.origin == path.origin } ?: continue
                    val client = nodesController.clientFor(identity) ?: continue
                    val status = try {
                        client.status(nodeId, appId)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        nodesController.markPath(nodeId, path.origin, false)
                        continue
                    }
                    if (!isCurrent(nodeId, generation) || currentIdentities().none { it == identity }) {
                        return@withTimeoutOrNull true
                    }
                    if (status.code == ControlCode.COMPUTER_OFFLINE) {
                        nodesController.markPath(nodeId, path.origin, false)
                        continue
                    }
                    if (status.code == ControlCode.APP_NOT_FOUND) {
                        onNotice(R.string.error_app_gone)
                        return@withTimeoutOrNull true
                    }
                    nodesController.markPath(nodeId, path.origin, true)
                    stateOf(status)?.let { applyState(nodeId, generation, appId, it) }
                    if (status.code == ControlCode.READY || status.code == ControlCode.STOPPED) {
                        if (lostReplyGoal != null && status.code != lostReplyGoal) onNotice(R.string.error_control_failed)
                        return@withTimeoutOrNull true
                    }
                    break
                }
                interval = (interval * Cadence.controlPollFactor).toLong().coerceAtMost(Cadence.controlPollCeilingMs)
            }
            true
        }
        if (settled == null && isCurrent(nodeId, generation)) onNotice(R.string.error_control_failed)
    }

    private fun stateOf(status: ControlResponse): AppState? = when (status.code) {
        ControlCode.READY -> AppState.READY
        ControlCode.STARTING -> AppState.STARTING
        ControlCode.STOPPING -> AppState.STOPPING
        ControlCode.STOPPED -> AppState.STOPPED
        else -> status.app?.toAppInfo()?.code
    }

    private fun applyState(nodeId: String, generation: Long, appId: String, code: AppState) {
        if (!isCurrent(nodeId, generation)) return
        val current = _catalog.value
        if (current !is CatalogUiState.Ready) return
        // A catalog requested before this state was observed is no longer authoritative.
        catalogRequest++
        _catalog.value = CatalogUiState.Ready(
            current.apps.map { app -> if (app.id == appId) app.copy(code = code) else app },
        )
    }
}

private fun CatalogOutcome.toUiState(): CatalogUiState = when (this) {
    is CatalogOutcome.Apps -> CatalogUiState.Ready(apps)
    CatalogOutcome.Offline -> CatalogUiState.Offline
    CatalogOutcome.Unauthorized -> CatalogUiState.Unauthorized
    CatalogOutcome.GatewayTrouble -> CatalogUiState.Failed(null)
}
