import BackgroundTasks
import NetworkExtension
import SwiftUI

@main
struct XrayKeeperTunnelApp: App {
    private static let refreshIdentifier = "io.github.agentram.xraykeeper.tunnel.subscription-refresh"
    @StateObject private var model = TunnelModel()
    @AppStorage("language") private var language = "system"
    @AppStorage(ThemeChoice.key) private var theme = ThemeChoice.dark.rawValue
    @Environment(\.scenePhase) private var scenePhase

    private var selectedLanguage: String {
        if language != "system" { return language }
        let preferred = Bundle.preferredLocalizations(from: ["en", "ru", "zh-Hans"]).first
        return preferred ?? "en"
    }

    var body: some Scene {
        WindowGroup {
            Root(model: model, language: $language, theme: $theme, selectedLanguage: selectedLanguage)
                .environment(\.locale, Locale(identifier: selectedLanguage))
                .preferredColorScheme((ThemeChoice(rawValue: theme) ?? .dark).scheme)
                .task {
                    await model.load()
                    await model.refreshSubscriptionIfDue()
                    scheduleRefresh()
                }
                .onChange(of: scenePhase) { if $0 == .active {
                    model.statusChanged()
                    Task { await model.refreshSubscriptionIfDue() }
                } }
                .onChange(of: model.canUpdateProfiles) { _ in scheduleRefresh() }
                .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
                    model.statusChanged()
                }
        }
        .backgroundTask(.appRefresh(Self.refreshIdentifier)) {
            await model.load()
            await model.refreshSubscriptionIfDue()
            await MainActor.run { scheduleRefresh() }
        }
    }

    private func scheduleRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshIdentifier)
        guard model.canUpdateProfiles else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshIdentifier)
        request.earliestBeginDate = Date.now.addingTimeInterval(6 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Sheets that open over Home.
enum Panel: String, Identifiable {
    case settings, report, access
    var id: String { rawValue }
}

/// Looks up a navigation title in the language chosen in Settings.
struct Copy {
    let language: String
    func callAsFunction(_ key: String) -> String {
        guard let path = Bundle.main.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

private struct Root: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: TunnelModel
    @Binding var language: String
    @Binding var theme: String
    let selectedLanguage: String
    @State private var sheet: Panel?

    var body: some View {
        let tokens = Tokens.of(scheme)
        ScrollView {
            VStack(spacing: 20) {
                TopBar { sheet = .settings }
                if model.profiles.isEmpty {
                    Onboarding(model: model, language: selectedLanguage)
                } else {
                    HomeContent(model: model, openReport: { sheet = .report }, addAccess: { sheet = .access })
                }
            }
            .frame(maxWidth: 500)
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .background(tokens.bg.ignoresSafeArea())
        .tint(tokens.accent)
        .sheet(item: $sheet) { choice in
            Group {
                switch choice {
                case .settings:
                    SettingsView(model: model, language: $language, theme: $theme, selectedLanguage: selectedLanguage) {
                        sheet = .access
                    }
                case .report:
                    ReportSheet(model: model, language: selectedLanguage)
                case .access:
                    NavigationStack {
                        ScrollView { Onboarding(model: model, language: selectedLanguage).padding(20) }
                            .background(tokens.bg.ignoresSafeArea())
                            .navigationTitle(Copy(language: selectedLanguage)("Add access"))
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { sheet = nil }
                            } }
                    }
                }
            }
            .environment(\.locale, Locale(identifier: selectedLanguage))
            .preferredColorScheme((ThemeChoice(rawValue: theme) ?? .dark).scheme)
        }
    }
}

private struct TopBar: View {
    @Environment(\.colorScheme) private var scheme
    let settings: () -> Void

    var body: some View {
        let tokens = Tokens.of(scheme)
        HStack(spacing: 10) {
            IconView(icon: .logo, size: 22).foregroundStyle(tokens.text)
            Text(verbatim: "XRAYKEEPER").font(.subheadline.weight(.bold)).tracking(2.4).foregroundStyle(tokens.text)
                .accessibilityLabel(Text(verbatim: "XrayKeeper Tunnel"))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: settings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 19))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(tokens.secondary)
                    .background(tokens.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(tokens.line, lineWidth: 1))
            }
            .accessibilityLabel(Text("Settings"))
            .accessibilityIdentifier("settings")
        }
        .padding(.top, 8)
    }
}
