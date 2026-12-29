import SwiftUI
import CoreData
import NimbleExtensions

struct InstalledAppsView: View {
	@ObservedObject var store: InstalledAppsStore
	let showAppStore: Bool
	@State private var _filter: Filter = .all
	@State private var _search = ""
	@AppStorage("feather.selectedCert") private var _certificateIndex = 0
	@AppStorage(SignedUpdateFlow.automaticallyInstallKey) private var _automaticallyInstall = true
	@FetchRequest(sortDescriptors: [NSSortDescriptor(keyPath: \AltSource.name, ascending: true)]) private var _sources: FetchedResults<AltSource>
	@FetchRequest(sortDescriptors: [NSSortDescriptor(keyPath: \Signed.date, ascending: false)]) private var _signed: FetchedResults<Signed>
	@FetchRequest(sortDescriptors: [NSSortDescriptor(keyPath: \CertificatePair.date, ascending: false)]) private var _certificates: FetchedResults<CertificatePair>

	var body: some View {
		List {
			if store.isRefreshing { ProgressView(.localized("Reading Installed Apps…")) }
			if let problem = store.connectionError {
				Section {
					Text(problem).foregroundStyle(.secondary)
					Button(.localized("Retry Device Connection"), systemImage: "link", action: _reload)
						.disabled(store.isRefreshing || store.isChecking)
				}
			}
			if store.apps != nil {
				if !showAppStore { _filterSection }
				let apps = _filteredApps
				if apps.isEmpty {
					Text(.localized("No matching apps.")).foregroundStyle(.secondary)
				}
				ForEach(apps) { app in
					NavigationLink {
						_details(app)
					} label: {
						HStack {
							VStack(alignment: .leading, spacing: 4) {
								Text(app.name)
								Text(app.id).font(.caption).foregroundStyle(.secondary)
								if !showAppStore {
									Text(_distributionLabel(app)).font(.caption).foregroundStyle(.secondary)
								}
							}
							Spacer()
							if let update = store.updates[app.id] {
								Label(update.available.remoteVersion, systemImage: "arrow.down.circle")
									.font(.subheadline).foregroundStyle(Color.accentColor)
									.accessibilityLabel(Text(verbatim: .localized("Update Available (%@)", arguments: update.available.remoteVersion)))
							} else if let version = app.version {
								Text(version).font(.subheadline).foregroundStyle(.secondary)
							}
						}
					}
				}
			}
		}
		.navigationTitle(showAppStore ? .localized("App Store Apps") : .localized("Sideloaded Apps"))
		.searchable(text: $_search)
		.refreshable { await store.refresh(openVPN: false) }
		.toolbar {
			ToolbarItem(placement: .topBarTrailing) {
				Button(action: _reload) { Image(systemName: "arrow.clockwise") }
					.disabled(store.isRefreshing || store.isChecking)
					.accessibilityLabel(.localized("Refresh Installed Apps"))
			}
		}
		.task {
			if store.apps == nil && store.connectionError == nil { await store.refresh(openVPN: false) }
		}
	}

	private var _filterSection: some View {
		Section {
			Picker(.localized("Filter"), selection: $_filter) {
				ForEach(Filter.allCases, id: \.self) { Text($0.title).tag($0) }
			}
			Button(.localized("Check for Updates"), systemImage: "arrow.triangle.2.circlepath") {
				Task { await store.checkForUpdates(sources: Array(_sources), signed: Array(_signed)) }
			}
			.disabled(store.isRefreshing || store.isChecking || store.connectionError != nil)
			if store.isChecking { ProgressView(.localized("Checking for Updates…")) }
		} footer: {
			if let message = store.updateMessage { Text(message) }
		}
	}

	private var _selectedTeamIDs: [String] {
		guard _certificates.indices.contains(_certificateIndex) else { return [] }
		return Storage.shared.getProvisionFileDecoded(for: _certificates[_certificateIndex])?.TeamIdentifier ?? []
	}

