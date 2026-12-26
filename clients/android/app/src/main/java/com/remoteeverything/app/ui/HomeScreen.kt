package com.remoteeverything.app.ui

import com.remoteeverything.app.i18n.l10n
import androidx.compose.foundation.background
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.remoteeverything.app.AppModel
import com.remoteeverything.app.theme.LocalSemanticColors
import com.remoteeverything.core.model.MessageKeys
import com.remoteeverything.core.model.Node
import com.remoteeverything.core.model.NodeStatus
import com.remoteeverything.core.model.Path

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(vm: AppModel, onAdd: () -> Unit, onSettings: () -> Unit, onNode: (Node) -> Unit, selected: String?, detail: @Composable () -> Unit) {
    val state by vm.state.collectAsStateWithLifecycle()
    val semantic = LocalSemanticColors.current
    val wide = LocalConfiguration.current.screenWidthDp >= WideScreenDp
    Scaffold(
        topBar = {
            if (!wide) {
                HomeBar(vm = vm, onAdd = onAdd, onSettings = onSettings)
            }
        },
    ) { padding ->
        Column(modifier = Modifier.fillMaxSize().padding(padding)) {
                for (pending in state.pendingSetups.filter { it.pendingExpiresAtEpochMs > System.currentTimeMillis() }) {
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        StatusChip(l10n(MessageKeys.NODE_PENDING), semantic.warn)
                        Text(
                            pending.nodeName,
                            style = MaterialTheme.typography.bodyLarge,
                            modifier = Modifier.weight(1f).padding(start = 12.dp),
                        )
                        Button(onClick = { vm.resumePendingPairing(pending.origin) }, enabled = pending.origin !in state.checkingApprovals) { Text(l10n(MessageKeys.ACTION_RETRY)) }
                        androidx.compose.material3.TextButton(onClick = { vm.abandonPending(pending.origin) }) { Text(l10n(MessageKeys.ACTION_CANCEL)) }
                    }
                }
                if (wide) {
                    Row(modifier = Modifier.fillMaxSize()) {
                        Column(modifier = Modifier.weight(0.42f)) {
                            HomeBar(
                                vm = vm,
                                onAdd = onAdd,
                                onSettings = onSettings,
                                embedded = true,
                            )
                            RefreshableNodes(
                                vm = vm, state = state, selectedId = selected,
                                onSelect = onNode, onAdd = onAdd,
                                modifier = Modifier.weight(1f),
                            )
                        }
                        VerticalDivider()
                        Box(modifier = Modifier.weight(0.58f)) {
                            detail()
                        }
                    }
                } else {
                    RefreshableNodes(
                        vm = vm, state = state, selectedId = null,
                        onSelect = onNode, onAdd = onAdd,
                        modifier = Modifier.weight(1f),
                    )
                }
        }
    }
}

@Composable
private fun RefreshableNodes(
    vm: AppModel,
    state: com.remoteeverything.app.AppUiState,
    selectedId: String?,
    onSelect: (Node) -> Unit,
    onAdd: () -> Unit,
    modifier: Modifier = Modifier,
) {
    AppPullRefresh(
        isRefreshing = state.refreshing, onRefresh = { vm.refreshNodes() }, modifier = modifier.fillMaxSize(),
    ) {
        if (state.nodes.isEmpty()) {
            LazyColumn(
                modifier = Modifier.fillMaxSize().padding(24.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                item {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(l10n(MessageKeys.EMPTY_TITLE), style = MaterialTheme.typography.titleMedium)
                        Spacer(Modifier.height(8.dp))
                        Text(
                            l10n(MessageKeys.EMPTY_BODY), style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Spacer(Modifier.height(24.dp))
                        Button(onClick = onAdd) { Text(l10n(MessageKeys.ACTION_ADD_NODE)) }
                    }
                }
            }
        } else {
            NodeList(vm = vm, state = state, selectedId = selectedId, onSelect = onSelect)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HomeBar(
    vm: AppModel,
    onAdd: () -> Unit,
    onSettings: () -> Unit,
    embedded: Boolean = false,
) {
    TopAppBar(
        title = { Text(l10n(MessageKeys.APP_NAME)) },
        actions = {
            IconButton(onClick = { vm.refreshNodes() }) {
                Icon(Icons.Default.Refresh, contentDescription = l10n(MessageKeys.SETTINGS_UPDATES_CHECK))
            }
            IconButton(onClick = onAdd) {
                Icon(Icons.Default.Add, contentDescription = l10n(MessageKeys.ACTION_ADD_NODE))
            }
            IconButton(onClick = onSettings) {
                Icon(Icons.Default.Settings, contentDescription = l10n(MessageKeys.SETTINGS_TITLE))
            }
        },
        windowInsets = if (embedded) WindowInsets(0, 0, 0, 0) else TopAppBarDefaults.windowInsets,
    )
}

@Composable
private fun NodeList(
    vm: AppModel,
    state: com.remoteeverything.app.AppUiState,
    selectedId: String?,
    onSelect: (Node) -> Unit,
    modifier: Modifier = Modifier,
) {
    LazyColumn(modifier = modifier.fillMaxSize()) {
        items(state.nodes, key = { it.id }) { node ->
            NodeRow(
                node = node,
                status = vm.statusOf(node),
                inUse = vm.pathFor(node),
                selected = node.id == selectedId,
                onClick = { onSelect(node) },
            )
        }
    }
}

internal const val WideScreenDp = 840

@Composable
private fun NodeRow(
    node: Node,
    status: NodeStatus,
    inUse: Path?,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val semantic = LocalSemanticColors.current
    val (label, color) = when (status) {
        NodeStatus.ONLINE_LAN -> l10n(MessageKeys.forNodeStatus(status)) to semantic.ok
        NodeStatus.ONLINE_TUNNEL -> l10n(MessageKeys.forNodeStatus(status)) to semantic.ok
        NodeStatus.OFFLINE -> l10n(MessageKeys.forNodeStatus(status)) to semantic.offline
        NodeStatus.PENDING_APPROVAL -> l10n(MessageKeys.forNodeStatus(status)) to semantic.warn
        NodeStatus.UNKNOWN -> l10n(MessageKeys.forNodeStatus(status)) to semantic.offline
    }
    Surface(
        color = if (selected) {
            MaterialTheme.colorScheme.primary.copy(alpha = 0.08f)
        } else {
            MaterialTheme.colorScheme.surface
        },
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 4.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(64.dp)
                .clickable(onClick = onClick)
                .padding(horizontal = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                node.name,
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.weight(1f),
                color = if (status == NodeStatus.OFFLINE) semantic.textTertiary else MaterialTheme.colorScheme.onSurface,
            )
            if (status == NodeStatus.PENDING_APPROVAL || status == NodeStatus.UNKNOWN) {
                StatusChip(label, color)
            } else {
                LinkChips(paths = node.paths, inUse = if (status == NodeStatus.OFFLINE) null else inUse)
            }
        }
    }
}
