import Foundation

/// Operations on one authenticated device session. There is intentionally no
/// uninstall or fallback to web installation in this workflow.
protocol OriginalIPADevice: AnyObject {
    func lookup(_ bundleID: String) throws -> InstalledApp?
    func open(_ path: String) throws
    func write(_ chunk: Data) throws
    func close() throws
    func removeStagedFile(_ path: String)
    func submit(_ command: OriginalIPAInstall.Command, path: String, bundleID: String, metadata: Data?,
                progress: @escaping (Int) -> Void) throws
}

enum OriginalIPAInstall {
    enum Command: Sendable { case install, upgrade }
    enum Stage: Equatable, Sendable {
        case connecting, checking, sending(Int), submitting(Command, Int), verifying
    }

    struct Outcome: Sendable {
        let command: Command
        let app: InstalledApp
        let purchaseConfirmed: Bool
    }

    enum Failure: LocalizedError {
        case lookup, conflict, downgrade, changed, staging, rejected, unconfirmed

        var errorDescription: String? {
            switch self {
            case .lookup:
                return NSLocalizedString("Could not verify the existing app. Check the device connection and make sure the app is not offloaded.", comment: "")
            case .conflict:
                return NSLocalizedString("The installed app and this IPA have different App Store IDs. Choose the original package for this app.", comment: "")
            case .downgrade:
                return NSLocalizedString("The IPA is older than the installed app or the versions cannot be compared. Choose the same or a newer version.", comment: "")
            case .changed:
                return NSLocalizedString("The installed app changed during transfer. Check its version before retrying.", comment: "")
            case .staging:
                return NSLocalizedString("Could not transfer the original IPA. Check free space and keep the device VPN connected.", comment: "")
            case .rejected:
                return NSLocalizedString("iOS did not confirm installation. Check the original license, device compatibility and installed version before retrying.", comment: "")
            case .unconfirmed:
                return NSLocalizedString("iOS accepted the request, but Feather could not confirm the installed build. Check the app before retrying.", comment: "")
            }
        }
    }

    static let chunkSize = 1024 * 1024

    static func run(url: URL, size: Int64, expected: OriginalIPAMetadata, device: OriginalIPADevice,
                    cancellation: Progress, report: @escaping (Stage) -> Void) throws -> Outcome {
        report(.checking)
        try check(cancellation)
        let package = try OriginalIPAMetadata.inspect(url)
        guard package.metadata == expected else { throw OriginalIPAMetadata.Failure() }
        let id = expected.identifier
        let before = try device.lookup(id)
        let command: Command
        if let before {
            guard before.id == id, let build = before.build else { throw Failure.lookup }
            if let installedID = before.store?.itemID, let itemID = expected.store?.itemID, installedID != itemID {
                throw Failure.conflict
            }
            let order = before.version.flatMap { AppVersionOrder.compare(expected.version, $0) }
            if order != .orderedDescending {
                guard (before.version == nil || order == .orderedSame),
                      let buildOrder = AppVersionOrder.compare(expected.build, build),
                      buildOrder != .orderedAscending else { throw Failure.downgrade }
            }
            // A same-build upgrade can restore the purchase record after an OTA install.
            command = .upgrade
        } else {
            command = .install
        }

        let path = "PublicStaging/Feather-\(UUID().uuidString).ipa"
        try check(cancellation)
        try device.open(path)
        defer { device.removeStagedFile(path) }
        do {
            try transfer(url, size: size, device: device, cancellation: cancellation, report: report)
        } catch {
            try? device.close()
            if error is CancellationError { throw error }
            throw Failure.staging
        }
        try device.close()
        try check(cancellation)
        let current = try device.lookup(id)
        guard current?.id == before?.id, current?.build == before?.build, current?.version == before?.version,
              current?.store == before?.store else { throw Failure.changed }

        // Once the system owns the installation, don't cancel, retry or switch transports.
        try check(cancellation)
        report(.submitting(command, 0))
        try device.submit(command, path: path, bundleID: id, metadata: package.override) { percent in
            report(.submitting(command, min(100, max(0, percent))))
        }
        report(.verifying)
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.45) }
            guard let result = try? device.lookup(id), result.id == id, result.build == expected.build,
                  result.version == nil || result.version == expected.version else { continue }
            let purchased = result.store?.hasStorePurchase == true && result.distribution == .appStore
                && (expected.store?.itemID == nil || result.store?.itemID == expected.store?.itemID)
                && (expected.store?.versionID == nil || result.store?.versionID == expected.store?.versionID)
            if !purchased && attempt < 2 && expected.store != nil { continue }
            return Outcome(command: command, app: result, purchaseConfirmed: purchased)
        }
        throw Failure.unconfirmed
    }

    private static func check(_ cancellation: Progress) throws {
        if cancellation.isCancelled { throw CancellationError() }
    }

    private static func transfer(_ url: URL, size: Int64, device: OriginalIPADevice,
                                 cancellation: Progress, report: (Stage) -> Void) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard size > 0, try input.seekToEnd() == UInt64(size) else { throw Failure.staging }
        try input.seek(toOffset: 0)
        var sent: Int64 = 0
        var last = 0
        report(.sending(0))
        while sent < size {
            try check(cancellation)
            let request = min(chunkSize, Int(size - sent))
            guard let data = try input.read(upToCount: request), !data.isEmpty else { throw Failure.staging }
            try device.write(data)
            sent += Int64(data.count)
            let percent = Int(sent * 100 / size)
            if percent != last {
                report(.sending(percent))
                last = percent
            }
        }
        guard try input.read(upToCount: 1)?.isEmpty != false else { throw Failure.staging }
    }
}
