import Darwin
import Foundation
import IDevice

/// A temporary paired connection. Its handles stay on one worker and are
/// independent of the signing library’s installer and heartbeat.
struct DeviceSession {
	struct Endpoint: Sendable {
		let host: String
		let port: UInt16
		let pairingPath: String
		let usesRSD: Bool
	}

	static func validatePairing(_ endpoint: Endpoint) throws {
		let pairing = try _readPairing(endpoint)
		if endpoint.usesRSD { rp_pairing_file_free(pairing) }
		else { idevice_pairing_file_free(pairing) }
	}

	static func validateAFC(_ endpoint: Endpoint) throws {
		try _withConnection(endpoint) { session in
			let client = try _afc(session)
			defer { afc_client_free(client) }
			var info = AfcDeviceInfo()
			try _check(afc_get_device_info(client, &info), failure: .afcUnavailable)
			afc_device_info_free(&info)
		}
	}

	private static func _afc(_ session: Connection) throws -> OpaquePointer {
		var client: OpaquePointer?
		let error = switch session {
		case .rsd(let adapter, let handshake): afc_client_connect_rsd(adapter, handshake, &client)
		case .lockdown(let provider): afc_client_connect(provider, &client)
		}
		try _check(error, failure: .afcUnavailable)
		guard let client else { throw DeviceConnectionError.afcUnavailable }
		return client
	}

	static func installedApps(_ endpoint: Endpoint) throws -> [InstalledApp] {
		try _withConnection(endpoint) { session in
			let client = try _proxy(session)
			defer { installation_proxy_client_free(client) }
			return try _browse(client)
		}
	}

	private static func _proxy(_ session: Connection) throws -> OpaquePointer {
		var client: OpaquePointer?
		let error = switch session {
		case .rsd(let adapter, let handshake): installation_proxy_connect_rsd(adapter, handshake, &client)
		case .lockdown(let provider): installation_proxy_connect(provider, &client)
		}
		try _check(error, failure: .appListUnavailable)
		guard let client else { throw DeviceConnectionError.appListUnavailable }
		return client
	}

	private enum Connection {
		case lockdown(OpaquePointer)
		case rsd(OpaquePointer, OpaquePointer)
	}

	private static func _withConnection<T>(_ endpoint: Endpoint, _ body: (Connection) throws -> T) throws -> T {
		var address = sockaddr_in()
		address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
		address.sin_family = sa_family_t(AF_INET)
		address.sin_port = endpoint.port.bigEndian
		guard inet_pton(AF_INET, endpoint.host, &address.sin_addr) == 1 else { throw DeviceConnectionError.vpnNotConnected }
		let pairing = try _readPairing(endpoint)
		return try withUnsafePointer(to: &address) { pointer in
			try pointer.withMemoryRebound(to: idevice_sockaddr.self, capacity: 1) { socketAddress in
				if endpoint.usesRSD {
					defer { rp_pairing_file_free(pairing) }
					var adapter: OpaquePointer?
					var handshake: OpaquePointer?
					let status = tunnel_create_rppairing(socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size),
						"Feather", pairing, nil, nil, &adapter, &handshake)
					try _check(status, failure: .pairedConnectionUnavailable)
					guard let adapter, let handshake else { throw DeviceConnectionError.pairedConnectionUnavailable }
					defer {
						rsd_handshake_free(handshake)
						adapter_free(adapter)
					}
					return try body(.rsd(adapter, handshake))
				}

				var provider: OpaquePointer?
				if let status = idevice_tcp_provider_new(socketAddress, pairing, "Feather", &provider) {
					idevice_pairing_file_free(pairing)
					try _check(status, failure: .pairedConnectionUnavailable)
				}
				guard let provider else { throw DeviceConnectionError.pairedConnectionUnavailable }
				defer { idevice_provider_free(provider) }
				return try body(.lockdown(provider))
			}
		}
	}

	private static func _readPairing(_ endpoint: Endpoint) throws -> OpaquePointer {
		guard FileManager.default.fileExists(atPath: endpoint.pairingPath) else { throw DeviceConnectionError.missingPairing }
		var pairing: OpaquePointer?
		let status = endpoint.usesRSD ? rp_pairing_file_read(endpoint.pairingPath, &pairing)
			: idevice_pairing_file_read(endpoint.pairingPath, &pairing)
		try _check(status, failure: .invalidPairing)
		guard let pairing else { throw DeviceConnectionError.invalidPairing }
		return pairing
	}

	private static func _browse(_ client: OpaquePointer) throws -> [InstalledApp] {
		let options = plist_new_dict()
		defer { plist_free(options) }
		plist_dict_set_item(options, "ApplicationType", plist_new_string("User"))
		let attributes = plist_new_array()
		for key in InstalledApp.attributes { plist_array_append_item(attributes, plist_new_string(key)) }
		plist_dict_set_item(options, "ReturnAttributes", attributes)

		var entries: UnsafeMutablePointer<plist_t?>?
		var count = 0
		try _check(installation_proxy_browse(client, options, &entries, &count), failure: .appListUnavailable)
		guard let entries, count > 0 else { return [] }
		defer {
			idevice_plist_array_free(entries, UInt(count))
			idevice_outer_slice_free(UnsafeMutableRawPointer(entries), UInt(count))
		}
		var apps: [InstalledApp] = []
		for index in 0..<count {
			autoreleasepool {
				if let entry = entries[index], let raw = _plist(entry), let app = InstalledApp(raw) {
					apps.append(app)
				}
			}
		}
		if apps.isEmpty { throw DeviceConnectionError.appListUnavailable }
		return apps
	}

	private static func _plist(_ node: plist_t) -> [String: Any]? {
		var xml: UnsafeMutablePointer<CChar>?
		var length: UInt32 = 0
		guard plist_to_xml(node, &xml, &length) == PLIST_ERR_SUCCESS, let xml, length > 0 else { return nil }
		defer { plist_mem_free(xml) }
		let data = Data(bytes: xml, count: Int(length))
		return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
	}

	private static func _check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, failure: DeviceConnectionError) throws {
		guard let error else { return }
		defer { idevice_error_free(error) }
		let diagnostic = error.pointee.message.map { String(cString: $0).lowercased() } ?? ""
		if diagnostic.contains("invalidhostid") || diagnostic.contains("invalid host id") {
			throw DeviceConnectionError.invalidPairing
		}
		throw failure
	}
}

