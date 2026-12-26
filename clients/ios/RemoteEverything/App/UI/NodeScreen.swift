import SwiftUI

struct NodeScreen: View {
    let nodeID: String

    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let theme = Theme(colorScheme)
        let node = model.node(withID: nodeID)
        VStack(spacing: 0) {
            Hairline()
            page(theme, node: node)
        }
        .background(theme.bg)
        .navigationTitle(node?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(node?.name ?? "")
                        .font(Theme.headline)
                        .foregroundStyle(theme.textPrimary)
                    if let node = model.node(withID: nodeID),
                       let hint = currentPathHint(model.preferredPath(for: node)) {
                        Text(hint)
                            .font(Theme.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
        }
        .task(id: nodeID) {
            model.beginCatalogPolling(nodeID: nodeID)
        }
        .onDisappear {
            model.endCatalogPolling(nodeID: nodeID)
        }
    }

    @ViewBuilder
    private func page(_ theme: Theme, node: Node?) -> some View {
        if let node {
            switch model.catalogs[nodeID] {
            case .none, .some(.loading):
                VStack {
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .some(.ready(let apps)):
                if apps.isEmpty {
                    MessagePage(
                        title: l10n(MessageKeys.APPS_EMPTY_TITLE),
                        message: l10n(MessageKeys.APPS_EMPTY_BODY),
                        actionTitle: nil,
                        action: nil
                    )
                } else {
                    List {
                        ForEach(apps) { app in
                            ApplicationRow(
                                app: app,
                                controlling: model.catalogController.isControlling(nodeID: nodeID, appID: app.id),
                                onOpen: { open(app) },
                                onStart: { model.startApplication(nodeID: nodeID, appID: app.id) },
                                onStop: { model.stopApplication(nodeID: nodeID, appID: app.id) }
                            )
                            .padding(.vertical, Theme.gapS)
                            .padding(.horizontal, 12)
                            .glassPanel(cornerRadius: 14)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .refreshable { await model.loadCatalog(nodeID: nodeID) }
                }
            case .some(.offline):
                MessagePage(
                    title: l10n(MessageKeys.NODE_OFFLINE_TITLE),
                    message: l10n(MessageKeys.NODE_OFFLINE_BODY),
                    actionTitle: l10n(MessageKeys.ACTION_RETRY),
                    action: { Task { await model.loadCatalog(nodeID: nodeID) } }
                )
            case .some(.unauthorized):
                MessagePage(
                    title: l10n(MessageKeys.ERROR_NODE_GONE),
                    message: l10n(MessageKeys.ERROR_NODE_GONE_BODY),
                    actionTitle: l10n(MessageKeys.ACTION_BACK_TO_NODES),
                    action: {
                        model.selectedNodeID = nil
                        model.path.removeAll()
                        Task { await model.refreshNodes() }
                    }
                )
            case .some(.unreachable):
                MessagePage(
                    title: ErrorText.network,
                    message: !node.paths.isEmpty ? pathNames(node) : nil,
                    actionTitle: l10n(MessageKeys.ACTION_RETRY),
                    action: { Task { await model.loadCatalog(nodeID: nodeID) } }
                )
            case .some(.refused(let error)):
                MessagePage(
                    title: ErrorText.text(for: error.code),
                    message: nil,
                    actionTitle: l10n(MessageKeys.ACTION_RETRY),
                    action: { Task { await model.loadCatalog(nodeID: nodeID) } }
                )
            }
        } else {
            MessagePage(
                title: l10n(MessageKeys.ERROR_NODE_GONE),
                message: l10n(MessageKeys.ERROR_NODE_GONE_BODY),
                actionTitle: l10n(MessageKeys.ACTION_BACK_TO_NODES),
                action: {
                    model.selectedNodeID = nil
                    model.path.removeAll()
                    Task { await model.refreshNodes() }
                }
            )
        }
    }

    private func pathNames(_ node: Node?) -> String? {
        guard let node else { return nil }
        let labels = node.paths.map { $0.origin }.joined(separator: "\n")
        return labels.isEmpty ? nil : labels
    }

    private func open(_ app: AppInfo) {
        switch app.code {
        case .ready, .starting:
            model.presentedApplication = PresentedApplication(nodeID: nodeID, appID: app.id)
        case .stopped, .stopping:
            break
        }
    }
}

private struct ApplicationRow: View {
    let app: AppInfo
    let controlling: Bool
    let onOpen: () -> Void
    let onStart: () -> Void
    let onStop: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let theme = Theme(colorScheme)
        HStack(spacing: Theme.gapM) {
            Button(action: onOpen) {
                HStack(spacing: Theme.gapM) {
                    AppIconTile(icon: app.icon, accent: Color(hexString: app.accent))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                            .font(Theme.headline)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        if !app.description.isEmpty {
                            Text(app.description)
                                .font(Theme.caption)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: Theme.gapS)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(app.code == .stopped || app.code == .stopping)

            StatusBadge(text: stateText, color: theme.color(for: app.code))

            if controlling {
                ProgressView().frame(width: 44)
            } else {
                VStack(spacing: Theme.gapS) {
                    if app.code == .starting {
                        control(l10n(MessageKeys.ACTION_RETRY), action: onStart)
                    }
                    if app.code == .stopped {
                        control(l10n(MessageKeys.ACTION_START), action: onStart)
                    } else {
                        control(l10n(MessageKeys.ACTION_STOP), action: onStop)
                    }
                }
            }
        }
        .frame(minHeight: Theme.appRowHeight)
    }

    private func control(_ label: String, action: @escaping () -> Void) -> some View {
        let theme = Theme(colorScheme)
        return Button(action: action) {
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(theme.textPrimary)
                .frame(minWidth: 44, minHeight: 44)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                        .strokeBorder(theme.hairline, lineWidth: Theme.hairlineWidth)
                )
        }
        .buttonStyle(.plain)
    }

    private var stateText: String {
        l10n(MessageKeys.forAppState(app.code))
    }
}

private func currentPathHint(_ path: Path?) -> String? {
    switch path?.link {
    case .local: return l10n(MessageKeys.NODE_CURRENT_LAN)
    case .tunnel: return l10n(MessageKeys.NODE_CURRENT_TUNNEL)
    case .none: return nil
    }
}
