import SwiftUI

/// "Something not working?": the sheet opens already collecting the report.
struct ReportSheet: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: TunnelModel
    let language: String

    var body: some View {
        let tokens = Tokens.of(scheme)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Checking the problem").font(.title2.weight(.bold)).foregroundStyle(tokens.text)
                        .accessibilityIdentifier("report-title")
                    Text("Open the sites that do not work now, then come back.")
                        .font(.subheadline).foregroundStyle(tokens.secondary)
                    ReportFlow(model: model, language: language, startsAtOnce: true).padding(.top, 12)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(tokens.surface.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Check the connection, record the sites the user opens, build the file, share it.
struct ReportFlow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: TunnelModel
    let language: String
    let startsAtOnce: Bool
    @State private var privacy = false

    var body: some View {
        let tokens = Tokens.of(scheme)
        VStack(alignment: .leading, spacing: 16) {
            switch model.collectStep {
            case .idle:
                Text("Checks the connection, then records for a minute while you open the sites that do not work. Nothing is sent until you share it.")
                    .foregroundStyle(tokens.text)
                Button { model.collectReport(language: language) } label: {
                    HStack(spacing: 8) { IconView(icon: .pulse, size: 18); Text("Collect diagnostic report") }
                }
                .buttonStyle(WideButtonStyle())
                .accessibilityIdentifier("collect-report")
            case .checking, .recording, .building:
                HStack(spacing: 18) {
                    countdown(tokens)
                    VStack(alignment: .leading, spacing: 2) {
                        if case let .recording(left) = model.collectStep {
                            Text(verbatim: String(format: "%d:%02d", left / 60, left % 60))
                                .font(.largeTitle.weight(.bold).monospacedDigit())
                                .foregroundStyle(tokens.text)
                            Text("left").foregroundStyle(tokens.secondary)
                        } else {
                            Text(model.collectStep == .checking ? "Checking the connection…" : "Preparing the report…")
                                .foregroundStyle(tokens.text)
                        }
                    }
                }
                steps(tokens)
                if case .recording = model.collectStep {
                    Button("Finish now") { model.finishCollecting() }
                        .buttonStyle(WideButtonStyle(filled: false))
                        .accessibilityIdentifier("finish-now")
                }
            case .ready:
                Label("The report is ready to share.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(tokens.text)
                if model.reportRecordedWhileOff {
                    Text("The VPN was off, so visited sites were not recorded.").foregroundStyle(tokens.secondary)
                }
                if let file = model.reportFile {
                    ShareLink(item: file, subject: Text("Diagnostic report"),
                              message: Text("XrayKeeper Tunnel diagnostic report. It includes device and network details and the names of sites opened during recording.")) {
                        Label("Send report", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(WideButtonStyle())
                    .accessibilityIdentifier("send-report")
                }
                Button("Collect again") { model.resetCollection() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("collect-again")
            }
            DisclosureGroup(isExpanded: $privacy) {
                Text("The report stays on this phone until you share it. It includes device and network details and the names of sites opened during recording. Access codes, keys and server addresses are removed.")
                    .font(.footnote).foregroundStyle(tokens.secondary).padding(.top, 6)
            } label: {
                Text("What is in the report?").font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("report-privacy")
            }
        }
        .onAppear {
            if startsAtOnce && model.collectStep == .idle { model.collectReport(language: language) }
        }
    }

    private func countdown(_ tokens: Tokens) -> some View {
        let progress: Double
        if case let .recording(left) = model.collectStep {
            progress = Double(left) / Double(TunnelModel.collectSeconds)
        } else {
            progress = model.collectStep == .building ? 0 : 1
        }
        return ZStack {
            Circle().stroke(tokens.lineStrong, lineWidth: 6)
            Circle().trim(from: 0, to: progress)
                .stroke(tokens.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .linear(duration: 1), value: progress)
        }
        .frame(width: 76, height: 76)
        .accessibilityHidden(true)
    }

    private func steps(_ tokens: Tokens) -> some View {
        let order: Int
        switch model.collectStep {
        case .checking: order = 0
        case .recording: order = 1
        default: order = 2
        }
        return VStack(alignment: .leading, spacing: 10) {
            step("Connection checked", index: 0, current: order, tokens: tokens)
            step("Recording sites you open", index: 1, current: order, tokens: tokens)
            step("Preparing the report", index: 2, current: order, tokens: tokens)
        }
    }

    private func step(_ title: LocalizedStringKey, index: Int, current: Int, tokens: Tokens) -> some View {
        HStack(spacing: 10) {
            ZStack {
                if index < current {
                    Circle().fill(tokens.green)
                    Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(tokens.bg)
                } else {
                    Circle().stroke(index == current ? tokens.accent : tokens.lineStrong, lineWidth: 1.5)
                }
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(index <= current ? tokens.text : tokens.secondary)
                .font(index == current ? .body.weight(.semibold) : .body)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(index < current ? Text("Done") : Text(verbatim: ""))
    }
}
