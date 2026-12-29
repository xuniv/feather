import Foundation
import ZIPFoundation

/// Inspect bounded entries in place. Keep only non-account metadata between import and installation.
struct OriginalIPAMetadata: Sendable, Equatable {
    let identifier: String
    let name: String
    let build: String
    let version: String
    let minimumOS: String?
    let store: StoreRecord?
    let hasLicenseFile: Bool
    let usesLegacyRecord: Bool

    struct Failure: LocalizedError {
        var errorDescription: String? { NSLocalizedString("Choose an iOS IPA containing one main app with a valid bundle identifier and build version.", comment: "") }
    }

    struct StoreFailure: LocalizedError {
        var errorDescription: String? {
            NSLocalizedString("The App Store metadata is damaged or belongs to another app. Download the original IPA again.", comment: "")
        }
    }

    static func read(_ url: URL) throws -> Self {
        try inspect(url).metadata
    }

    /// Only the local installation request may use the optional, short-lived
    /// metadata override. The original ZIP and all SC_Info files remain intact.
    static func inspect(_ url: URL) throws -> (metadata: Self, override: Data?) {
        let archive = try Archive(url: url, accessMode: .read)
        var main: Entry?
        var purchase: Entry?
        var licensedApps = Set<String>()
        for (index, entry) in archive.enumerated() {
            guard index < 100_000 else { throw Failure() }
            if entry.path == "iTunesMetadata.plist" {
                guard purchase == nil else { throw StoreFailure() }
                purchase = entry
                continue
            }
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 3, parts[0] == "Payload", parts[1].hasSuffix(".app"), parts[1] != ".app" else { continue }
            if parts.count == 3, parts[2] == "Info.plist" {
                guard main == nil else { throw Failure() }
                main = entry
            } else if parts.count == 4, parts[2] == "SC_Info", parts[3].lowercased().hasSuffix(".sinf"),
                      entry.type == .file, entry.uncompressedSize > 0 {
                licensedApps.insert(String(parts[1]))
            }
        }
        guard let main else { throw Failure() }
        let info = try dictionary(main, in: archive, limit: 1024 * 1024)
        let hasLicense = licensedApps.contains(String(main.path.split(separator: "/")[1]))
        let app = try parse(info, hasLicense: hasLicense)
        guard let purchase else { return (app, nil) }
        guard let record = try? dictionary(purchase, in: archive, limit: StoreRecord.maximumSize) else { throw StoreFailure() }
        for key in ["softwareVersionBundleId", "bundleIdentifier", "CFBundleIdentifier"] where record[key] != nil {
            guard record[key] as? String == app.identifier else { throw StoreFailure() }
        }
        let store = StoreRecord(record)
        let override = hasLicense ? try legacyMetadata(record, store: store) : nil
        return (try parse(info, store: store, hasLicense: hasLicense, usesLegacyRecord: override != nil), override)
    }

    private static func dictionary(_ entry: Entry, in archive: Archive, limit: Int) throws -> [String: Any] {
        guard entry.type == .file, entry.uncompressedSize <= UInt64(limit) else { throw Failure() }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard chunk.count <= limit - data.count else { throw Failure() }
            data.append(chunk)
        }
        guard checksum == entry.checksum, data.count == Int(entry.uncompressedSize),
              let fields = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw Failure()
        }
        return fields
    }

    /// ipatool can put the purchaser under flat keys. Project only fields
    /// supplied by this package into the system's downloadInfo representation.
    /// Native records are read directly by installd, as in iPadn's normal mode.
    private static func legacyMetadata(_ source: [String: Any], store: StoreRecord?) throws -> Data? {
        guard let store, !store.isManifest, let item = store.itemID.flatMap(UInt64.init),
              source[StoreRecord.purchaseKey] == nil else { return nil }
        func text(_ key: String) -> String? {
            guard let value = source[key] as? String, !value.isEmpty, value.utf8.count <= 512,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return value
        }
        var account: [String: Any] = [:]
        // Never merge conflicting accounts from different export formats.
        let aliases = ["apple-id", "appleId", "AppleID", "userName"].compactMap(text)
        guard Set(aliases.map { $0.lowercased() }).count <= 1 else { throw StoreFailure() }
        if let appleID = aliases.first {
            account["AppleID"] = appleID
            account["UserName"] = appleID
        }
        for (field, alias) in [("DSPersonID", "dsPersonId"), ("DownloaderID", "downloader-id"), ("PurchaserID", "purchaser-id")] {
            if let value = StoreRecord.identifier(source[field] ?? source[alias]).flatMap(UInt64.init) {
                account[field] = NSNumber(value: value)
            }
        }
        guard !account.isEmpty else { return nil }
        if let storefront = text("AccountStoreFront") { account["AccountStoreFront"] = storefront }
        var download: [String: Any] = ["accountInfo": account]
        if let date = source["purchaseDate"] as? Date {
            download["purchaseDate"] = ISO8601DateFormatter().string(from: date)
        } else if let date = text("purchaseDate") { download["purchaseDate"] = date }
        // A legacy export may also contain URLs or session fields. Only
        // forward store identifiers, catalog values and purchase attributes.
        var fields: [String: Any] = [:]
        for key in ["itemName", "artistId", "artistName", "sellerName", "genre", "genreId", "kind",
                    "softwareVersionBundleId", "bundleShortVersionString", "bundleVersion", "bundleDisplayName",
                    "releaseDate", "copyright", "product-type", "StoreFront", "storefront", "purchaseDate",
                    "apple-id", "appleId", "userName", "DSPersonID", "downloader-id", "purchaser-id"] {
            let value = source[key]
            if value is String || value is NSNumber || value is Date { fields[key] = value }
        }
        if let versionID = store.versionID.flatMap(UInt64.init) {
            fields["softwareVersionExternalIdentifier"] = NSNumber(value: versionID)
        }
        fields["itemId"] = NSNumber(value: item)
        fields[StoreRecord.purchaseKey] = download
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
        guard data.count <= StoreRecord.maximumSize else { throw StoreFailure() }
        return data
    }

    static func parse(_ info: [String: Any], store: StoreRecord? = nil, hasLicense: Bool = false,
                      usesLegacyRecord: Bool = false) throws -> Self {
        func text(_ key: String, limit: Int = 255) -> String? {
            guard let value = info[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.count <= limit, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return value
        }
        guard let identifier = text("CFBundleIdentifier"),
              identifier.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*$"#, options: .regularExpression) != nil,
              let build = text("CFBundleVersion", limit: 128),
              (info["CFBundleSupportedPlatforms"] as? [String] ?? []).contains("iPhoneOS") ||
                (info["DTPlatformName"] as? String)?.lowercased() == "iphoneos" else { throw Failure() }
        return .init(identifier: identifier, name: text("CFBundleDisplayName") ?? text("CFBundleName") ?? identifier,
                     build: build, version: text("CFBundleShortVersionString", limit: 128) ?? build,
                     minimumOS: text("MinimumOSVersion", limit: 32), store: store,
                     hasLicenseFile: hasLicense, usesLegacyRecord: usesLegacyRecord)
    }
}
