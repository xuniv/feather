import Foundation

struct InstalledApp: Identifiable, Sendable {
	enum Distribution: String, Sendable {
		case developer, testFlight, appStore, unknown
	}

	static let attributes = [
		"CFBundleIdentifier", "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString", "CFBundleVersion",
		"ApplicationType", "SignerIdentity", "TeamIdentifier", "Entitlements", "SourceAppIdentifier", "IsInstalled",
		"IsPlaceholder", "IsBetaApp", "IsTestFlight", "IsAppStoreVendable", "IsAdHocCodeSigned", "IsDeveloperApp", "iTunesMetadata"
	]

	let id: String
	let name: String
	let version: String?
	let build: String?
	let store: StoreRecord?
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
		store = StoreRecord(info["iTunesMetadata"])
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
		if store?.hasStorePurchase == true { return .appStore }
		return .unknown
	}

	private static func _string(_ value: Any?) -> String? {
		guard let string = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
		return string
	}
}

/// Retain only public catalog identifiers and evidence of a purchase. Never
/// carry account fields or an enterprise installation URL into the app list.
struct StoreRecord: Equatable, Sendable {
	static let purchaseKey = "com.apple.iTunesStore.downloadInfo"
	static let maximumSize = 4 * 1024 * 1024
	let itemID: String?
	let versionID: String?
	let hasPurchase: Bool
	let isManifest: Bool

	init?(_ raw: Any?) {
		let fields: [String: Any]
		if let data = raw as? Data, data.count <= Self.maximumSize,
			let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
			fields = plist
		} else if let dict = raw as? [String: Any] {
			fields = dict
		} else { return nil }
		itemID = Self.identifier(fields["itemId"])
		versionID = Self.identifier(fields["softwareVersionExternalIdentifier"])
		let purchase = fields[Self.purchaseKey] as? [String: Any]
		hasPurchase = (purchase?["accountInfo"] as? [String: Any])?.isEmpty == false
		isManifest = fields["enterpriseInstallURL"] != nil
	}

	static func identifier(_ raw: Any?) -> String? {
		let text: String
		if let string = raw as? String { text = string }
		else if let number = raw as? NSNumber, String(cString: number.objCType) != "c" {
			text = number.stringValue
		} else { return nil }
		guard text.utf8.count <= 20, text.utf8.allSatisfy({ (48...57).contains($0) }),
			let value = UInt64(text), value > 0 else { return nil }
		return String(value)
	}

	var hasStorePurchase: Bool { itemID != nil && hasPurchase && !isManifest }

	var productURL: URL? {
		itemID.flatMap { URL(string: "https://apps.apple.com/app/id" + $0) }
	}
}