	private var _filteredApps: [InstalledApp] {
		let teams = _selectedTeamIDs
		return (store.apps ?? []).filter { app in
			guard _search.isEmpty || app.name.localizedCaseInsensitiveContains(_search)
				|| app.id.localizedCaseInsensitiveContains(_search) else { return false }
			if showAppStore { return app.distribution == .appStore }
			guard app.distribution != .appStore else { return false }
			switch _filter {
			case .all: return true
			case .sameTeam: return app.distribution == .developer && app.teamID.map(teams.contains) == true
			case .otherTeam: return app.distribution == .developer && !teams.isEmpty && app.teamID.map { !teams.contains($0) } == true
			case .sideloaded: return app.distribution == .developer
			case .testFlight: return app.distribution == .testFlight
			case .unknown: return app.distribution == .unknown
			case .updates: return store.updates[app.id] != nil
			}
		}
	}

	private func _details(_ app: InstalledApp) -> some View {
		Form {
			Section {
				LabeledContent(.localized("Bundle ID"), value: app.id).textSelection(.enabled)
				LabeledContent(.localized("Installed Version"), value: app.version ?? .localized("Unknown"))
				if let build = app.build { LabeledContent(.localized("Build"), value: build) }
				LabeledContent(.localized("Distribution"), value: _distributionLabel(app))
				if let team = app.teamID { LabeledContent(.localized("Signing Team"), value: team) }
				if let signer = app.signer { LabeledContent(.localized("Signing Identity"), value: signer) }
			}
			if let record = app.store, record.itemID != nil || record.isManifest {
				Section(.localized("App Store")) {
					if let id = record.itemID { LabeledContent(.localized("App Store ID"), value: id) }
					if let version = record.versionID { LabeledContent(.localized("Store Version ID"), value: version) }
					LabeledContent(.localized("Purchase Record"), value: _purchaseStatus(app, record))
					if let url = record.productURL { Link(.localized("View in App Store"), destination: url) }
				}
			}
			if let update = store.updates[app.id] {
				Section(.localized("Update Available")) {
					LabeledContent(.localized("Available Version"), value: update.available.remoteVersion)
					if let build = update.available.remoteBuild { LabeledContent(.localized("Build"), value: build) }
					LabeledContent(.localized("Source"), value: update.available.sourceProvenance.sourceRepositoryName ?? update.available.sourceURL.absoluteString)
					if let signed = update.signedCopy {
						if _automaticallyInstall {
							Button(.localized("Update")) {
								SignedUpdateFlow.shared.start(signed, update: update.available, automaticallyInstall: true)
							}
						}
						Button(.localized("Sign Update Version")) {
							SignedUpdateFlow.shared.start(signed, update: update.available, automaticallyInstall: false)
						}
					} else {
						Button(.localized("Download Update")) {
							_ = DownloadManager.shared.startDownload(from: update.available.downloadURL,
								id: "FeatherManualDownload_Installed_\(app.id)", sourceProvenance: update.available.sourceProvenance)
						}
					}
				}
			}
			Button(.localized("Open")) { UIApplication.openApp(with: app.id) }
		}
		.navigationTitle(app.name)
		.navigationBarTitleDisplayMode(.inline)
	}

	private func _purchaseStatus(_ app: InstalledApp, _ record: StoreRecord) -> String {
		if record.isManifest { return .localized("Server Installation") }
		return record.hasStorePurchase && app.distribution == .appStore ? .localized("Confirmed") : .localized("Unconfirmed")
	}

	private func _distributionLabel(_ app: InstalledApp) -> String {
		switch app.distribution {
		case .developer: .localized("Sideloaded")
		case .testFlight: "TestFlight"
		case .appStore: .localized("App Store")
		case .unknown: .localized("Unverified Distribution")
		}
	}

	private func _reload() { Task { await store.refresh(openVPN: true) } }

	private enum Filter: CaseIterable {
		case all, sameTeam, otherTeam, sideloaded, testFlight, unknown, updates

		var title: String {
			switch self {
			case .all: .localized("All")
			case .sameTeam: .localized("Same Signing Team")
			case .otherTeam: .localized("Other Signing Teams")
			case .sideloaded: .localized("Sideloaded")
			case .testFlight: "TestFlight"
			case .unknown: .localized("Unverified Distribution")
			case .updates: .localized("Updates Available")
			}
		}
	}
}
