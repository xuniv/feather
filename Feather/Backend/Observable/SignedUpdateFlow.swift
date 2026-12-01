import CoreData
import SwiftUI

@MainActor
final class SignedUpdateFlow: ObservableObject {
	static let shared = SignedUpdateFlow()
	static let automaticallyInstallKey = "Feather.automaticallyInstallSignedUpdates"

	struct Installation: Identifiable {
		let id = UUID()
		let app: Signed
		var warnings: [String] = []
	}

	@Published private(set) var status: String?
	@Published private(set) var activeDownload: Download?
	@Published var signingRequest: SigningRequest?
	@Published var installation: Installation?
	@Published var error: String?
	private var _editorInstallation: Installation?

	var isBusy: Bool { status != nil || signingRequest != nil || installation != nil }

	func start(_ previous: Signed, update: AppUpdate, automaticallyInstall: Bool) {
		guard !isBusy else { return }
		status = .localized("Preparing Update…")
		Task {
			defer {
				status = nil
				activeDownload = nil
			}
			do {
				let original = try await _original(for: update)
				guard !previous.isDeleted, previous.managedObjectContext != nil,
					let identifier = previous.identifier, !identifier.isEmpty else {
					throw UpdateError.originalSignedCopyUnavailable
				}
				var request = SigningRequest(app: original, previousVersion: previous, sourceProvenance: update.sourceProvenance)
				if !automaticallyInstall {
					signingRequest = request
					return
				}

				let configuration = UpdateSigningConfiguration(previous: previous)
				if let reason = _reviewMessage(for: configuration, previous: previous, update: update) {
					request.reviewMessage = reason
					signingRequest = request
					return
				}
				status = .localized("Signing Update…")
				let result = try await FR.signPackageFile(original, using: configuration.options,
					icon: configuration.icon, certificate: previous.certificate, sourceProvenance: update.sourceProvenance)
				guard result.app.identifier == identifier else { throw UpdateError.signedIdentifierChanged }
				if configuration.options.post_deleteAppAfterSigned { Storage.shared.deleteApp(for: original) }
				installation = Installation(app: result.app, warnings: result.warnings)
			} catch is CancellationError {
				return
			} catch {
				self.error = error.localizedDescription
			}
		}
	}

	func cancelDownload() {
		guard let activeDownload else { return }
		DownloadManager.shared.cancelDownload(activeDownload)
	}

	func didSignInEditor(_ signed: Signed) {
		_editorInstallation = Installation(app: signed)
	}

	func didDismissEditor() {
		if let _editorInstallation { installation = _editorInstallation }
		_editorInstallation = nil
	}

	private func _original(for update: AppUpdate) async throws -> Imported {
		let request: NSFetchRequest<Imported> = Imported.fetchRequest()
		let cached = (try? Storage.shared.context.fetch(request)) ?? []
		let imported: Imported
		if let existing = UpdateManager.shared.importedApp(for: update, in: cached) {
			imported = existing
		} else {
			status = .localized("Downloading Update…")
			let uuid: String = try await withCheckedThrowingContinuation { continuation in
				activeDownload = DownloadManager.shared.startDownload(
					from: update.downloadURL, id: "FeatherManualDownload_SignedUpdate_\(UUID().uuidString)",
					sourceProvenance: update.sourceProvenance
				) { result in continuation.resume(with: result) }
			}
			activeDownload = nil
			guard let downloaded = Storage.shared.importedApp(withUUID: uuid) else {
				throw UpdateError.downloadedCopyUnavailable
			}
			imported = downloaded
		}
		guard UpdateManager.shared.matchesIPA(imported, for: update) else { throw UpdateError.downloadDoesNotMatchSource }
		return imported
	}

	private func _reviewMessage(for configuration: UpdateSigningConfiguration, previous: Signed, update: AppUpdate) -> String? {
		if let message = configuration.missingRecipeMessage { return message }
		if !update.isConfirmedNewer {
			return .localized("Feather could not confirm that this is a newer version. Review the update before signing.")
		}
		if !configuration.options.missingSigningInputs.isEmpty {
			return .localized("Some saved signing files are missing. Restore or remove those files before signing the update.")
		}
		guard configuration.options.signingOption == .default,
			let certificate = previous.certificate, !certificate.revoked,
			certificate.expiration.map({ $0 > Date() }) == true,
			Storage.shared.getFile(.certificate, from: certificate) != nil,
			Storage.shared.getFile(.provision, from: certificate) != nil else {
			return .localized("The previous signing certificate is unavailable or expired. Select a valid certificate to continue.")
		}
		return nil
	}

	private enum UpdateError: LocalizedError {
		case originalSignedCopyUnavailable, downloadedCopyUnavailable, downloadDoesNotMatchSource, signedIdentifierChanged

		var errorDescription: String? {
			switch self {
			case .originalSignedCopyUnavailable: .localized("The previous signed copy is no longer available.")
			case .downloadedCopyUnavailable: .localized("The downloaded update could not be opened.")
			case .downloadDoesNotMatchSource: .localized("The IPA’s bundle ID, version, or build differs from the source entry.")
			case .signedIdentifierChanged: .localized("The signed update has a different bundle ID from the previous copy.")
			}
		}
	}
}
