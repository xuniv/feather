//
//  UpdateManager.swift
//  Feather
//
//  Created by Dominic on 24.05.2026.
//

import AltSourceKit
import Combine
import CoreData
import Foundation
import NimbleJSON

struct AppUpdate: Identifiable, Equatable {
	let id: String
	let localUUID: String
	let localVersion: String?
	let remoteVersion: String
	let appName: String
	let bundleIdentifier: String
	let downloadURL: URL
	let sourceURL: URL
	let sourceProvenance: SourceAppProvenance
	var localBuild: String?
	var remoteBuild: String?

	var versionOrder: ComparisonResult? {
		guard let localVersion else { return nil }
		let order = AppVersionOrder.compare(remoteVersion, localVersion)
		if order == .orderedSame, let localBuild, let remoteBuild {
			return AppVersionOrder.compare(remoteBuild, localBuild)
		}
		return order
	}

	var isConfirmedNewer: Bool { versionOrder == .orderedDescending }
}

struct InstalledAppUpdate {
	let available: AppUpdate
	let signedCopy: Signed?
}

@MainActor
final class UpdateManager: ObservableObject {
	static let shared = UpdateManager()
	
	typealias RepositoryDataHandler = Result<ASRepository, Error>
	
	@Published private(set) var updates: [String: AppUpdate] = [:]
	@Published private(set) var isChecking = false
	@Published private(set) var lastCheckedDate: Date?
	
	private let _dataService = NBFetchService()
	
	private init() {}
	
	func update(for app: AppInfoPresentable) -> AppUpdate? {
		guard let uuid = app.uuid else { return nil }
		return updates[uuid]
	}

	func importedApp(for update: AppUpdate, in apps: [Imported]) -> Imported? {
		let storage = Storage.shared
		var manualImport: Imported?
		for app in apps {
			guard matchesIPA(app, for: update) else { continue }
			if let metadata = storage.sourceMetadata(for: app) {
				guard metadata.sourceAppIdentifier == update.bundleIdentifier,
					metadata.sourceAppVersion == update.remoteVersion,
					let repository = metadata.sourceRepositoryURL,
					_matchesStoredRepository(storedSourceURL: repository, sourceURL: update.sourceURL) else { continue }
				return app
			}
			if manualImport == nil,
				app.source.map({ _matchesStoredRepository(storedSourceURL: $0, sourceURL: update.sourceURL) }) ?? true {
				manualImport = app
			}
		}
		return manualImport
	}

	func matchesIPA(_ app: Imported, for update: AppUpdate) -> Bool {
		guard app.identifier == update.bundleIdentifier,
			let directory = Storage.shared.getAppDirectory(for: app), let bundle = Bundle(url: directory),
			bundle.bundleIdentifier == update.bundleIdentifier,
			let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? app.version,
			AppVersionOrder.compare(version, update.remoteVersion) == .orderedSame else { return false }
		guard let expected = update.remoteBuild else { return true }
		guard let build = bundle.infoDictionary?["CFBundleVersion"] as? String else { return false }
		return AppVersionOrder.compare(build, expected) == .orderedSame
	}
	
	func checkForUpdates(
		sources: [AltSource],
		localApps: [AppInfoPresentable]
	) async {
		guard !isChecking else { return }
		
		isChecking = true
		defer {
			isChecking = false
			lastCheckedDate = Date()
		}
		
		let repositories = await _fetchRepositories(from: sources)
		updates = _findUpdates(repositories: repositories, localApps: localApps)
	}

