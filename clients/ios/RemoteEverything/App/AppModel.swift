import Combine
import Foundation
import UIKit
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var settings: ClientSettings
    @Published var notice: Notice?
    @Published var isShowingSettings = false
    @Published var path: [AppRoute] = []
    @Published var selectedNodeID: String?
    @Published var presentedApplication: PresentedApplication?
    @Published private(set) var updateState: UpdateState = .idle

    var isAddingNode: Bool {
        get { pairingSession.isAddingNode }
        set { pairingSession.isAddingNode = newValue }
    }
    var addNodeText: String {
        get { pairingSession.addNodeText }
        set { pairingSession.addNodeText = newValue }
    }
    var deviceNameDraft: String {
        get { pairingSession.deviceNameDraft }
        set { pairingSession.deviceNameDraft = newValue }
    }

    let nodesController: NodesController
    let catalogController: CatalogController
    let pairingSession: PairingSession

    private let store: ClientStore
    private let vault: IdentityVault
    private let pairingCoordinator: PairingCoordinator
    private let clients: GatewayClientPool
    private let pathSelector = PathSelector.Cache()
    private let network = NetworkMonitor()
    private let updateChecker: UpdateChecker

    private var refreshLoop: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    var identities: [Identity] { nodesController.identities }
    var nodes: [Node] { nodesController.nodes }
    var stagedSetups: [StagedSetup] { nodesController.stagedSetups }
    var identityConditions: [String: IdentityCondition] { nodesController.identityConditions }
    var isRefreshing: Bool { nodesController.isRefreshing }
    var catalogs: [String: CatalogState] { catalogController.catalogs }
    var pairingPhase: PairingPhase { pairingSession.pairingPhase }
    var checkingApprovals: Set<String> { pairingSession.resumingOrigins }
    var invitation: SetupURI.Invitation? { pairingSession.invitation }
    var invitationError: SetupURI.Rejected? { pairingSession.invitationError }

    init(
        store: ClientStore = ClientStore(),
        vault: IdentityVault = IdentityVault(),
        updateChecker: UpdateChecker = UpdateChecker(),
        clients: GatewayClientPool = GatewayClientPool()
    ) {
        self.store = store
        self.vault = vault
        self.updateChecker = updateChecker
        self.clients = clients
        self.settings = store.loadSettings()

        let stages = StagedSetupStore(directory: store.pairingDirectory)
        let pairingCoord = PairingCoordinator(vault: vault, stages: stages, store: store) { origin, credential, pin in
            if credential == nil {
                return clients.pairingClient(origin: origin, pin: pin)
            }
            return GatewayClient(origin: origin, credential: credential, pin: pin)
        }
        self.pairingCoordinator = pairingCoord

        let nodesCtrl = NodesController(
            store: store,
            vault: vault,
            clients: clients,
            pathSelector: pathSelector,
            network: network
        )
        self.nodesController = nodesCtrl

        let catalogCtrl = CatalogController(
            nodesController: nodesCtrl,
            clients: clients,
            vault: vault,
            pathSelector: pathSelector
        )
        self.catalogController = catalogCtrl

        let pairingSess = PairingSession(
            pairing: pairingCoord,
            nodesController: nodesCtrl,
            clients: clients
        )
        self.pairingSession = pairingSess

        catalogCtrl.onNotice = { [weak self] notice in
            self?.notice = notice
        }
        pairingSess.onNotice = { [weak self] notice in
            self?.notice = notice
        }
        pairingSess.onCatalogReady = { [weak self] nodeID, catalog in
            self?.catalogController.setCatalog(.ready(catalog.applicationInfos), forNodeID: nodeID)
        }

        nodesCtrl.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        catalogCtrl.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        pairingSess.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func start() {
        SystemLanguage.recapture()
        Localization.apply(settings.language)
        network.onPathChange = { [weak self] in
            guard let self else { return }
            self.pathSelector.reset()
            Task { await self.refreshNodes() }
        }
        network.start()
        let (_, lost) = nodesController.reconcile(pairing: pairingCoordinator)
        if let first = lost.first {
            notice = .credentialLost(first)
        }
        Task { await refreshNodes() }
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            startForegroundLoops()
            Task { await refreshNodes() }
        case .background:
            stopForegroundLoops()
        default:
            break
        }
    }

    private func startForegroundLoops() {
        startRefreshLoop()
        pairingSession.foregroundChanged(true)
        catalogController.resumeLoops()
    }

    private func stopForegroundLoops() {
        refreshLoop?.cancel()
        refreshLoop = nil
        pairingSession.foregroundChanged(false)
        catalogController.stopLoops()
    }

    private func startRefreshLoop() {
        refreshLoop?.cancel()
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshNodes()
                do {
                    try await Task.sleep(nanoseconds: Cadence.nodeRefreshNanos)
                } catch {
                    return
                }
            }
        }
    }

    func refreshNodes() async {
        await nodesController.refreshNodes()
    }

    func status(of node: Node) -> NodeStatus {
        nodesController.status(of: node)
    }

    func preferredPath(for node: Node) -> Path? { nodesController.preferredPath(for: node) }

    func node(withID id: String) -> Node? {
        nodesController.node(withID: id)
    }

    func identity(forPath path: Path) -> Identity? {
        nodesController.identity(forPath: path)
    }

    func nodeCount(forIdentity identity: Identity) -> Int {
        nodesController.nodeCount(forIdentity: identity)
    }

    func beginCatalogPolling(nodeID: String) {
        catalogController.beginCatalogPolling(nodeID: nodeID)
    }

    func endCatalogPolling(nodeID: String) {
        catalogController.endCatalogPolling(nodeID: nodeID)
    }

    func loadCatalog(nodeID: String) async {
        await catalogController.loadCatalog(nodeID: nodeID)
    }

    func startApplication(nodeID: String, appID: String) {
        catalogController.startApplication(nodeID: nodeID, appID: appID)
    }

    func stopApplication(nodeID: String, appID: String) {
        catalogController.stopApplication(nodeID: nodeID, appID: appID)
    }

    func resolveWebTarget(nodeID: String, appID: String) async throws -> WebTarget {
        try await catalogController.resolveWebTarget(nodeID: nodeID, appID: appID)
    }

    func beginAddNode() {
        pairingSession.beginAddNode()
        isAddingNode = true
        addNodeText = ""
        deviceNameDraft = pairingSession.deviceNameDraft
    }

    func cancelAddNode() {
        pairingSession.cancelAddNode()
        isAddingNode = false
        addNodeText = ""
    }

    func leaveAddNode() {
        pairingSession.leaveAddNode()
        isAddingNode = false
        addNodeText = ""
    }

    func parseInvitation(_ text: String) {
        pairingSession.parseInvitation(text)
    }

    func handleIncomingURL(_ url: URL) {
        pairingSession.handleIncomingURL(url)
        isAddingNode = true
        addNodeText = url.absoluteString
    }

    func confirmPairing() async {
        await pairingSession.confirmPairing()
    }

    func retryPairing() async {
        await pairingSession.retryPairing()
    }

    func finishPairingSheet() {
        pairingSession.finishPairingSheet()
        isAddingNode = false
        addNodeText = ""
    }

    func resumeStagedSetups(origin: String? = nil) async {
        await pairingSession.resumeStagedSetups(origin: origin)
        pairingSession.startPendingLoop()
    }

    func abandonPending(origin: String) {
        guard stagedSetups.contains(where: { $0.origin == origin }) else { return }
        pairingSession.discardStagedSetups(origin: origin)
    }

    static func defaultDeviceName() -> String {
        PairingSession.defaultDeviceName()
    }

    var preferredColorScheme: ColorScheme? {
        switch settings.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch settings.appearance {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    func setLanguage(_ language: Language) {
        settings.language = language
        store.saveSettings(settings)
        Localization.apply(language)
    }

    func setAppearance(_ appearance: Appearance) {
        settings.appearance = appearance
        store.saveSettings(settings)
    }

    func forget(origin: String) async {
        guard identities.contains(where: { $0.origin == origin }) else { return }
        pairingSession.discardStagedSetups(origin: origin)
        catalogController.clear()
        nodesController.forget(origin: origin)
        await refreshNodes()
    }

    func checkForUpdates() async {
        guard updateState != .checking else { return }
        updateState = .checking
        let result = await updateChecker.check(
            currentBuildNumber: AppVersion.buildNumber,
            currentProtocolVersion: AppVersion.protocolVersion
        )
        updateState = .result(result)
    }

    func dismissNotice(_ notice: Notice) {
        if self.notice == notice { self.notice = nil }
    }

    func troubleFor(_ origin: String) -> LinkTrouble? {
        nodesController.troubleFor(origin)
    }

    func troubleReport(identity: Identity) -> String {
        guard let trouble = nodesController.troubleFor(identity.origin) else { return "" }
        let say: (String, String?) -> String = { key, arg in
            if let arg {
                return l10n(key, arg)
            } else {
                return l10n(key)
            }
        }
        let machines = nodes
            .filter { node in node.paths.contains { $0.origin == identity.origin } }
            .map { node -> String in
                let roads = node.paths
                    .filter { $0.origin == identity.origin }
                    .map { path -> String in
                        let label = say(
                            path.link == .local ? MessageKeys.NODE_LAN : MessageKeys.NODE_TUNNEL,
                            nil
                        )
                        let mark = path.reachable == true ? "✓" : "✗"
                        let latency = (path.reachable == true && path.latencyMs != nil) ? " \(path.latencyMs!)ms" : ""
                        return "\(label) \(mark)\(latency)"
                    }
                    .joined(separator: " ")
                return "\(node.name) \(roads)"
            }

        let deviceModel = UIDevice.current.model
        let osVersion = UIDevice.current.systemVersion
        let system = "iOS \(osVersion) · \(deviceModel)"

        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"

        return buildLinkReport(
            input: LinkReportInput(
                appName: say(MessageKeys.APP_NAME, nil),
                client: "\(AppVersion.versionName) (\(AppVersion.buildNumber))",
                protocolVersion: "\(AppVersion.protocolVersion)",
                system: system,
                origin: identity.origin,
                deviceName: identity.deviceName,
                network: network.describe(),
                machines: machines,
                trouble: trouble,
                attempts: nodesController.failedProbesFor(identity.origin),
                time: { formatter.string(from: $0) }
            ),
            say: say
        )
    }
}
