import SwiftUI
import UIKit
import WebKit

struct WebScreen: View {
    let nodeID: String
    let appID: String
    let appName: String

    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @StateObject private var handle = WebViewHandle()
    @State private var target: WebTarget?
    @State private var openFailure: String?
    @State private var isResolving = true
    @State private var generation = 0
    @State private var crashes = 0
    @State private var resolveRequest = 0
    @State private var prefs = WebAppPrefs()
    @State private var panelShown = false
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?

    private let store = SettingsStore()

    private var appKey: String { "\(nodeID)/\(appID)" }

    var body: some View {
        let theme = Theme(colorScheme)
        ZStack {
            page(theme)
                .simultaneousGesture(backGesture)
                .ignoresSafeArea()
            if panelShown {
                WebPanelView(
                    theme: theme,
                    prefs: prefs,
                    onOrientation: { choose($0) },
                    onUserAgent: { choose($0) },
                    onRefresh: {
                        panelShown = false
                        Task { await resolve() }
                    },
                    onExit: { dismiss() },
                    onDismiss: { panelShown = false }
                )
                .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let notice {
                Text(notice)
                    .font(Theme.caption)
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, Theme.gapM)
                    .padding(.vertical, Theme.gapS)
                    .background(Capsule().fill(theme.bgElevated))
                    .padding(.top, Theme.gapL)
                    .transition(.opacity)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .statusBar(hidden: true)
        .persistentSystemOverlays(.hidden)
        .task {
            prefs = store.webAppPrefs(for: appKey)
            OrientationLock.shared.apply(prefs.orientation)
            await resolve()
        }
        .onDisappear {
            resolveRequest += 1
            OrientationLock.shared.release()
            noticeTask?.cancel()
            noticeTask = nil
        }
    }

    @ViewBuilder
    private func page(_ theme: Theme) -> some View {
        if let target {
            ZStack(alignment: .top) {
                GatewayWebView(
                    target: target,
                    storageIdentifier: WebSessionScope.identifier(gatewayOrigin: target.gatewayOrigin, appKey: appKey),
                    handle: handle,
                    interfaceStyle: interfaceStyle,
                    prefs: prefs,
                    onProcessTerminated: {
                        crashes += 1
                        if crashes <= 2 { Task { await resolve(manual:false) } }
                        else { handle.phase = .failed }
                    },
                    onNotice: { show(notice: $0) }
                )
                .id("\(WebSessionScope.identifier(gatewayOrigin: target.gatewayOrigin, appKey: appKey))-\(generation)")
                if openFailure != nil || handle.phase == .failed {
                    failurePage(theme)
                        .background(theme.bg)
                } else if isResolving {
                    loadingPage(theme)
                } else if handle.phase == .loading {
                    LoadingLine()
                        .padding(.top, Theme.gapS)
                }
            }
        } else if isResolving {
            loadingPage(theme)
        } else {
            failurePage(theme)
        }
    }

    private func loadingPage(_ theme: Theme) -> some View {
        VStack(spacing: Theme.gapM) {
            ProgressView()
            Text(l10n(MessageKeys.WEB_LOADING))
                .font(Theme.body)
                .foregroundStyle(theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bg)
    }

    private func failurePage(_ theme: Theme) -> some View {
        MessagePage(
            title: openFailure ?? l10n(MessageKeys.WEB_LOAD_FAILED),
            message: nil,
            actionTitle: l10n(MessageKeys.ACTION_RETRY),
            action: { Task { await resolve() } }
        )
    }

    private var backGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard !panelShown,
                      value.startLocation.x < 28,
                      value.translation.width > 40 else { return }
                withAnimation(.easeOut(duration: 0.15)) { panelShown = true }
            }
    }

    private func choose(_ orientation: WebOrientation) {
        prefs.orientation = orientation
        store.saveWebAppPrefs(prefs, for: appKey)
        OrientationLock.shared.apply(orientation)
    }

    private func choose(_ userAgent: WebUserAgent) {
        prefs.userAgent = userAgent
        store.saveWebAppPrefs(prefs, for: appKey)
        handle.setUserAgent(userAgent)
    }

    private func show(notice text: String) {
        noticeTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { notice = text }
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { notice = nil }
        }
    }

    private var interfaceStyle: UIUserInterfaceStyle {
        switch model.settings.appearance {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    private func resolve(manual: Bool = true) async {
        resolveRequest += 1
        let request = resolveRequest
        if manual { crashes = 0 }
        handle.phase = .loading
        isResolving = true
        openFailure = nil
        do {
            let resolved = try await model.resolveWebTarget(nodeID: nodeID, appID: appID)
            guard request == resolveRequest, !Task.isCancelled else { return }
            target = resolved
            generation += 1
        } catch let error as ClientError {
            guard request == resolveRequest, !Task.isCancelled else { return }
            openFailure = ErrorText.text(for: error.code)
        } catch {
            guard request == resolveRequest, !Task.isCancelled else { return }
            openFailure = l10n(MessageKeys.APP_OPEN_FAILED)
        }
        isResolving = false
    }
}
