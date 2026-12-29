import Foundation

private final class TestDevice: OriginalIPADevice {
    var previous: InstalledApp?
    var race: InstalledApp?
    var after: InstalledApp?
    var failLookup = false
    var failWrite = false
    var failSubmit = false
    var commands: [OriginalIPAInstall.Command] = []
    var queries = 0
    var opened: String?
    var closed = 0
    var removed: String?
    var bytes = Data()
    var chunks = 0
    var metadata: Data?

    func lookup(_ bundleID: String) throws -> InstalledApp? {
        precondition(bundleID == "example.original")
        if failLookup { throw OriginalIPAInstall.Failure.lookup }
        queries += 1
        if !commands.isEmpty { return after }
        if queries > 1, let race { return race }
        return previous
    }
    func open(_ path: String) {
        precondition(path.hasPrefix("PublicStaging/Feather-") && path.hasSuffix(".ipa"))
        opened = path
    }
    func write(_ chunk: Data) throws {
        if failWrite { throw OriginalIPAInstall.Failure.staging }
        precondition(chunk.count <= 1024 * 1024)
        bytes.append(chunk)
        chunks += 1
    }
    func close() { closed += 1 }
    func removeStagedFile(_ path: String) { removed = path }
    func submit(_ command: OriginalIPAInstall.Command, path: String, bundleID: String, metadata: Data?,
                progress: @escaping (Int) -> Void) throws {
        precondition(bundleID == "example.original" && path == opened && closed == 1)
        commands.append(command)
        self.metadata = metadata
        if failSubmit { throw OriginalIPAInstall.Failure.rejected }
        progress(70)
    }
}

