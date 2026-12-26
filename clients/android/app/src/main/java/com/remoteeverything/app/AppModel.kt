package com.remoteeverything.app

import com.remoteeverything.app.i18n.LocaleHelper
import com.remoteeverything.app.i18n.l10n
import android.app.Application
import android.net.Network
import android.net.ConnectivityManager
import android.os.Build
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.remoteeverything.core.api.GatewayClientPool
import com.remoteeverything.core.diag.LinkReportInput
import com.remoteeverything.core.diag.LinkTrouble
import com.remoteeverything.core.diag.buildLinkReport
import com.remoteeverything.core.identity.AndroidKeyStoreIdentityVault
import com.remoteeverything.core.identity.IdentityVault
import com.remoteeverything.core.model.AppInfo
import com.remoteeverything.core.model.Cadence
import com.remoteeverything.core.model.ErrorCode
import com.remoteeverything.core.model.Identity
import com.remoteeverything.core.model.LinkKind
import com.remoteeverything.core.model.MessageKeys
import com.remoteeverything.core.model.Node
import com.remoteeverything.core.model.NodeStatus
import com.remoteeverything.core.model.Path
import com.remoteeverything.core.pairing.PairingService
import com.remoteeverything.core.pairing.SetupTransaction
import com.remoteeverything.core.pathselect.AndroidNetworkEnvironment
import com.remoteeverything.core.pathselect.NetworkEnvironment
import com.remoteeverything.core.setup.SetupUri
import com.remoteeverything.core.store.Appearance
import com.remoteeverything.core.store.Language
import com.remoteeverything.core.store.NodeCacheStore
import com.remoteeverything.core.store.Settings
import com.remoteeverything.core.store.SettingsStore
import com.remoteeverything.core.update.UpdateChecker
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.io.File
import kotlin.time.TimeSource

private const val MinNodeRefreshFeedbackMs = 600L

sealed interface PairingUiState {
    data object Idle : PairingUiState
    data class Working(val nodeName: String) : PairingUiState
    data class Pending(val nodeName: String, val origin: String) : PairingUiState
    data class Success(val nodeName: String) : PairingUiState
    data class Failed(val code: ErrorCode?, val key: String? = null) : PairingUiState
}

sealed interface CatalogUiState {
    data object Loading : CatalogUiState
    data class Ready(val apps: List<AppInfo>) : CatalogUiState
    data object Offline : CatalogUiState
    data object Unauthorized : CatalogUiState
    data class Failed(val code: ErrorCode?) : CatalogUiState
}

data class AppUiState(
    val settings: Settings = Settings(),
    val identities: List<Identity> = emptyList(),
    val nodes: List<Node> = emptyList(),
    val refreshing: Boolean = false,
    val pairing: PairingUiState = PairingUiState.Idle,
    val catalog: CatalogUiState = CatalogUiState.Loading,
    val controllingApps: Set<String> = emptySet(),
    val notice: Int? = null,
    val pendingSetups: List<com.remoteeverything.core.pairing.StagedSetup> = emptyList(),
    val checkingApprovals: Set<String> = emptySet(),
    val trouble: Map<String, LinkTrouble> = emptyMap(),
)

sealed interface UpdateUiState {
    data object Idle : UpdateUiState
    data object Checking : UpdateUiState
    data object UpToDate : UpdateUiState
    data class Available(val versionName: String, val buildNumber: Int) : UpdateUiState
    data object ProtocolChanged : UpdateUiState
    data object Unreachable : UpdateUiState
}

class AppModel(application: Application) : AndroidViewModel(application) {
    private val repository = SettingsStore(application)
    private val vault: IdentityVault = AndroidKeyStoreIdentityVault()
    private val pool = GatewayClientPool()
    private val updateChecker = UpdateChecker()

    private val nodesController = NodesController(
        clientFactory = { identity -> pool.deviceClient(identity, vault) },
        cache = NodeCacheStore(File(application.filesDir, "nodes/cache.json")),
        offline = { networkEnv.offline() },
        onPathChanged = { nodeId, origin, reachable ->
            nodes.value = nodes.value.map { node -> if (node.id != nodeId) node else node.copy(paths = node.paths.map { path ->
                if (path.origin == origin) path.copy(reachable = reachable,lastCheckedAt = System.currentTimeMillis()) else path
            }) }
        },
    )

    private val pairingSession = PairingSession(
        scope = viewModelScope,
        pairingService = PairingService(
            vault = vault,
            transaction = SetupTransaction(File(application.filesDir, "pairing/staged.json")),
            repository = repository,
            clientFactory = { origin, pin, material ->
                if (material == null) pool.pairingClient(origin, pin)
                else com.remoteeverything.core.api.GatewayClients.device(origin, material, pin)
            },
        ),
        onNodesChanged = { refreshNodes(force = true) },
    )

