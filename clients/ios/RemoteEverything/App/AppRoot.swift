import SwiftUI

private struct WideLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var reWideLayout: Bool {
        get { self[WideLayoutKey.self] }
        set { self[WideLayoutKey.self] = newValue }
    }
}

struct AppRootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        GeometryReader { proxy in
            let isWide = verticalSizeClass != .compact && proxy.size.width >= 700
            let theme = Theme(colorScheme)
            ZStack(alignment: .top) {
                Group {
                    if isWide {
                        wideLayout
                    } else {
                        narrowLayout
                    }
                }
                .environment(\.reWideLayout, isWide)
                .onChange(of: isWide) { _, wide in
                    handleLayoutTransition(toWide: wide)
                }
                if let notice = model.notice {
                    NoticeBanner(notice: notice) {
                        model.notice = nil
                    }
                    .padding(.top, Theme.gapS)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .background(theme.bg.ignoresSafeArea())
            .background(WindowInterfaceStyle(style: model.interfaceStyle))
        }
        .sheet(isPresented: $model.isAddingNode) {
            PairScreen()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.isShowingSettings) {
            SettingsScreen()
                .environmentObject(model)
        }
        .fullScreenCover(item: $model.presentedApplication) { application in
            WebScreen(
                nodeID: application.nodeID,
                appID: application.appID,
                appName: applicationName(nodeID: application.nodeID, appID: application.appID)
            )
            .environmentObject(model)
        }
        .onOpenURL { url in
            model.handleIncomingURL(url)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.scenePhaseChanged(phase)
        }
        .task {
            model.start()
        }
    }

    private func handleLayoutTransition(toWide: Bool) {
        if toWide {
            if let first = model.path.first {
                switch first {
                case .node(let nodeID):
                    model.selectedNodeID = nodeID
                    model.path.removeFirst()
                }
            }
        } else {
            if let selected = model.selectedNodeID {
                let hasNodeInPath = model.path.contains { route in
                    if case .node(let id) = route, id == selected { return true }
                    return false
                }
                if !hasNodeInPath {
                    model.path.insert(.node(selected), at: 0)
                }
            }
        }
    }

    private var narrowLayout: some View {
        NavigationStack(path: $model.path) {
            HomeScreen()
                .navigationDestination(for: AppRoute.self) { route in
                    destination(for: route)
                }
        }
    }

    private var wideLayout: some View {
        HStack(spacing: 0) {
            NavigationStack {
                HomeScreen()
            }
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 380)
            Rectangle()
                .fill(Theme(colorScheme).hairline)
                .frame(width: Theme.hairlineWidth)
            NavigationStack(path: $model.path) {
                detailColumn
                    .navigationDestination(for: AppRoute.self) { route in
                        destination(for: route)
                    }
            }
        }
    }

    @ViewBuilder
    private var detailColumn: some View {
        if let nodeID = model.selectedNodeID {
            NodeScreen(nodeID: nodeID)
        } else {
            MessagePage(
                title: l10n(MessageKeys.NODES_SELECT_HINT),
                message: nil,
                actionTitle: nil,
                action: nil
            )
            .navigationTitle(l10n(MessageKeys.NODES_TITLE))
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private func destination(for route: AppRoute) -> some View {
        switch route {
        case .node(let nodeID):
            NodeScreen(nodeID: nodeID)
        }
    }

    private func applicationName(nodeID: String, appID: String) -> String {
        model.catalogs[nodeID]?.applications.first { $0.id == appID }?.name ?? ""
    }
}
