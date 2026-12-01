//
//  InstallationView.swift
//  Feather
//
//  Created by samara on 3.06.2025.
//

import SwiftUI
import NimbleViews

// MARK: - View
struct InstallationView: View {
	@AppStorage(InstallationMethod.preferenceKey) private var _installationMethod: InstallationMethod = .server
	@ObservedObject private var _deviceConnection = DeviceConnection.shared
	@State private var _showMethodChangedAlert = false
	
	// MARK: Body
	var body: some View {
		NBList(.localized("Installation")) {
			Section {
				Picker(.localized("Installation Method"), systemImage: "arrow.down.app", selection: Binding(
					get: { _installationMethod }, set: {
						guard _installationMethod != $0 else { return }
						_installationMethod = $0
						_showMethodChangedAlert = $0 == .iDevice
					}
				)) {
					ForEach(InstallationMethod.allCases, id: \.rawValue) { method in
						Text(method.title).tag(method)
					}
				}
				.disabled(_deviceConnection.isConnecting)
			} footer: {
				Text(.localized("Server uses an installation link. iDevice uses a loopback VPN and this device’s pairing file to install through AFC."))
			}
			
			if _installationMethod == .server {
				ServerView()
			} else {
				TunnelView()
			}
		}
		.alert(.localized("Advanced Installation Method"), isPresented: $_showMethodChangedAlert) {
			Button(.localized("Switch Back"), role: .destructive) {
				_installationMethod = .server
			}
			Button(.localized("OK"), role: .cancel) {}
		} message: {
			Text(.localized("idevice warning"))
		}


		.animation(.default, value: _installationMethod)
	}
}