    private val notice = MutableStateFlow<Int?>(null)

    private val catalogController = CatalogController(
        scope = viewModelScope,
        nodesController = nodesController,
        currentNetworkKey = ::currentNetworkKey,
        currentIdentities = { repository.currentIdentities() },
        currentNode = { id -> nodes.value.firstOrNull { node -> node.id == id } },
        onNotice = { notice.value = it },
    )

    private val nodes = MutableStateFlow<List<Node>>(emptyList())
    private val refreshing = MutableStateFlow(false)
    private var refreshJob: Job? = null
    private var refreshInFlight: Job? = null

    val state: StateFlow<AppUiState> = combine(
        repository.settings,
        repository.identities,
        nodes,
        refreshing,
        nodesController.trouble,
    ) { settings, identities, nodeList, isRefreshing, trouble ->
        AppUiState(
            settings = settings,
            identities = identities,
            nodes = nodeList,
            refreshing = isRefreshing,
            trouble = trouble,
        )
    }.combine(pairingSession.pairing) { current, pairingState -> current.copy(pairing = pairingState) }
        .combine(pairingSession.checking) { current, checking -> current.copy(checkingApprovals = checking) }
        .combine(pairingSession.pending) { current, pending -> current.copy(pendingSetups = pending) }
        .combine(catalogController.catalog) { current, catalogState -> current.copy(catalog = catalogState) }
        .combine(catalogController.controls) { current, apps -> current.copy(controllingApps = apps) }
        .combine(notice) { current, message -> current.copy(notice = message) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), AppUiState())

    val updateState = MutableStateFlow<UpdateUiState>(UpdateUiState.Idle)

    init {
        viewModelScope.launch { refreshNodes() }
        watchTheNetwork()
    }

    fun consumeNotice() {
        notice.value = null
    }

    private fun watchTheNetwork() {
        val manager = getApplication<Application>().getSystemService(ConnectivityManager::class.java)
            ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = networkChanged()
            override fun onLost(network: Network) = networkChanged()
            private fun networkChanged() = this@AppModel.networkChanged()
        }
        runCatching { manager.registerDefaultNetworkCallback(callback) }
            .onSuccess { networkCallback = callback }
    }

    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    fun networkChanged() {
        nodes.value.forEach { node -> nodesController.dropChoice(node.id) }
        refreshNodes(force = true)
        catalogController.recheckNow()
    }

    override fun onCleared() {
        networkCallback?.let { callback ->
            getApplication<Application>().getSystemService(ConnectivityManager::class.java)
                ?.unregisterNetworkCallback(callback)
        }
        super.onCleared()
    }

    private var refreshGeneration = 0L

    fun refreshNodes(force: Boolean = false) {
        if (refreshing.value && !force) return
        // Cancel the current fetch only. The foreground refresh loop must survive a forced refresh.
        if (force) refreshInFlight?.cancel()
        refreshing.value = true
        val generation = ++refreshGeneration
        refreshInFlight = viewModelScope.launch {
            val feedbackStarted = TimeSource.Monotonic.markNow()
            try {
                val snapshot = repository.currentIdentities()
                val result = nodesController.refresh(snapshot, currentNetworkKey())
                val current = repository.currentIdentities().associateBy { it.origin }
                if (generation != refreshGeneration) return@launch
                nodes.value = result.mapNotNull { node ->
                    val paths = node.paths.filter { path -> snapshot.firstOrNull { it.origin == path.origin } == current[path.origin] && current.containsKey(path.origin) }
                    if (paths.isEmpty()) null else node.copy(paths = paths)
                }
            } finally {
                try {
                    if (generation == refreshGeneration) {
                        delay((MinNodeRefreshFeedbackMs - feedbackStarted.elapsedNow().inWholeMilliseconds).coerceAtLeast(0L))
                    }
                } finally {
                    if (generation == refreshGeneration) refreshing.value = false
                }
            }
        }
    }

    fun startForegroundRefresh() {
        pairingSession.foregroundChanged(true)
        if (refreshJob?.isActive == true) return
        refreshJob = viewModelScope.launch {
            refreshNodes()
            while (true) {
                delay(Cadence.nodeRefreshMs)
                refreshNodes()
            }
        }
    }

    fun stopForegroundRefresh() {
        pairingSession.foregroundChanged(false)
        refreshJob?.cancel()
        refreshJob = null
    }

    private val networkEnv = AndroidNetworkEnvironment(application)

    fun currentNetworkKey(): String = networkEnv.currentKey()

    fun pathFor(node: Node): Path? = nodesController.pathFor(node, currentNetworkKey())

    fun originFor(node: Node): String? = nodesController.originFor(node, currentNetworkKey())

    fun statusOf(node: Node): NodeStatus = nodesController.statusOf(node, currentNetworkKey())

    private val mutablePendingInvitation = MutableStateFlow<String?>(null)
    val pendingInvitation: StateFlow<String?> = mutablePendingInvitation

    fun stageInvitation(invitation: String) {
        pairingSession.beginPairing()
        mutablePendingInvitation.value = invitation
    }

    fun consumeInvitation() {
        mutablePendingInvitation.value = null
    }

    fun parseInvitation(text: String): SetupUri.Invitation? = pairingSession.parseInvitation(text)

    fun pair(invitation: SetupUri.Invitation, deviceName: String) = pairingSession.pair(invitation, deviceName)

    fun cancelPairing() = pairingSession.cancelPairing()

    fun resetPairing() = pairingSession.resetPairing()
    fun beginPairing() = pairingSession.beginPairing()

    fun resumePendingPairing(origin: String? = null) = pairingSession.resumePendingPairing(origin)

    fun abandonPending(origin: String) {
        pairingSession.forget(origin)
    }

    fun watchNode(node: Node) = catalogController.watchNode(node)

    fun retryNode(node: Node) {
        refreshNodes(force = true)
        val refresh = refreshInFlight
        catalogController.recheckAfter { refresh?.join() }
    }

    fun stopWatching() = catalogController.stopWatching()

    fun control(node: Node, appId: String, start: Boolean) = catalogController.control(node, appId, start)

    fun troubleReport(identity: Identity): String {
        val trouble = nodesController.trouble.value[identity.origin] ?: return ""
        val context = LocaleHelper.wrap(getApplication())
        val say: (String, String?) -> String = { key, arg ->
            if (arg == null) l10n(context, key) else l10n(context, key, arg)
        }
        val machines = nodes.value
            .filter { node -> node.paths.any { it.origin == identity.origin } }
            .map { node ->
                val roads = node.paths
                    .filter { it.origin == identity.origin }
                    .joinToString(" ") { path ->
                        val label = say(
                            if (path.link == LinkKind.LOCAL) MessageKeys.NODE_LAN else MessageKeys.NODE_TUNNEL,
                            null,
                        )
                        val mark = if (path.reachable == true) "✓" else "✗"
                        val latency = path.latencyMs?.takeIf { path.reachable == true }?.let { " ${it}ms" }.orEmpty()
                        "$label $mark$latency"
                    }
                "${node.name} $roads"
            }
        return buildLinkReport(
            LinkReportInput(
                appName = say(MessageKeys.APP_NAME, null),
                client = "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
                protocol = "${BuildConfig.PROTOCOL_VERSION}",
                system = "${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}) · ${Build.MODEL}",
                origin = identity.origin,
                deviceName = identity.deviceName,
                network = networkEnv.describe(),
                machines = machines,
                trouble = trouble,
                attempts = nodesController.failedProbesFor(identity.origin),
                time = ::formatStamp,
            ),
            say,
        )
    }

    private fun formatStamp(at: Long): String =
        java.text.SimpleDateFormat("MM-dd HH:mm:ss", java.util.Locale.getDefault()).format(java.util.Date(at))

    fun forget(identity: Identity) {
        pairingSession.forget(identity.origin)
        viewModelScope.launch {
            pool.drop(identity.origin)
            nodesController.drop(identity.origin)
            vault.delete(identity.credentialRef)
            repository.updateIdentities { known -> known.filterNot { it.origin == identity.origin } }
            refreshNodes(force = true)
        }
    }

    fun setLanguage(language: Language) {
        LocaleHelper.persistOverride(getApplication(), language)
        viewModelScope.launch { repository.setLanguage(language) }
    }

    fun setAppearance(appearance: Appearance) {
        viewModelScope.launch { repository.setAppearance(appearance) }
    }

    fun checkUpdates() {
        if (updateState.value == UpdateUiState.Checking) return
        updateState.value = UpdateUiState.Checking
        viewModelScope.launch {
            updateState.value = when (
                val result = updateChecker.check(BuildConfig.VERSION_CODE, BuildConfig.PROTOCOL_VERSION)
            ) {
                is UpdateChecker.Result.UpToDate -> UpdateUiState.UpToDate
                is UpdateChecker.Result.Available -> UpdateUiState.Available(result.versionName, result.buildNumber)
                is UpdateChecker.Result.ProtocolChanged -> UpdateUiState.ProtocolChanged
                is UpdateChecker.Result.Unreachable -> UpdateUiState.Unreachable
            }
        }
    }
}
