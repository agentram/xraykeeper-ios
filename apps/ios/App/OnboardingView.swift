import PhotosUI
import SwiftUI

/// First start and "Add access": scan the QR code or paste the code; the rest is quiet links.
struct Onboarding: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: TunnelModel
    let language: String
    @State private var entersCode = false
    @State private var whereCode = false
    @State private var scansCode = false
    @State private var qrPhoto: PhotosPickerItem?
    @FocusState private var editingCode: Bool

    var body: some View {
        let tokens = Tokens.of(scheme)
        VStack(spacing: 18) {
            ZStack {
                Circle().stroke(tokens.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 4])).frame(width: 112, height: 112)
                Circle().fill(tokens.surface).frame(width: 76, height: 76)
                    .overlay(Circle().stroke(tokens.accent, lineWidth: 1.5))
                IconView(icon: .qr, size: 34).foregroundStyle(tokens.accent)
            }
            .padding(.top, 12)
            .accessibilityHidden(true)
            Text("Add your access")
                .font(.title.weight(.bold)).foregroundStyle(tokens.text)
                .accessibilityIdentifier("onboarding-title")
            Text("Scan the QR code or paste the code you received from the person who gave you access.")
                .font(.subheadline).foregroundStyle(tokens.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if model.needsNewAccess {
                Text("Ask your administrator for a new code or link to resume profile updates.")
                    .font(.footnote).foregroundStyle(tokens.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 10) {
                Button {
                    editingCode = false
                    Task {
                        if await SetupQR.cameraAvailable() { scansCode = true }
                        else { model.qrFailed(camera: true) }
                    }
                } label: {
                    HStack(spacing: 8) { IconView(icon: .qr, size: 18); Text("Scan QR code") }
                }
                .buttonStyle(WideButtonStyle())
                .accessibilityIdentifier("scan-qr")
                Button {
                    entersCode = true
                    editingCode = true
                } label: {
                    HStack(spacing: 8) { IconView(icon: .paste, size: 18); Text("Paste code or link") }
                }
                .buttonStyle(WideButtonStyle(filled: false))
                .accessibilityIdentifier("enter-code")
            }
            .disabled(model.busy)
            .padding(.top, 6)
            if entersCode || !model.code.isEmpty || model.canResume { codeEntry(tokens) }
            if model.recognizedCode {
                Label("Code recognized", systemImage: "checkmark.circle").foregroundStyle(tokens.green)
            }
            if let issue = model.issue {
                Text(LocalizedStringKey(issue))
                    .foregroundStyle(tokens.danger)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("onboarding-message")
            }
            if model.busy { ProgressView() }
            VStack(spacing: 4) {
                PhotosPicker(selection: $qrPhoto, matching: .images) {
                    Text("Choose a QR image").frame(minHeight: 44)
                }
                .accessibilityIdentifier("choose-image")
                .disabled(model.busy)
                Button("Where do I get a code?") { whereCode = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("where-code")
            }
            .font(.body.weight(.semibold))
            .padding(.top, 12)
        }
        .frame(maxWidth: .infinity)
        .onChange(of: qrPhoto) { photo in
            guard let photo else { return }
            editingCode = false
            Task {
                defer { qrPhoto = nil }
                do {
                    guard let data = try await photo.loadTransferable(type: Data.self) else { throw Issue.qr }
                    let value = try await Task.detached(priority: .userInitiated) { try SetupQR.decode(data) }.value
                    model.acceptQR(value)
                    entersCode = true
                } catch {
                    model.qrFailed()
                }
            }
        }
        .sheet(isPresented: $scansCode) {
            NavigationStack {
                SetupQRScanner { code in
                    scansCode = false
                    if let code {
                        model.acceptQR(code)
                        entersCode = true
                    } else { model.qrFailed(camera: true) }
                }
                .navigationTitle(Copy(language: language)("Scan QR code"))
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { scansCode = false }
                } }
            }
            .environment(\.locale, Locale(identifier: language))
        }
        .alert(Text("Where do I get a code?"), isPresented: $whereCode) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("Use the subscription code, link or QR from your VPN provider.")
        }
    }

    private func codeEntry(_ tokens: Tokens) -> some View {
        VStack(spacing: 10) {
            SecureField("Code or subscription link", text: $model.code)
                .focused($editingCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(12)
                .foregroundStyle(tokens.text)
                .background(tokens.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(tokens.lineStrong, lineWidth: 1))
                .accessibilityIdentifier("code-field")
            HStack(spacing: 10) {
                PasteButton(payloadType: String.self) { values in
                    if let value = values.first, value.utf8.count <= 8192 { model.code = value }
                }
                .labelStyle(.titleAndIcon)
                .disabled(model.busy)
                Button {
                    editingCode = false
                    Task { await model.activate() }
                } label: {
                    Text(model.canResume && model.code.isEmpty ? "Finish setup" : "Continue")
                }
                .buttonStyle(WideButtonStyle())
                .disabled(model.busy || (model.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.canResume))
                .accessibilityIdentifier("continue")
            }
        }
    }
}