	func checkInstalledApps(_ apps: [InstalledApp], sources: [AltSource], signed: [Signed]) async -> [String: InstalledAppUpdate]? {
		let repositories = await _fetchRepositories(from: sources)
		guard !repositories.isEmpty else { return nil }
		let linkedUpdates = _findUpdates(repositories: repositories, localApps: signed)
		var available: [String: InstalledAppUpdate] = [:]
		for app in apps where app.distribution == .developer || app.distribution == .unknown {
			guard let version = app.version else { continue }
			let matches = signed.filter { copy in
				guard copy.identifier == app.id, let localVersion = copy.version,
					AppVersionOrder.compare(localVersion, version) == .orderedSame,
					let team = app.teamID, let certificate = copy.certificate,
					Storage.shared.getProvisionFileDecoded(for: certificate)?.TeamIdentifier.contains(team) == true else { return false }
				return app.build.map { $0 == _build(of: copy) } ?? true
			}
			if matches.count == 1, let copy = matches.first, let uuid = copy.uuid, let update = linkedUpdates[uuid],
				update.isConfirmedNewer {
				available[app.id] = InstalledAppUpdate(available: update, signedCopy: copy)
				continue
			}
			// Keep a known signed copy on its original source, including a renamed bundle ID.
			if matches.contains(where: { Storage.shared.sourceMetadata(for: $0) != nil || $0.source != nil }) { continue }
			for (source, repository) in repositories {
				guard let url = source.sourceURL, let remote = repository.apps.first(where: { $0.id == app.id }),
					let update = _candidate(remote, repository: repository, sourceURL: url, key: app.id,
						localVersion: version, localBuild: app.build), update.isConfirmedNewer else { continue }
				available[app.id] = InstalledAppUpdate(available: update, signedCopy: nil)
				break
			}
		}
		return available
	}

	private func _fetchRepositories(from sources: [AltSource]) async -> [(AltSource, ASRepository)] {
		var repositories: [(AltSource, ASRepository)] = []
		
		for source in sources {
			guard let url = source.sourceURL else {
				continue
			}
			
			guard let repository = await _fetchRepository(from: url) else {
				continue
			}
			
			repositories.append((source, repository))
		}
		
		return repositories
	}
	
	private func _fetchRepository(from url: URL) async -> ASRepository? {
		await withCheckedContinuation { continuation in
			_dataService.fetch(from: url) { (result: RepositoryDataHandler) in
				switch result {
				case .success(let repository):
					continuation.resume(returning: repository)
				case .failure:
					continuation.resume(returning: nil)
				}
			}
		}
	}
	
	private func _findUpdates(
		repositories: [(AltSource, ASRepository)],
		localApps: [AppInfoPresentable]
	) -> [String: AppUpdate] {
		var foundUpdates: [String: AppUpdate] = [:]
		let metadataByUUID = Storage.shared.getSourceMetadata().reduce(into: [String: AppSourceMetadata]()) {
			$0[$1.appUUID] = $1
		}
		let metadataCandidates = localApps.compactMap { app -> SourceMetadataCandidate? in
			guard
				let uuid = app.uuid,
				let metadata = metadataByUUID[uuid]
			else {
				return nil
			}
			return SourceMetadataCandidate(appUUID: uuid, app: app, metadata: metadata)
		}
		
		for localApp in localApps {
			guard let localUUID = localApp.uuid else {
				continue
			}
			
			let sourceAppIdentifier: String
			let sourceAppVersion: String?
			let storedSourceURL: URL
			if let directMetadata = metadataByUUID[localUUID] {
				guard
					let metadataSourceAppIdentifier = directMetadata.sourceAppIdentifier,
					let metadataSourceURL = directMetadata.sourceRepositoryURL
				else {
					continue
				}
				
				sourceAppIdentifier = metadataSourceAppIdentifier
				sourceAppVersion = directMetadata.sourceAppVersion
				storedSourceURL = metadataSourceURL
			} else if let fallback = _fallbackMetadataCandidate(
				for: localApp,
				localUUID: localUUID,
				candidates: metadataCandidates
			) {
				guard
					let metadataSourceAppIdentifier = fallback.metadata.sourceAppIdentifier,
					let metadataSourceURL = fallback.metadata.sourceRepositoryURL
				else {
					continue
				}
				
				sourceAppIdentifier = metadataSourceAppIdentifier
				sourceAppVersion = fallback.metadata.sourceAppVersion
				storedSourceURL = metadataSourceURL
				Storage.shared.copySourceMetadata(
					from: fallback.appUUID,
					to: localUUID,
					kind: localApp.isSigned ? .signed : .imported
				)
			} else if
				let localSourceURL = localApp.source,
				let localIdentifier = localApp.identifier
			{
				sourceAppIdentifier = localIdentifier
				sourceAppVersion = localApp.version
				storedSourceURL = localSourceURL
			} else {
				continue
			}
			
			for (source, repository) in repositories {
				guard let sourceURL = source.sourceURL else {
					continue
				}
				
				guard _matchesStoredRepository(storedSourceURL: storedSourceURL, sourceURL: sourceURL) else {
					continue
				}
				
				guard let remoteApp = repository.apps.first(where: { $0.id == sourceAppIdentifier }) else {
					continue
				}
				
				let localVersion = sourceAppVersion ?? localApp.version
				let localBuild = localVersion == localApp.version && remoteApp.currentAppVersion?.build != nil
					? _build(of: localApp) : nil
				guard let update = _candidate(remoteApp, repository: repository, sourceURL: sourceURL,
					key: localUUID, localVersion: localVersion, localBuild: localBuild),
					update.versionOrder == nil || update.isConfirmedNewer else { continue }
				foundUpdates[localUUID] = update
				break
			}
		}
		
		return foundUpdates
	}

