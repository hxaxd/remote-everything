package com.remoteeverything.app

import com.remoteeverything.core.api.AppCode
import com.remoteeverything.core.api.CatalogCode
import com.remoteeverything.core.api.CatalogResponse
import com.remoteeverything.core.api.ControlAction
import com.remoteeverything.core.api.ControlCode
import com.remoteeverything.core.api.ControlResponse
import com.remoteeverything.core.api.GatewayClient
import com.remoteeverything.core.model.AppState
import com.remoteeverything.core.model.Node
import com.remoteeverything.core.model.Path
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.coroutines.Continuation
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine

class CatalogControllerTest {
    private val origin = "https://gateway.example"
    private val identity = controllerIdentity(origin)
    private val path = Path(origin, reachable = true, isPrivate = false)
    private val a = Node("a".repeat(64), "A", listOf(path))
    private val b = Node("b".repeat(64), "B", listOf(path))

    @Test
    fun `a catalog answer arriving after cancellation cannot replace another node`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            lateinit var pending: Continuation<CatalogResponse>
            val client = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String): CatalogResponse =
                    if (nodeId == a.id) suspendCoroutine { pending = it } else controllerCatalog("B")
            }
            val controller = controller(scope, client)
            controller.watchNode(a)
            controller.watchNode(b)
            pending.resume(controllerCatalog("A"))
            assertEquals("B", readyName(controller))
        } finally { scope.cancel() }
    }

    @Test
    fun `a delayed control result cannot replace the next node catalog`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val result = CompletableDeferred<ControlResponse>()
            val client = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String) = controllerCatalog(if (nodeId == a.id) "A" else "B")
                override suspend fun start(nodeId: String, appId: String) = result.await()
            }
            val controller = controller(scope, client)
            controller.watchNode(a)
            controller.control(a, "editor", true)
            controller.stopWatching()
            controller.watchNode(b)
            result.complete(offlineControl())
            assertEquals("B", readyName(controller))
        } finally { scope.cancel() }
    }

    @Test
    fun `returning to the same node does not revive an earlier view control`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val result = CompletableDeferred<ControlResponse>()
            val client = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String) = controllerCatalog(if (nodeId == a.id) "A" else "B")
                override suspend fun start(nodeId: String, appId: String) = result.await()
            }
            val controller = controller(scope, client)
            controller.watchNode(a)
            controller.control(a, "editor", true)
            controller.watchNode(b)
            controller.watchNode(a)
            result.complete(offlineControl())
            assertEquals("A", readyName(controller))
        } finally { scope.cancel() }
    }

    @Test
    fun `an in flight status poll cannot overwrite another node with the same app id`() = runBlocking {
        withTimeout(10_000) {
            val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
            try {
                val requested = CompletableDeferred<Unit>()
                val result = CompletableDeferred<ControlResponse>()
                val client = object : ControllerClient(origin) {
                    override suspend fun catalog(nodeId: String) = controllerCatalog(if (nodeId == a.id) "A" else "B")
                    override suspend fun start(nodeId: String, appId: String) =
                        ControlResponse(true, ControlAction.START, true, true, false, ControlCode.STARTING)
                    override suspend fun status(nodeId: String, appId: String): ControlResponse {
                        requested.complete(Unit)
                        return result.await()
                    }
                }
                val controller = controller(scope, client)
                controller.watchNode(a)
                controller.control(a, "editor", true)
                requested.await()
                controller.watchNode(b)
                result.complete(ControlResponse(true, ControlAction.STATUS, true, true, true,
                    ControlCode.READY, controllerCatalog("A").apps.single()))
                assertEquals("B", readyName(controller))
            } finally { scope.cancel() }
        }
    }

    @Test
    fun `canceling a catalog does not send its request down another path`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val waiting = CompletableDeferred<CatalogResponse>()
            var fallbackRequests = 0
            val primary = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String) =
                    if (nodeId == a.id) waiting.await() else controllerCatalog("B")
            }
            val secondOrigin = "https://second.example"
            val fallback = object : ControllerClient(secondOrigin) {
                override suspend fun catalog(nodeId: String): CatalogResponse {
                    fallbackRequests++
                    return controllerCatalog("A")
                }
            }
            val multiPathNode = a.copy(paths = listOf(path, path.copy(origin = secondOrigin)))
            val controller = CatalogController(scope,
                NodesController({ if (it.origin == origin) primary else fallback }), { "wifi" },
                { listOf(identity, controllerIdentity(secondOrigin)) }, { id -> if (id == a.id) multiPathNode else b }, {})
            controller.watchNode(multiPathNode)
            controller.watchNode(b)
            assertEquals(0, fallbackRequests)
            assertEquals("B", readyName(controller))
        } finally { scope.cancel() }
    }

    @Test
    fun `the existing catalog answer reports an offline computer`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val client = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String) = CatalogResponse(true, false, CatalogCode.COMPUTER_OFFLINE, emptyList())
            }
            val controller = controller(scope, client)
            controller.watchNode(a)
            assertEquals(CatalogUiState.Offline, controller.catalog.value)
        } finally { scope.cancel() }
    }

    private fun controller(
        scope: CoroutineScope,
        client: GatewayClient,
        onNotice: (Int) -> Unit = {},
    ) = CatalogController(
        scope, NodesController({ client }), { "wifi" }, { listOf(identity) },
        { id -> if (id == a.id) a else b }, onNotice,
    )

    @Test fun `two applications settle independently and top level status needs no app object`() = runBlocking {
        withTimeout(10_000) {
            val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
            try {
                val pending = listOf("one","two").associateWith { CompletableDeferred<ControlResponse>() }
                val requested = listOf("one","two").associateWith { CompletableDeferred<Unit>() }
                val reads = mutableMapOf<String,Int>()
                var commands = 0
                val client = object : ControllerClient(origin) {
                    override suspend fun catalog(nodeId:String):CatalogResponse = controllerCatalog("app").let { answer ->
                        answer.copy(apps=listOf(answer.apps[0].copy(id="one"),answer.apps[0].copy(id="two")))
                    }
                    override suspend fun start(nodeId:String,appId:String):ControlResponse {
                        commands++
                        return ControlResponse(true,ControlAction.START,true,true,false,ControlCode.STARTING)
                    }
                    override suspend fun status(nodeId:String,appId:String):ControlResponse {
                        val count = (reads[appId] ?: 0) + 1; reads[appId] = count
                        if (count == 1) return ControlResponse(true,ControlAction.STATUS,true,false,false,ControlCode.STOPPED)
                        requested.getValue(appId).complete(Unit)
                        return pending.getValue(appId).await()
                    }
                }
                val c = controller(scope,client)
                c.watchNode(a)
                c.control(a, "one", true)
                c.control(a, "two", true)
                c.control(a, "one", true)
                requested.values.forEach { it.await() }
                assertEquals(setOf("one", "two"), c.controls.value)
                pending.getValue("one").complete(ControlResponse(true,ControlAction.STATUS,true,true,true,ControlCode.READY))
                kotlinx.coroutines.yield()
                val apps = (c.catalog.value as CatalogUiState.Ready).apps
                assertEquals(AppState.READY,apps.first { it.id == "one" }.code)
                assertEquals(AppState.STARTING,apps.first { it.id == "two" }.code)
                assertEquals(setOf("two"), c.controls.value)
                pending.getValue("two").complete(ControlResponse(true,ControlAction.STATUS,true,true,true,ControlCode.READY))
                kotlinx.coroutines.yield()
                assertEquals(emptySet<String>(), c.controls.value)
                assertEquals(2, commands)
            } finally { scope.cancel() }
        }
    }

    @Test
    fun `lost start reply is silent when the app is running`() = lostStartReply(running = true)

    @Test
    fun `lost start reply reports failure only after the app is confirmed stopped`() = lostStartReply(running = false)

    private fun lostStartReply(running: Boolean) = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val notices = mutableListOf<Int>()
            val result = CompletableDeferred<ControlResponse>()
            var commands = 0
            val client = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String) =
                    controllerCatalog("A", if (commands > 0 && running) AppCode.READY else AppCode.STOPPED)

                override suspend fun start(nodeId: String, appId: String): ControlResponse {
                    commands++
                    throw java.io.IOException("reply lost")
                }

                override suspend fun status(nodeId: String, appId: String): ControlResponse {
                    if (commands == 0) return ControlResponse(true, ControlAction.STATUS, true, false, false, ControlCode.STOPPED)
                    return result.await()
                }
            }
            val controller = controller(scope, client) { notices.add(it) }
            controller.watchNode(a)
            controller.control(a, "editor", true)
            assertTrue(notices.isEmpty())
            assertTrue("editor" in controller.controls.value)
            val code = if (running) ControlCode.READY else ControlCode.STOPPED
            result.complete(ControlResponse(true, ControlAction.STATUS, true, running, running, code))
            withTimeout(5_000) { controller.controls.first { it.isEmpty() } }
            assertEquals(1, commands)
            assertEquals(if (running) emptyList() else listOf(R.string.error_control_failed), notices)
            val app = (controller.catalog.value as CatalogUiState.Ready).apps.single()
            assertEquals(if (running) AppState.READY else AppState.STOPPED, app.code)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `a rejected start reports failure without waiting for a stop or timeout`() = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val notices = mutableListOf<Int>()
            val client = object : ControllerClient(origin) {
                override suspend fun catalog(nodeId: String) = controllerCatalog("A", AppCode.STOPPED)
                override suspend fun status(nodeId: String, appId: String) =
                    ControlResponse(true, ControlAction.STATUS, true, false, false, ControlCode.STOPPED)
                override suspend fun start(nodeId: String, appId: String) =
                    ControlResponse(false, ControlAction.START, true, false, false, ControlCode.STATE_UPDATE_FAILED)
            }
            val controller = controller(scope, client) { notices.add(it) }
            controller.watchNode(a)
            controller.control(a, "editor", true)
            assertEquals(listOf(R.string.error_control_failed), notices)
            assertTrue(controller.controls.value.isEmpty())
        } finally {
            scope.cancel()
        }
    }

    private fun offlineControl() = ControlResponse(false, ControlAction.START, false, false, false, ControlCode.COMPUTER_OFFLINE)

    private fun readyName(controller: CatalogController): String {
        assertTrue("expected a ready catalog, got ${controller.catalog.value}", controller.catalog.value is CatalogUiState.Ready)
        return (controller.catalog.value as CatalogUiState.Ready).apps.single().name
    }
}