extension DeviceSession {
	static func installOriginal(_ endpoint: Endpoint, file: URL, size: Int64, metadata: OriginalIPAMetadata,
		cancellation: Progress, report: @escaping (OriginalIPAInstall.Stage) -> Void) throws -> OriginalIPAInstall.Outcome {
		try _withConnection(endpoint) { session in
			let client = try _afc(session)
			defer { afc_client_free(client) }
			let device = PackageDevice(session: session, afc: client)
			return try OriginalIPAInstall.run(url: file, size: size, expected: metadata, device: device,
				cancellation: cancellation, report: report)
		}
	}

	private final class PackageDevice: OriginalIPADevice {
		let session: Connection
		let afc: OpaquePointer
		private var file: OpaquePointer?

		init(session: Connection, afc: OpaquePointer) {
			self.session = session
			self.afc = afc
		}

		func lookup(_ bundleID: String) throws -> InstalledApp? {
			let client = try _proxy(session)
			defer { installation_proxy_client_free(client) }
			var results: UnsafeMutableRawPointer?
			var count = 0
			let error = bundleID.withCString { identifier in
				var filter: UnsafePointer<CChar>? = identifier
				return installation_proxy_get_apps(client, "Any", &filter, 1, &results, &count)
			}
			try check(error, .lookup)
			guard count > 0 else { return nil }
			guard let results else { throw OriginalIPAInstall.Failure.lookup }
			let nodes = results.assumingMemoryBound(to: plist_t?.self)
			defer {
				idevice_plist_array_free(nodes, UInt(count))
				idevice_outer_slice_free(results, UInt(count))
			}
			// An unreadable, offloaded or system app must never become a fresh Install.
			guard count == 1, let entry = nodes.pointee, let raw = _plist(entry),
				let app = InstalledApp(raw), app.id == bundleID, app.build != nil else {
				throw OriginalIPAInstall.Failure.lookup
			}
			return app
		}

		func open(_ path: String) throws {
			var info = AfcFileInfo()
			if let error = afc_get_file_info(afc, "PublicStaging", &info) {
				idevice_error_free(error)
				try check(afc_make_directory(afc, "PublicStaging"), .staging)
			} else {
				defer { afc_file_info_free(&info) }
				guard let kind = info.st_ifmt, String(cString: kind) == "S_IFDIR" else {
					throw OriginalIPAInstall.Failure.staging
				}
			}
			try check(afc_file_open(afc, path, AfcWrOnly, &file), .staging)
			guard file != nil else { throw OriginalIPAInstall.Failure.staging }
		}

		func write(_ chunk: Data) throws {
			try chunk.withUnsafeBytes { buffer in
				try check(afc_file_write(file, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count), .staging)
			}
		}

		func close() throws {
			guard let file else { throw OriginalIPAInstall.Failure.staging }
			self.file = nil // The native close consumes the descriptor even on failure.
			try check(afc_file_close(file), .staging)
		}

		func removeStagedFile(_ path: String) {
			if let error = afc_remove_path(afc, path) { idevice_error_free(error) }
		}

		func submit(_ command: OriginalIPAInstall.Command, path: String, bundleID: String, metadata: Data?,
					progress: @escaping (Int) -> Void) throws {
			let client = try _proxy(session)
			defer { installation_proxy_client_free(client) }
			guard let options = plist_new_dict() else { throw OriginalIPAInstall.Failure.rejected }
			defer { plist_free(options) }
			plist_dict_set_item(options, "CFBundleIdentifier", plist_new_string(bundleID))
			if let metadata {
				let record = metadata.withUnsafeBytes { buffer in
					plist_new_data(buffer.bindMemory(to: CChar.self).baseAddress, UInt64(buffer.count))
				}
				guard let record else { throw OriginalIPAInstall.Failure.rejected }
				plist_dict_set_item(options, "iTunesMetadata", record)
			}
			// Both C APIs wait for the final status before returning.
			let observer = Unmanaged.passRetained(Observer(progress))
			defer { observer.release() }
			let callback: @convention(c) (UInt64, UnsafeMutableRawPointer?) -> Void = { percent, context in
				guard let context else { return }
				Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue().report(Int(min(100, percent)))
			}
			let error = switch command {
			case .install: installation_proxy_install_with_callback(client, path, options, callback, observer.toOpaque())
			case .upgrade: installation_proxy_upgrade_with_callback(client, path, options, callback, observer.toOpaque())
			}
			try check(error, .rejected)
		}

		private final class Observer {
			let report: (Int) -> Void
			init(_ report: @escaping (Int) -> Void) { self.report = report }
		}

		private func check(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ failure: OriginalIPAInstall.Failure) throws {
			guard let error else { return }
			idevice_error_free(error) // Native messages can contain private device and purchase data.
			throw failure
		}
	}
}