func checkNativeIPA() throws {
    func encode(_ fields: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
    }
    let appInfo = info.merging(["MinimumOSVersion": "17.2"]) { _, new in new }
    let purchase: [String: Any] = [
        "softwareVersionBundleId": "example.original", "itemId": "123", "softwareVersionExternalIdentifier": "54",
        "apple-id": "test@example.invalid", "DSPersonID": "785", "purchaseDate": Date(timeIntervalSince1970: 12345),
        "downloadURL": "https://example.invalid/unused", "secret": Data([1])
    ]
    let native = purchase.merging([StoreRecord.purchaseKey: ["accountInfo": ["DSPersonID": 785]]]) { _, new in new }
    let web = purchase.merging(["enterpriseInstallURL": "https://example.invalid"]) { _, new in new }
    func installed(_ record: [String: Any], _ build: String = "42") -> InstalledApp {
        InstalledApp(appInfo.merging(["iTunesMetadata": record, "CFBundleVersion": build]) { _, new in new })!
    }
    let main = ("Payload/Original.app/Info.plist", try encode(appInfo))
    let license = ("Payload/Original.app/SC_Info/Original.sinf", Data([0, 1, 2]))
    let root = "iTunesMetadata.plist"
    let legacy = try fixture("legacy", entries: [main, license, (root, try encode(purchase)),
        ("Payload/Original.app/PlugIns/Widget.appex/SC_Info/Widget.sinf", Data([3, 4]))])
    // Make this a multi-chunk transfer even after compression.
    let extra = Data((0..<(1024 * 1024 + 5000)).map { _ in UInt8.random(in: .min ... .max) })
    let original = try fixture("store", entries: [main, license, (root, try encode(native)),
        ("Payload/Original.app/Original", extra)])
    let target = try OriginalIPAMetadata.read(original)
    precondition(target.store?.hasStorePurchase == true && target.hasLicenseFile && target.minimumOS == "17.2")
    precondition(!target.usesLegacyRecord && !String(reflecting: target).contains("test@example.invalid"))
    let older = try OriginalIPAMetadata.read(legacy)
    precondition(older.usesLegacyRecord && older.store?.itemID == "123")
    let extensionOnly = try fixture("extension", entries: [main, (root, try encode(purchase)),
        ("Payload/Original.app/PlugIns/Widget.appex/SC_Info/Widget.sinf", Data([0]))])
    let unsupported = try OriginalIPAMetadata.inspect(extensionOnly)
    precondition(unsupported.override == nil && !unsupported.metadata.hasLicenseFile)
    let plain = try fixture("plain", entries: [main, license])
    let missing = try OriginalIPAMetadata.inspect(plain)
    precondition(missing.override == nil && missing.metadata.store == nil)
    let webFixture = try fixture("manifest", entries: [main, license, (root, try encode(web))])
    let manifestPackage = try OriginalIPAMetadata.inspect(webFixture)
    precondition(manifestPackage.override == nil && manifestPackage.metadata.store?.isManifest == true)
    for entries in [
        [(root, Data([1, 2, 3]))],
        [(root, Data(repeating: 0, count: StoreRecord.maximumSize + 1))],
        [(root, try encode(purchase)), (root, try encode(purchase))],
        [(root, try encode(["softwareVersionBundleId": "example.other"]))],
        [(root, try encode(purchase.merging(["userName": "other@example.invalid"]) { _, new in new }))]
    ] {
        let invalid = try fixture(UUID().uuidString, entries: [main, license] + entries)
        expectFailure { _ = try OriginalIPAMetadata.read(invalid) }
    }

    @discardableResult func run(_ device: TestDevice, _ url: URL = legacy, cancelTransfer: Bool = false) throws -> OriginalIPAInstall.Outcome {
        let bytes = try Data(contentsOf: url)
        let cancel = Progress(totalUnitCount: 0)
        var stages: [OriginalIPAInstall.Stage] = []
        let result = try OriginalIPAInstall.run(url: url, size: Int64(bytes.count),
            expected: OriginalIPAMetadata.read(url), device: device, cancellation: cancel) { stage in
                stages.append(stage)
                if cancelTransfer, case .sending = stage { cancel.cancel() }
            }
        precondition(device.bytes == bytes && device.opened == device.removed && device.closed == 1)
        precondition(stages.contains(.sending(100)) && stages.contains(.submitting(result.command, 70)) && stages.last == .verifying)
        let unchanged = try Data(contentsOf: url)
        precondition(unchanged == bytes)
        return result
    }
    let fresh = TestDevice()
    fresh.after = installed(native)
    let newApp = try run(fresh, original)
    precondition(newApp.purchaseConfirmed && fresh.commands == [.install] && fresh.metadata == nil && fresh.chunks >= 2)
    let restore = TestDevice()
    restore.previous = installed(web)
    restore.after = installed(native)
    let result = try run(restore)
    precondition(result.purchaseConfirmed && restore.commands == [.upgrade])
    let sent = try PropertyListSerialization.propertyList(from: restore.metadata!, format: nil) as! [String: Any]
    let download = sent[StoreRecord.purchaseKey] as! [String: Any]
    let account = download["accountInfo"] as! [String: Any]
    precondition(account["AppleID"] as? String == "test@example.invalid" && account["DSPersonID"] as? Int == 785)
    precondition(account["PurchaserID"] == nil && download["purchaseDate"] != nil)
    precondition(sent["downloadURL"] == nil && sent["secret"] == nil && sent["softwareVersionExternalIdentifier"] as? Int == 54)
    let updated = TestDevice()
    updated.previous = installed(web, "41")
    updated.after = installed(web)
    let unlinked = try run(updated)
    precondition(!unlinked.purchaseConfirmed && updated.commands == [.upgrade])

    for condition in ["lookup", "downgrade", "identity", "race", "cancel", "write", "reject", "mismatch"] {
        let device = TestDevice()
        switch condition {
        case "lookup": device.failLookup = true
        case "downgrade": device.previous = installed(native, "43")
        case "identity": device.previous = installed(["itemId": 999])
        case "race": device.race = installed(web)
        case "write": device.failWrite = true
        case "reject": device.failSubmit = true
        case "mismatch": device.after = installed(native, "41")
        default: break
        }
        expectFailure { try run(device, cancelTransfer: condition == "cancel") }
        if ["lookup", "downgrade", "identity"].contains(condition) {
            precondition(device.opened == nil)
        } else {
            precondition(device.opened != nil && device.closed == 1 && device.removed == device.opened)
        }
        precondition(device.commands.count == (["reject", "mismatch"].contains(condition) ? 1 : 0))
    }
    print("Original IPA install, same-build repair, upgrade, cancellation and verification checks passed")
}
