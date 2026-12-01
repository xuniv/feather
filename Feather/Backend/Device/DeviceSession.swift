import Darwin
import Foundation
import IDevice

/// A temporary connection for read-only probes and app enumeration.
/// It owns its handles independently of the installer and its heartbeat.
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
			var client: OpaquePointer?
			let error = switch session {
			case .rsd(let adapter, let handshake): afc_client_connect_rsd(adapter, handshake, &client)
			case .lockdown(let provider): afc_client_connect(provider, &client)
			}
			try _check(error, failure: .afcUnavailable)
			guard let client else { throw DeviceConnectionError.afcUnavailable }
			defer { afc_client_free(client) }
			var info = AfcDeviceInfo()
			try _check(afc_get_device_info(client, &info), failure: .afcUnavailable)
			afc_device_info_free(&info)
		}
	}

	static func installedApps(_ endpoint: Endpoint) throws -> [InstalledApp] {
		try _withConnection(endpoint) { session in
			var client: OpaquePointer?
			let error = switch session {
			case .rsd(let adapter, let handshake): installation_proxy_connect_rsd(adapter, handshake, &client)
			case .lockdown(let provider): installation_proxy_connect(provider, &client)
			}
			try _check(error, failure: .appListUnavailable)
			guard let client else { throw DeviceConnectionError.appListUnavailable }
			defer { installation_proxy_client_free(client) }
			return try _browse(client)
		}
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
			guard let entry = entries[index], let raw = _plist(entry), let app = InstalledApp(raw) else { continue }
			apps.append(app)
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
