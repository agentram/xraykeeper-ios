import MobileCore
import SwiftUI

/// Everything rare lives here: access, appearance, help and versions.
struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: TunnelModel
    @Binding var language: String
    @Binding var theme: String
    let selectedLanguage: String
    let addAccess: () -> Void
    @State private var confirmsRemoval = false

    var body: some View {
        let tokens = Tokens.of(scheme)
        let copy = Copy(language: selectedLanguage)
        NavigationStack {
            List {
                Section(copy("Access")) {
                    if model.canUpdateProfiles {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Subscription").foregroundStyle(tokens.text)
                                if let updated = model.subscriptionUpdatedAt {
                                    TimelineView(.periodic(from: .now, by: 30)) { context in
                                        (Text("Updated") + Text(verbatim: " ")
                                            + Text(verbatim: RelativeTime.text(updated, now: context.date, locale: locale))
                                            + Text(verbatim: " · ") + Text("\(model.profiles.count) profiles"))
                                            .font(.footnote).foregroundStyle(tokens.secondary)
                                            .accessibilityIdentifier("profiles-updated")
                                    }
                                }
                            }
                            Spacer()
                            Button("Update") { Task { await model.refresh() } }
                                .disabled(model.busy)
                                .accessibilityIdentifier("update-profiles")
                        }
                        .frame(minHeight: 44)
                    }
                    if let access = model.access { accessRows(access, tokens: tokens) }
                    if model.canUpdateProfiles, let issue = model.issue {
                        Text(LocalizedStringKey(issue)).font(.footnote).foregroundStyle(tokens.secondary)
                            .accessibilityIdentifier("settings-message")
                    }
                    if model.needsNewAccess {
                        Text("Ask your administrator for a new code or link to resume profile updates.")
                            .font(.footnote).foregroundStyle(tokens.secondary)
                    }
                    Button("Add access", action: addAccess)
                        .disabled(model.busy)
                        .accessibilityIdentifier("add-access")
                }
                .listRowBackground(tokens.surface)
                Section(copy("Appearance")) {
                    Picker(selection: $theme) {
                        ForEach(ThemeChoice.allCases) { Text($0.title).tag($0.rawValue) }
                    } label: { Text("Theme") }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("theme")
                    Picker("Language", selection: $language) {
                        Text("Same as phone").tag("system")
                        Text(verbatim: "English").tag("en")
                        Text(verbatim: "Русский").tag("ru")
                        Text(verbatim: "简体中文").tag("zh-Hans")
                    }
                    .pickerStyle(.inline)
                }
                .listRowBackground(tokens.surface)
                Section(copy("Advanced")) {
                    NavigationLink {
                        HelpView(model: model, language: selectedLanguage)
                    } label: { Text("Help and problem report") }
                    .accessibilityIdentifier("help")
                }
                .listRowBackground(tokens.surface)
                Section(copy("About")) {
                    Text(verbatim: "XrayKeeper Tunnel \(Self.appVersion) · Core \(Self.coreVersion)")
                        .foregroundStyle(tokens.secondary)
                        .accessibilityIdentifier("versions")
                    if model.canUpdateProfiles || !model.profiles.isEmpty || model.canResume || model.needsNewAccess {
                        Button("Remove access from this phone", role: .destructive) { confirmsRemoval = true }
                            .disabled(model.busy)
                            .accessibilityIdentifier("remove-access")
                    }
                }
                .listRowBackground(tokens.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(tokens.bg.ignoresSafeArea())
            .navigationTitle(copy("Settings"))
            .tint(tokens.accent)
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            } }
            .confirmationDialog(Text("Remove access"), isPresented: $confirmsRemoval, titleVisibility: .visible) {
                Button("Remove access", role: .destructive) { Task { await model.removeAccess(); dismiss() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the saved profiles from this phone.")
            }
        }
    }

    @ViewBuilder private func accessRows(_ access: AccessStatus, tokens: Tokens) -> some View {
        if let notice = AccessNotice(access, now: .now), notice.serious {
            notice.text(locale: locale).foregroundStyle(tokens.danger).accessibilityIdentifier("access-status")
        }
        if let ends = access.expiresAt, ends > .now {
            LabeledContent { Text(verbatim: AccessNotice.day(ends, locale)) } label: { Text("Access until") }
                .accessibilityIdentifier("access-until")
        }
        if let used = access.usedBytes, let total = access.totalBytes {
            LabeledContent {
                Text("\(AccessNotice.bytes(used, locale)) of \(AccessNotice.bytes(total, locale))")
            } label: { Text("Traffic used") }
            .accessibilityIdentifier("access-traffic")
        }
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static var coreVersion: String { AndroidbridgeCoreVersion() }
}

/// Status, the diagnostic report and the preview of what it contains.
struct HelpView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: TunnelModel
    let language: String
    @State private var reportExpanded = false

    var body: some View {
        let tokens = Tokens.of(scheme)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.profiles.isEmpty {
                    Text("Use the subscription code, link or QR from your VPN provider.").foregroundStyle(tokens.text)
                } else {
                    Text(helpNextStep).foregroundStyle(tokens.text)
                }
                ReportFlow(model: model, language: language, startsAtOnce: false)
                DisclosureGroup(isExpanded: $reportExpanded) {
                    Text("Review the connection details before sharing.").padding(.vertical, 8)
                    Text(model.report).font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(tokens.surface, in: RoundedRectangle(cornerRadius: 16))
                    ShareLink(item: model.report) { Label("Share report", systemImage: "square.and.arrow.up") }
                        .accessibilityIdentifier("share-text-report")
                } label: { Text("Problem report").accessibilityIdentifier("problem-report") }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(tokens.bg.ignoresSafeArea())
        .navigationTitle(Copy(language: language)("Help"))
    }

    private var helpNextStep: LocalizedStringKey {
        switch model.phase {
        case .disconnected:
            return model.failure == nil ? "Tap the button to turn on the VPN." : "Try another profile or share a problem report."
        case .waiting, .connecting, .checking, .switching, .reconnecting, .disconnecting:
            return "Wait a moment for the VPN status to update."
        case .connected:
            return "The VPN is ready to use."
        case .unconfirmed:
            return "Try another profile or disconnect to return to your regular internet connection."
        }
    }
}
