import Combine
import IDeviceSwift
import Network
import NimbleExtensions
import UIKit

enum DeviceConnectionError: LocalizedError {
	case missingPairing, invalidPairing, wifiUnavailable, vpnAppUnavailable, vpnNotConnected
	case pairedConnectionUnavailable, afcUnavailable, appListUnavailable, timedOut, busy

	var errorDescription: String? {
		switch self {
		case .missingPairing: .localized("Import this device’s pairing file in Settings → Installation.")
		case .invalidPairing: .localized("The pairing file is invalid for this device. Import a fresh pairing file in Settings → Installation.")
		case .wifiUnavailable: .localized("The device connection is unavailable. Connect to Wi-Fi and try again.")
		case .vpnAppUnavailable: .localized("Install LocalDevVPN or connect a compatible loopback VPN and try again.")
		case .vpnNotConnected: .localized("Feather could not reach the device through LocalDevVPN. Check the VPN connection and try again.")
		case .pairedConnectionUnavailable: .localized("Feather reached the VPN, but could not start a paired device session. Check that the pairing file is for this device.")
		case .afcUnavailable: .localized("Feather could not access the device’s AFC file service. Check Wi-Fi and LocalDevVPN and try again.")
		case .appListUnavailable: .localized("Feather could not read the list of installed apps from this device.")
		case .timedOut: .localized("The device took too long to respond. Check Wi-Fi and LocalDevVPN and try again.")
		case .busy: .localized("Another device request is still running. Wait a moment and try again.")
		}
	}
}

@MainActor
final class DeviceConnection: ObservableObject {
	static let shared = DeviceConnection()
	static let vpnURL = URL(string: "localdevvpn://enable?scheme=feather")!

	@Published private(set) var isConnecting = false
	private let _wifi = NWPathMonitor(requiredInterfaceType: .wifi)
	private let _networkQueue = DispatchQueue(label: "Feather.DeviceRoute")
	private var _nativeCallInProgress = false

	private init() {
		_wifi.start(queue: _networkQueue)
	}

	func verifyInstallation() async throws {
		guard !isConnecting else { throw DeviceConnectionError.busy }
		isConnecting = true
		defer { isConnecting = false }
		let endpoint = try await _readyEndpoint(openVPN: true)
		do {
			try await _performDeviceCall { try DeviceSession.validateAFC(endpoint) }
		} catch let error as DeviceConnectionError {
			if (error == .afcUnavailable || error == .pairedConnectionUnavailable || error == .timedOut),
				_wifi.currentPath.status != .satisfied {
				throw DeviceConnectionError.wifiUnavailable
			}
			throw error
		}
		if !endpoint.usesRSD { HeartbeatManager.shared.start() }
	}

	func installedApps(openVPN: Bool) async throws -> [InstalledApp] {
		guard !isConnecting else { throw DeviceConnectionError.busy }
		isConnecting = true
		defer { isConnecting = false }
		let endpoint = try await _readyEndpoint(openVPN: openVPN)
		let apps = try await _performDeviceCall { try DeviceSession.installedApps(endpoint) }
		return apps.map { LocalAppMetadata.enrich($0) }
	}

	func installOriginal(_ item: OriginalIPAStore.Item,
		progress: @escaping @MainActor @Sendable (OriginalIPAInstall.Stage) -> Void) async throws -> OriginalIPAInstall.Outcome {
		guard !isConnecting, !_nativeCallInProgress else { throw DeviceConnectionError.busy }
		isConnecting = true
		defer { isConnecting = false }
		let endpoint = try await _readyEndpoint(openVPN: true)
		try Task.checkCancellation()
		let cancellation = Progress(totalUnitCount: 0)
		defer { cancellation.cancel() }
		return try await _performDeviceCall(timeout: .seconds(1800)) {
			try DeviceSession.installOriginal(endpoint, file: item.url, size: item.size, metadata: item.metadata,
				cancellation: cancellation) { stage in
					DispatchQueue.main.async { progress(stage) }
				}
		}
	}

	private func _readyEndpoint(openVPN: Bool) async throws -> DeviceSession.Endpoint {
		let heartbeat = HeartbeatManager.shared
		let endpoint = DeviceSession.Endpoint(host: heartbeat.ipAddress,
			port: heartbeat.isRsd ? heartbeat.port_rsd : heartbeat.port,
			pairingPath: HeartbeatManager.pairingFile(), usesRSD: heartbeat.isRsd)
		try DeviceSession.validatePairing(endpoint)
		if await _routeIsReachable(endpoint) { return endpoint }
		try Task.checkCancellation()

		guard openVPN else { throw _unreachableError() }
		guard UIApplication.shared.canOpenURL(Self.vpnURL), await UIApplication.shared.open(Self.vpnURL) else {
			throw _wifi.currentPath.status == .satisfied ? DeviceConnectionError.vpnAppUnavailable : .wifiUnavailable
		}

		// LocalDevVPN returns via the feather URL scheme after its connection attempt.
		// Count retries while Feather is active so a system VPN prompt can be completed.
		var attempts = 0
		while attempts < 8 {
			try await Task.sleep(for: .milliseconds(350))
			guard UIApplication.shared.applicationState == .active else { continue }
			if await _routeIsReachable(endpoint) { return endpoint }
			attempts += 1
		}
		throw _unreachableError()
	}

	private func _unreachableError() -> DeviceConnectionError {
		_wifi.currentPath.status == .satisfied ? .vpnNotConnected : .wifiUnavailable
	}

	private func _routeIsReachable(_ endpoint: DeviceSession.Endpoint) async -> Bool {
		guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { return false }
		let queue = _networkQueue
		return await withCheckedContinuation { continuation in
			queue.async {
				let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: .tcp)
				let timeout = DispatchWorkItem { connection.cancel() }
				connection.stateUpdateHandler = { state in
					guard !timeout.isCancelled else { return }
					let reachable: Bool
					switch state {
					case .ready: reachable = true
					case .failed, .cancelled: reachable = false
					default: return
					}
					connection.stateUpdateHandler = nil
					timeout.cancel()
					connection.cancel()
					continuation.resume(returning: reachable)
				}
				connection.start(queue: queue)
				queue.asyncAfter(deadline: .now() + 1.5, execute: timeout)
			}
		}
	}

	private func _performDeviceCall<T: Sendable>(timeout duration: Duration = .seconds(20), _ call: @escaping @Sendable () throws -> T) async throws -> T {
		guard !_nativeCallInProgress else { throw DeviceConnectionError.busy }
		_nativeCallInProgress = true
		let (results, result) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
		// Remote pairing can use more stack than a Swift concurrency worker.
		let thread = Thread {
			let value = Result(catching: call)
			DispatchQueue.main.async {
				self._nativeCallInProgress = false
				result.yield(value)
				result.finish()
			}
		}
		thread.stackSize = 4 * 1024 * 1024
		thread.qualityOfService = .userInitiated
		thread.start()
		let timeout = Task {
			try await Task.sleep(for: duration)
			result.yield(.failure(DeviceConnectionError.timedOut))
			result.finish()
		}
		defer { timeout.cancel() }
		for await value in results { return try value.get() }
		throw CancellationError()
	}
}
