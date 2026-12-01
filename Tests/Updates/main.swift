import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
	guard condition() else { fatalError(message) }
}

expect(AppVersionOrder.compare("2.9.10", "2.9.9") == .orderedDescending, "Version components must be numeric")
expect(AppVersionOrder.compare("v1.2", "1.2.0") == .orderedSame, "Padding and a version prefix must not trigger an update")
expect(AppVersionOrder.compare("2.9.0-10", "2.9.0-9") == .orderedDescending, "Numeric fork revisions must sort correctly")
expect(AppVersionOrder.compare("1.0.0-rc.9", "1.0.0") == .orderedAscending, "A prerelease must not replace its stable release")
expect(AppVersionOrder.compare("1.0.0+123", "1.0.0+122") == .orderedSame, "SemVer metadata does not order versions")
expect(AppVersionOrder.compare("1.0.0-rc.11", "1.0.0-rc.9") == .orderedDescending, "Prerelease numbers must be compared numerically")
expect(AppVersionOrder.compare("nightly-6", "1.1") == nil, "Unknown version formats require review")

let base: [String: Any] = [
	"ApplicationType": "User", "CFBundleIdentifier": "com.example.app", "CFBundleDisplayName": "Example",
	"CFBundleShortVersionString": "1.0", "CFBundleVersion": "10",
]

func app(_ extra: [String: Any] = [:]) -> InstalledApp {
	InstalledApp(base.merging(extra) { _, new in new })!
}

let unverified = app(["Entitlements": ["beta-reports-active": true]])
expect(unverified.distribution == .unknown, "A beta reporting entitlement alone is not a TestFlight marker")
expect(unverified.id == "com.example.app" && unverified.name == "Example" && unverified.version == "1.0" && unverified.build == "10", "Keep the installed version and build")
expect(app(["IsAppStoreVendable": true, "IsBetaApp": true]).distribution == .testFlight, "Beta takes priority over App Store metadata")
expect(app(["SourceAppIdentifier": "com.apple.TestFlight"]).distribution == .testFlight, "Recognize the TestFlight source")
expect(app(["SourceAppIdentifier": "com.apple.AppStore"]).distribution == .appStore, "Recognize App Store distribution")
expect(app(["IsAppStoreVendable": false]).distribution == .unknown, "A false store flag is not evidence of sideloading")
let developer = app(["SignerIdentity": "Apple Distribution: Example", "Entitlements": ["com.apple.developer.team-identifier": "EXAMPLETEAM"]])
expect(developer.distribution == .developer && developer.teamID == "EXAMPLETEAM", "Report positive developer evidence and the signing team")
expect(app(["TeamIdentifier": "EXAMPLETEAM"]).distribution == .unknown, "A team ID does not imply sideloading")
expect(InstalledApp(base.merging(["IsPlaceholder": true]) { _, new in new }) == nil, "Exclude app placeholders")
expect(InstalledApp(base.merging(["ApplicationType": "System"]) { _, new in new }) == nil, "Exclude system apps")
expect(InstalledApp(["CFBundleDisplayName": "No ID"]) == nil, "Require an installed bundle identifier")

print("Update version and installed app metadata tests passed.")
