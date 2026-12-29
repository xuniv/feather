import Foundation
import Combine
import NimbleExtensions

@MainActor
final class InstalledAppsStore: ObservableObject {
	@Published private(set) var apps: [InstalledApp]?
	@Published private(set) var updates: [String: InstalledAppUpdate] = [:]
	@Published private(set) var isRefreshing = false
	@Published private(set) var isChecking = false
	@Published private(set) var connectionError: String?
	@Published private(set) var updateMessage: String?

	func invalidate() {
		apps = nil
		updates = [:]
		connectionError = nil
		updateMessage = nil
	}

	func refresh(openVPN: Bool) async {
		guard !isRefreshing, !isChecking else { return }
		isRefreshing = true
		connectionError = nil
		defer { isRefreshing = false }
		do {
			let list = try await DeviceConnection.shared.installedApps(openVPN: openVPN)
			try Task.checkCancellation()
			var identifiers: Set<String> = []
			apps = list.filter { identifiers.insert($0.id).inserted }.sorted {
				$0.name.localizedStandardCompare($1.name) == .orderedAscending
			}
			updates = [:]
			updateMessage = nil
		} catch is CancellationError {
			return
		} catch {
			connectionError = error.localizedDescription
		}
	}

	func checkForUpdates(sources: [AltSource], signed: [Signed]) async {
		guard !isChecking, !isRefreshing, let apps else { return }
		updates = [:]
		if sources.isEmpty {
			updateMessage = .localized("Add a source to check for sideloaded app updates.")
			return
		}
		isChecking = true
		updateMessage = nil
		defer { isChecking = false }
		guard let result = await UpdateManager.shared.checkInstalledApps(apps, sources: sources, signed: signed) else {
			updateMessage = .localized("Feather could not read your update sources. Try again later.")
			return
		}
		updates = result
		if result.isEmpty { updateMessage = .localized("No updates found in your sources.") }
	}
}
