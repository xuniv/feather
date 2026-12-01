import Foundation
import NimbleExtensions

enum InstallationMethod: Int, CaseIterable {
	case server, iDevice

	static let preferenceKey = "Feather.installationMethod"
	static var current: Self { Self(rawValue: UserDefaults.standard.integer(forKey: preferenceKey)) ?? .server }

	var title: String {
		switch self {
		case .server: .localized("Server")
		case .iDevice: "iDevice"
		}
	}

	var symbol: String {
		switch self {
		case .server: "server.rack"
		case .iDevice: "iphone"
		}
	}
}
