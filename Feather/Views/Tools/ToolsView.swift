import SwiftUI
import NimbleViews

struct ToolsView: View {
	@StateObject private var _installedApps = InstalledAppsStore()

	var body: some View {
		NBNavigationView(.localized("Tools")) {
			Form {
				Section {
					NavigationLink {
						OriginalIPAView(onInstalled: _installedApps.invalidate)
					} label: {
						Label(.localized("Install Original IPA"), systemImage: "shippingbox")
					}
				}
				Section {
					NavigationLink {
						InstalledAppsView(store: _installedApps, showAppStore: false)
					} label: {
						Label(.localized("Sideloaded Apps"), systemImage: "arrow.down.app")
					}
					NavigationLink {
						InstalledAppsView(store: _installedApps, showAppStore: true)
					} label: {
						Label(.localized("App Store Apps"), systemImage: "appstore")
					}
				} footer: {
					Text(.localized("Feather uses iDevice to read the apps installed on this device."))
				}
			}
		}
	}
}
