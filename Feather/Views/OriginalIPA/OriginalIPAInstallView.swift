import SwiftUI
import NimbleExtensions

struct OriginalIPAInstallView: View {
    let item: OriginalIPAStore.Item
    let onInstalled: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stage = OriginalIPAInstall.Stage.connecting
    @State private var outcome: OriginalIPAInstall.Outcome?
    @State private var error: String?
    @State private var operation: Task<Void, Never>?

    private var finished: Bool { outcome != nil || error != nil }
    private var canCancel: Bool {
        switch stage {
        case .connecting, .checking, .sending: true
        case .submitting, .verifying: false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(spacing: 4) {
                        Text(item.metadata.name).font(.headline)
                        Text("\(item.metadata.version) (\(item.metadata.build))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let outcome {
                        completion(outcome)
                    } else if let error {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                        Text(error)
                    } else {
                        progress
                    }
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
                .padding(24)
            }
            .navigationTitle(.localized("Install with iDevice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if finished {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(.localized("Done")) { dismiss() }
                    }
                } else if canCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(.localized("Cancel")) { operation?.cancel() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(!finished)
        .onAppear {
            guard operation == nil else { return }
            operation = Task { @MainActor in
                do {
                    outcome = try await DeviceConnection.shared.installOriginal(item) { stage = $0 }
                    onInstalled()
                } catch is CancellationError {
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                    if !canCancel { onInstalled() }
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        switch stage {
        case .connecting:
            ProgressView(.localized("Checking Device Connection…"))
        case .checking:
            ProgressView(.localized("Checking Installed Version…"))
        case .sending(let percent):
            percentView(.localized("Transferring Original IPA…"), percent)
        case .submitting(let command, let percent):
            percentView(command == .upgrade ? .localized("Upgrading in Place…") : .localized("Installing"), percent)
        case .verifying:
            ProgressView(.localized("Checking Build and Purchase Record…"))
        }
    }

    private func percentView(_ label: String, _ percent: Int) -> some View {
        VStack {
            Text(label)
            ProgressView(value: Double(percent), total: 100)
            Text("\(percent)%").monospacedDigit().font(.caption)
        }
    }

    @ViewBuilder private func completion(_ result: OriginalIPAInstall.Outcome) -> some View {
        Label(result.command == .upgrade ? .localized("Updated in Place") : .localized("Installed"),
              systemImage: "checkmark.circle.fill")
            .font(.headline).foregroundStyle(.green)
        if result.purchaseConfirmed {
            Text(.localized("iOS reports an App Store purchase record. Sign in with the purchasing account and enable App Updates in Settings. Apple determines when updates are available."))
        } else {
            Text(.localized("Installed build verified. Feather could not confirm the App Store purchase record. Automatic updates may be unavailable."))
        }
        if let url = result.app.store?.productURL ?? item.metadata.store?.productURL {
            Link(.localized("View in App Store"), destination: url)
        }
        Button(.localized("Open")) { UIApplication.openApp(with: item.metadata.identifier) }
            .buttonStyle(.borderedProminent)
    }
}
