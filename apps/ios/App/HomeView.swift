import SwiftUI
import UIKit

/// Home with access: one button, the verdict, the route line, profile chips and the next step.
struct HomeContent: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: TunnelModel
    let openReport: () -> Void
    let addAccess: () -> Void
    @State private var explainsPermission = false
    @State private var explainedPermission = false
    @State private var unencryptedSwitch: MobileProfile?
    @State private var unencryptedTry: MobileProfile?

    var body: some View {
        let tokens = Tokens.of(scheme)
        let look = model.look
        VStack(spacing: 22) {
            ConnectOrb(look: look, label: actionTitle, value: title, enabled: orbEnabled, action: orbTapped)
                .padding(.top, 8)
            Verdict(look: look, title: title, key: model.phase.rawValue + (model.failure ?? ""), detail: detail)
            RouteStrip(look: look, profile: model.selected)
            if let notice = model.accessNotice { AccessNoticeView(notice: notice, refresh: refreshAccess) }
            if model.needsNewAccess {
                // Access moved from the old account delivery: profiles work, updates need a new code.
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ask your administrator for a new code or link to resume profile updates.")
                        .font(.footnote).foregroundStyle(tokens.text)
                    Button("Add access", action: addAccess)
                        .buttonStyle(WideButtonStyle(filled: false))
                        .accessibilityIdentifier("home-add-access")
                }
                .padding(14)
                .background(tokens.surface, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("new-access-notice")
            }
            if let issue = model.issue {
                Text(LocalizedStringKey(issue))
                    .font(.footnote)
                    .foregroundStyle(tokens.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("home-message")
            }
            actions
            ProfileChips(model: model) { profile in
                if model.phase != .disconnected && profile.unencrypted { unencryptedSwitch = profile }
                else { Task { await model.select(profile) } }
            }
            bottomLink.padding(.top, 8)
        }
        .animation(reduceMotion ? nil : Motion.ease, value: model.phase)
        .alert(Text("Allow VPN on this phone"), isPresented: $explainsPermission) {
            Button("Continue") {
                explainedPermission = true
                Task { await model.connect() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("iOS may ask to allow XrayKeeper Tunnel to add a VPN configuration.")
        }
        .confirmationDialog(Text("Change profile"), isPresented: Binding(
            get: { unencryptedSwitch != nil }, set: { if !$0 { unencryptedSwitch = nil } }
        ), titleVisibility: .visible, presenting: unencryptedSwitch) { profile in
            Button("Switch to \(profile.name)") { Task { await model.select(profile) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This profile does not encrypt traffic. Use it only if the others do not work.")
        }
        .confirmationDialog(Text("Change profile"), isPresented: Binding(
            get: { unencryptedTry != nil }, set: { if !$0 { unencryptedTry = nil } }
        ), titleVisibility: .visible, presenting: unencryptedTry) { profile in
            Button("Switch to \(profile.name)") { Task { await model.tryProfile(profile) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This profile does not encrypt traffic. Use it only if the others do not work.")
        }
        .onChange(of: model.look) { next in Haptics.changed(to: next) }
    }

    // MARK: - Words

    private var title: LocalizedStringKey {
        switch model.phase {
        case .disconnected: return model.failure == nil ? "Not connected" : "Could not connect"
        case .waiting: return "Waiting for internet…"
        case .connecting: return "Connecting…"
        case .checking: return "Checking the connection…"
        case .switching: return "Switching to \(model.selected?.name ?? "")…"
        case .reconnecting: return "Reconnecting…"
        case .connected: return "VPN is on"
        case .unconfirmed: return "Sites do not open"
        case .disconnecting: return "Turning off…"
        }
    }

    private var detail: Text? {
        switch model.phase {
        case .disconnected:
            guard let failure = model.failure else {
                return model.accessNotice?.blocking == true ? nil : Text("Tap the button to turn on the VPN")
            }
            return Text(LocalizedStringKey(FailureReason(code: failure).message)) + Text(verbatim: " ")
                + Text("Your regular internet works.")
        case .waiting: return Text("Turn on Wi-Fi or mobile data.")
        case .connecting:
            return Text(model.checkingInternet ? "Checking the internet through the VPN" : "Reaching the server")
        case .checking: return Text("Checking the internet through the VPN")
        case .switching: return Text("The VPN stays on while it switches")
        case .reconnecting: return Text(model.networkChanged ? "Network changed" : "Checking the server again")
        case .connected:
            guard let checked = model.checkedAt else { return Text("Internet works") }
            return Text("Internet works · checked \(RelativeTime.text(checked, locale: locale))")
        case .unconfirmed:
            return Text(LocalizedStringKey(FailureReason(code: model.failure).message))
        case .disconnecting: return nil
        }
    }


    private var actionTitle: LocalizedStringKey {
        switch model.phase {
        case .disconnected: return model.failure == nil ? "Connect" : "Try again"
        case .waiting, .connecting, .checking, .switching: return "Cancel"
        case .disconnecting: return "Turning off…"
        case .reconnecting, .connected, .unconfirmed: return "Disconnect"
        }
    }

    private var orbEnabled: Bool {
        switch model.phase {
        case .disconnecting: return false
        case .disconnected: return model.selected != nil && model.accessNotice?.blocking != true
        default: return true
        }
    }

    private func orbTapped() {
        if model.phase != .disconnected { model.stop() }
        else if !explainedPermission { explainsPermission = true }
        else { Task { await model.connect() } }
    }

    private func refreshAccess() { Task { await model.refresh() } }

    // MARK: - Next step

    @ViewBuilder private var actions: some View {
        switch model.phase {
        case .unconfirmed:
            VStack(spacing: 10) {
                tryNext
                Button { Task { await model.retry() } } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                }
                .buttonStyle(WideButtonStyle(filled: model.nextProfile == nil))
                .accessibilityIdentifier("reconnect")
            }
        case .disconnected where model.failure != nil:
            VStack(spacing: 10) {
                tryNext
                Button { Task { await model.retry() } } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(WideButtonStyle(filled: model.nextProfile == nil))
                .accessibilityIdentifier("try-again")
            }
        case .waiting, .connecting, .checking, .switching:
            Button("Cancel") { model.stop() }
                .buttonStyle(WideButtonStyle(filled: false))
                .accessibilityIdentifier("cancel")
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var tryNext: some View {
        if let next = model.nextProfile {
            Button {
                // A profile that does not encrypt traffic is never chosen without asking.
                if next.unencrypted { unencryptedTry = next } else { Task { await model.tryProfile(next) } }
            } label: {
                HStack(spacing: 8) {
                    IconView(icon: .swap, size: 18)
                    Text("Try \(next.name)")
                }
            }
            .buttonStyle(WideButtonStyle())
            .accessibilityIdentifier("try-next")
        }
    }

    @ViewBuilder private var bottomLink: some View {
        let tokens = Tokens.of(scheme)
        if model.phase == .unconfirmed {
            Button("Turn off VPN") { model.stop() }
                .font(.body.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("turn-off")
        }
        Button(action: openReport) {
            HStack(spacing: 8) {
                IconView(icon: .pulse, size: 18)
                Text(model.phase == .disconnected && model.failure != nil ? "Send a problem report" : "Something not working?")
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(tokens.accent)
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier("report")
    }
}

extension TunnelModel {
    var look: Look {
        switch phase {
        case .disconnected: return failure == nil ? .off : .fail
        case .waiting, .disconnecting: return .off
        case .connecting, .checking, .switching, .reconnecting: return .busy
        case .connected: return .on
        case .unconfirmed: return .warn
        }
    }

}

enum Haptics {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }

    static func changed(to look: Look) {
        switch look {
        case .on: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warn, .fail: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        default: break
        }
    }
}

// MARK: - Components

/// The one control of Home: a large button whose ring shows the state.
struct ConnectOrb: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let look: Look
    let label: LocalizedStringKey
    let value: LocalizedStringKey
    let enabled: Bool
    let action: () -> Void
    @State private var spin = false
    @State private var breathe = false

    var body: some View {
        let tokens = Tokens.of(scheme)
        let color = look.color(tokens)
        Button {
            Haptics.tap()
            action()
        } label: {
            ZStack {
                Circle().fill(tokens.raised)
                Circle().stroke(tokens.line, lineWidth: 1)
                Circle().stroke(tokens.lineStrong.opacity(0.7), lineWidth: 6).padding(9)
                switch look {
                case .busy:
                    Circle()
                        .trim(from: 0, to: reduceMotion ? 1 : 0.28)
                        .stroke(color.opacity(reduceMotion ? 0.7 : 1), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(spin ? 270 : -90))
                        .padding(9)
                        .onAppear { startSpin() }
                case .off:
                    EmptyView()
                default:
                    Circle().stroke(color, lineWidth: 6).padding(9)
                        .shadow(color: color.opacity(look == .on ? (breathe ? 0.45 : 0.18) : 0.25), radius: 18)
                        .onAppear { startBreathing() }
                }
                IconView(icon: .power, size: 54)
                    .foregroundStyle(look == .off ? tokens.secondary : color)
            }
            .frame(width: 196, height: 196)
            .contentShape(Circle())
        }
        .buttonStyle(OrbPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.6)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(value))
        .accessibilityIdentifier("connect")
        .animation(.easeInOut(duration: Motion.standard), value: look)
    }

    private func startSpin() {
        guard !reduceMotion else { return }
        spin = false
        withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { spin = true }
    }

    private func startBreathing() {
        guard !reduceMotion, look == .on else { return }
        withAnimation(.easeInOut(duration: 2).repeatForever(autoreverses: true)) { breathe = true }
    }
}

private struct OrbPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: Motion.fast), value: configuration.isPressed)
    }
}

/// The verdict: a dot with a halo, one title and one line under it.
private struct Verdict: View {
    @Environment(\.colorScheme) private var scheme
    let look: Look
    let title: LocalizedStringKey
    let key: String
    let detail: Text?

    var body: some View {
        let tokens = Tokens.of(scheme)
        VStack(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(look.color(tokens)).frame(width: 10, height: 10)
                    .shadow(color: look.color(tokens).opacity(look == .off ? 0 : 0.6), radius: 4)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.title, design: .default).weight(.bold))
                    .kerning(-0.5)
                    .foregroundStyle(tokens.text)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("vpn-status")
            }
            .id(key)
            .transition(.opacity.combined(with: .offset(y: 4)))
            if let detail {
                detail
                    .font(.subheadline)
                    .foregroundStyle(tokens.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("vpn-detail")
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// "This phone → profile": the Desk setup map in miniature. The line flows while traffic goes.
private struct RouteStrip: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let look: Look
    let profile: MobileProfile?
    @State private var phase: CGFloat = 0

    var body: some View {
        let tokens = Tokens.of(scheme)
        let color = look == .off ? tokens.lineStrong : look.color(tokens)
        let server = FlaggedName(profile?.name ?? "—")
        HStack(spacing: 8) {
            node(Text("This phone"), detail: nil, tokens: tokens)
                .layoutPriority(1)
            Line()
                .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [5, 5], dashPhase: phase))
                .frame(minWidth: 16, maxHeight: 2)
                .id(look)
                .onAppear { flow() }
            node(Text(verbatim: server.name), flag: server.flag, detail: profile?.transportLabel, tokens: tokens)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("This phone") + Text(verbatim: " → \(profile == nil ? "" : server.spoken(locale))"))
        .accessibilityIdentifier("route")
    }

    private func node(_ title: Text, flag: String? = nil, detail: String?, tokens: Tokens) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Circle().fill(look == .off ? tokens.idle : look.color(tokens)).frame(width: 6, height: 6)
                if let flag { Text(verbatim: flag).font(.footnote) }
                title.font(.footnote.weight(.semibold)).foregroundStyle(tokens.text)
                    .lineLimit(1).truncationMode(.tail)
            }
            if let detail {
                Text(verbatim: detail).font(.caption2).foregroundStyle(tokens.secondary).padding(.leading, 12)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tokens.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tokens.line, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func flow() {
        phase = 0
        guard !reduceMotion, look == .busy || look == .on else { return }
        withAnimation(.linear(duration: look == .busy ? 0.8 : 2).repeatForever(autoreverses: false)) { phase = -10 }
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// One tap changes the profile; a running VPN switches without turning off.
struct ProfileChips: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @ObservedObject var model: TunnelModel
    let choose: (MobileProfile) -> Void
    @Namespace private var selection

    var body: some View {
        let tokens = Tokens.of(scheme)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Profile").font(.footnote).foregroundStyle(tokens.secondary)
                Spacer()
                Group {
                    if model.phase == .disconnected { Text("\(model.profiles.count) available") }
                    else { Text("Switches without turning off") }
                }
                .font(.footnote).foregroundStyle(tokens.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.profiles) { profile in chip(profile, tokens: tokens) }
                }
                .padding(.vertical, 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profile-chips")
    }

    private func chip(_ profile: MobileProfile, tokens: Tokens) -> some View {
        let selected = profile.id == model.selected?.id
        return Button { choose(profile) } label: {
            HStack(spacing: 6) {
                Text(verbatim: profile.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                if profile.unencrypted { IconView(icon: .openLock, size: 14).foregroundStyle(tokens.warn) }
            }
            .foregroundStyle(tokens.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background {
                if selected {
                    Capsule().fill(tokens.accent.opacity(0.18))
                        .overlay(Capsule().stroke(tokens.accent, lineWidth: 1.2))
                        .matchedGeometryEffect(id: "selected", in: selection)
                } else {
                    Capsule().fill(tokens.surface).overlay(Capsule().stroke(tokens.line, lineWidth: 1))
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(model.busy || model.phase == .disconnecting)
        .animation(reduceMotion ? nil : .easeInOut(duration: Motion.standard), value: model.selected?.id)
        .accessibilityLabel(Text(verbatim: FlaggedName(profile.name).spoken(locale)))
        .accessibilityHint(profile.unencrypted ? Text("Not encrypted") : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// End date and traffic from the provider. A withdrawal is a card with the next step.
private struct AccessNoticeView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    let notice: AccessNotice
    let refresh: () -> Void

    var body: some View {
        let tokens = Tokens.of(scheme)
        if notice.serious {
            Card {
                notice.text(locale: locale).foregroundStyle(tokens.text)
                if notice.blocking {
                    Button("Check again", action: refresh)
                        .buttonStyle(WideButtonStyle(filled: false))
                        .accessibilityIdentifier("check-access")
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(tokens.danger.opacity(0.6), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("access-notice")
        } else {
            notice.text(locale: locale)
                .font(.footnote)
                .foregroundStyle(tokens.secondary)
                .accessibilityIdentifier("access-notice")
        }
    }
}

extension AccessNotice {
    func text(locale: Locale) -> Text {
        switch self {
        case let .ended(at, _):
            guard let at else { return Text("Your access has ended. Ask the person who gave you access to extend it.") }
            return Text("Your access ended on \(Self.day(at, locale)). Ask the person who gave you access to extend it.")
        case .quotaReached:
            return Text("Traffic limit reached. Ask the person who gave you access.")
        case let .endsSoon(at):
            return Text("Access until \(Self.day(at, locale))")
        case let .nearQuota(used, total):
            return Text("\(Self.bytes(used, locale)) of \(Self.bytes(total, locale)) used")
        }
    }

    static func day(_ date: Date, _ locale: Locale) -> String {
        let format = DateFormatter()
        format.locale = locale
        format.dateStyle = .medium
        format.timeStyle = .none
        return format.string(from: date)
    }

    /// Follows the language chosen in the app; ByteCountFormatter knows only the phone's.
    static func bytes(_ value: Int64, _ locale: Locale) -> String {
        value.formatted(.byteCount(style: .decimal).locale(locale))
    }
}

extension MobileProfile {
    /// A short transport name for the route line, without any address.
    var transportLabel: String {
        let query = connectionLink.split(separator: "?", maxSplits: 1).dropFirst().first ?? ""
        let items = query.split(separator: "&")
        if items.contains("security=reality") { return "REALITY" }
        if items.contains("type=xhttp") { return "XHTTP" }
        if items.contains("security=tls") { return "TLS" }
        return "VLESS"
    }
}

/// How long ago something happened, in one unit: "just now", "5 min. ago", "2 hr. ago".
enum RelativeTime {
    static func text(_ date: Date, now: Date = .now, locale: Locale) -> String {
        if now.timeIntervalSince(date) < 30 { return Copy(language: locale.identifier)("just now") }
        let format = RelativeDateTimeFormatter()
        format.locale = locale
        format.unitsStyle = .short
        return format.localizedString(for: date, relativeTo: now)
    }
}