	private func _candidate(_ remote: ASRepository.App, repository: ASRepository, sourceURL: URL,
		key: String, localVersion: String?, localBuild: String?) -> AppUpdate? {
		guard let group = SourceAppProvenance(sourceURL: sourceURL, repository: repository, app: remote),
			let remoteVersion = group.sourceAppVersion, !remoteVersion.isEmpty,
			let downloadURL = group.sourceAppDownloadURL else { return nil }
		return AppUpdate(id: key, localUUID: key, localVersion: localVersion, remoteVersion: remoteVersion,
			appName: remote.currentName, bundleIdentifier: group.sourceAppIdentifier, downloadURL: downloadURL,
			sourceURL: sourceURL, sourceProvenance: group, localBuild: localBuild, remoteBuild: remote.currentAppVersion?.build)
	}

	private func _build(of app: AppInfoPresentable) -> String? {
		Storage.shared.getAppDirectory(for: app).flatMap { Bundle(url: $0) }?.infoDictionary?["CFBundleVersion"] as? String
	}
	
	private func _matchesStoredRepository(
		storedSourceURL: URL,
		sourceURL: URL
	) -> Bool {
		_normalizedSourceURL(storedSourceURL) == _normalizedSourceURL(sourceURL)
	}
	
	private func _normalizedSourceURL(_ url: URL) -> String {
		var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
		let scheme = components?.scheme?.lowercased()
		let host = components?.host?.lowercased()
		components?.scheme = scheme
		components?.host = host
		components?.fragment = nil
		
		let normalized = components?.url ?? url
		let absoluteString = normalized.absoluteString
		return absoluteString.hasSuffix("/") ? String(absoluteString.dropLast()) : absoluteString
	}
	
	private func _fallbackMetadataCandidate(
		for localApp: AppInfoPresentable,
		localUUID: String,
		candidates: [SourceMetadataCandidate]
	) -> SourceMetadataCandidate? {
		guard
			localApp.isSigned,
			let localIdentifier = localApp.identifier,
			let localVersion = localApp.version
		else {
			return nil
		}
		
		return candidates.first {
			$0.appUUID != localUUID &&
			!$0.app.isSigned &&
			$0.app.identifier == localIdentifier &&
			$0.app.version == localVersion
		}
	}
}

private struct SourceMetadataCandidate {
	let appUUID: String
	let app: AppInfoPresentable
	let metadata: AppSourceMetadata
}
