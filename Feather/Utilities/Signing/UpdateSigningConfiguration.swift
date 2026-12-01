import NimbleExtensions
import UIKit

@MainActor
struct UpdateSigningConfiguration {
	let options: Options
	let icon: UIImage?
	let hasSavedRecipe: Bool

	init(previous: Signed) {
		let saved = Storage.shared.getUuidDirectory(for: previous)
			.flatMap { try? SavedSigningOptions.load(from: $0) }
		var options = saved?.options ?? OptionsManager.shared.options
		// Updates must reuse the installed identity, including an old duplicate's suffix.
		options.duplicateApp = false
		options.appIdentifier = previous.identifier
		options.appName = previous.name ?? options.appName
		if saved == nil {
			options.appVersion = nil
			if previous.certificate != nil { options.signingOption = .default }
		}
		self.options = options
		icon = saved?.iconPNG.flatMap { UIImage(data: $0) }
		hasSavedRecipe = saved != nil
	}

	var missingRecipeMessage: String? {
		hasSavedRecipe ? nil : .localized("Review the signing options and select any tweaks again. This signed copy has no saved settings.")
	}
}
