import SwiftUI
import NimbleExtensions
import UniformTypeIdentifiers

struct OriginalIPAView: View {
    let onInstalled: () -> Void
    private struct Request: Identifiable {
        let item: OriginalIPAStore.Item
        let method: InstallationMethod
        var id: UUID { item.id }
    }

    @StateObject private var store = OriginalIPAStore.shared
    @State private var choosing = false
    @State private var busy = false
    @State private var error: String?
    @State private var selected: Request?
    @State private var retained: OriginalIPAStore.Item?

    var body: some View {
        Form {
            Section {
                Button { choosing = true } label: {
                    Label(.localized("Choose IPA File"), systemImage: "doc.badge.plus")
                }
                .disabled(busy)
                if busy { ProgressView(.localized("Importing IPA…")) }
                if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            } footer: {
                Text(.localized("Import an IPA from ipatool or another tool. Original files are stored separately for up to 24 hours or until Feather restarts, with an 8 GiB total limit."))
            }
            Section {
                Text(.localized("Use iDevice for App Store updates. Feather transfers the original IPA and its license without re-signing. You need this device’s pairing file and a loopback VPN."))
                NavigationLink {
                    Form { TunnelView() }.navigationTitle(.localized("Device Connection"))
                } label: {
                    Label(.localized("Device Connection"), systemImage: "link")
                }
            } footer: {
                Text(.localized("To restore a purchase record after a server installation, install the same or a newer IPA with iDevice. Server installation may prevent App Store updates."))
            }
            ForEach(store.items) { item in
                Section {
                    Text(item.metadata.name).font(.headline)
                    Text(item.metadata.identifier).font(.caption).textSelection(.enabled)
                    Text("\(item.metadata.version) (\(item.metadata.build))")
                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    if let minimum = item.metadata.minimumOS {
                        LabeledContent(.localized("Minimum iOS Version"), value: minimum)
                    }
                    if let id = item.metadata.store?.itemID {
                        LabeledContent(.localized("App Store ID"), value: id)
                    }
                    LabeledContent(.localized("Purchase Metadata"), value: recordStatus(item.metadata))
                    if let minimum = item.metadata.minimumOS,
                       AppVersionOrder.compare(UIDevice.current.systemVersion, minimum) == .orderedAscending {
                        Text(.localized("Update iOS to install this version.")).foregroundStyle(.secondary)
                    } else {
                        Button(.localized("Install with iDevice"), systemImage: "iphone") {
                            install(item, using: .iDevice)
                        }
                        Button(.localized("Install via Server"), systemImage: "server.rack") {
                            install(item, using: .server)
                        }
                    }
                    Button(.localized("Delete"), role: .destructive) { store.remove(item) }
                }
            }
        }
        .sheet(item: $selected, onDismiss: {
            if let retained { store.release(retained) }
            retained = nil
        }) { request in
            if request.method == .iDevice {
                OriginalIPAInstallView(item: request.item, onInstalled: onInstalled)
                    .presentationDetents([.medium, .large])
            } else {
                InstallPreviewView(serverOriginal: request.item)
                    .presentationDetents([.height(220)])
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.ipa]) { result in
            switch result {
            case .success(let url):
                busy = true
                Task {
                    defer { busy = false }
                    do { error = nil; try await store.add(url) }
                    catch { self.error = error.localizedDescription }
                }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .onAppear { store.cleanup() }
        .navigationTitle(.localized("Original IPA"))
    }

    private func install(_ item: OriginalIPAStore.Item, using method: InstallationMethod) {
        store.retain(item)
        retained = item
        selected = Request(item: item, method: method)
    }

    private func recordStatus(_ metadata: OriginalIPAMetadata) -> String {
        if metadata.store?.hasStorePurchase == true { return .localized("Included") }
        if metadata.usesLegacyRecord { return .localized("Legacy Account Fields") }
        return .localized("Not Found")
    }
}
