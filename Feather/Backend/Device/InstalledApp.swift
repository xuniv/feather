import Foundation

struct InstalledApp: Identifiable, Sendable {
	enum Distribution: String, Sendable {
		case developer, testFlight, appStore, unknown
	}

	static let attributes = [
		"CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString", "CFBundleVersion",
		"ApplicationType", "SignerIdentity", "TeamIdentifier", "Entitlements", "SourceAppIdentifier", "IsInstalled",
		"IsPlaceholder", "IsBetaApp", "IsTestFlight", "IsAppStoreVendable", "IsAdHocCodeSigned", "IsDeveloperApp"
	]

	let id: String
	let name: String
	let version: String?
	let build: String?
	var teamID: String?
	var signer: String?
	var evidence: Evidence

	struct Evidence: Sendable {
		var isBeta: Bool
		var isStoreVendable: Bool
		var isDeveloper: Bool
		var source: String?
	}

	init?(_ info: [String: Any]) {
		guard let id = Self._string(info["CFBundleIdentifier"]),
			(info["ApplicationType"] as? String).map({ $0 == "User" }) ?? true,
			info["IsInstalled"] as? Bool != false, info["IsPlaceholder"] as? Bool != true else { return nil }
		let entitlements = info["Entitlements"] as? [String: Any]
		self.id = id
		name = Self._string(info["CFBundleDisplayName"]) ?? Self._string(info["CFBundleName"]) ?? id
		version = Self._string(info["CFBundleShortVersionString"])
		build = Self._string(info["CFBundleVersion"])
		teamID = Self._string(info["TeamIdentifier"]) ?? (info["TeamIdentifier"] as? [String])?.first
			?? Self._string(entitlements?["com.apple.developer.team-identifier"])
		signer = Self._string(info["SignerIdentity"])
		evidence = Evidence(
			isBeta: info["IsBetaApp"] as? Bool == true || info["IsTestFlight"] as? Bool == true,
			isStoreVendable: info["IsAppStoreVendable"] as? Bool == true,
			isDeveloper: info["IsAdHocCodeSigned"] as? Bool == true || info["IsDeveloperApp"] as? Bool == true
				|| entitlements?["get-task-allow"] as? Bool == true,
			source: Self._string(info["SourceAppIdentifier"])
		)
	}

	var distribution: Distribution {
		let installer = evidence.source?.lowercased()
		if evidence.isBeta || installer == "com.apple.testflight" { return .testFlight }
		if evidence.isStoreVendable || installer == "com.apple.appstore" { return .appStore }
		let signerPrefixes = ["Apple Development:", "Apple Distribution:", "iPhone Developer:", "iPhone Distribution:"]
		if evidence.isDeveloper || signer.map({ name in signerPrefixes.contains { name.hasPrefix($0) } }) == true {
			return .developer
		}
		return .unknown
	}

	private static func _string(_ value: Any?) -> String? {
		guard let string = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
		return string
	}
}
