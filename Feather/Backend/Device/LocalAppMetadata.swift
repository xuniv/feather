import Foundation
import ObjectiveC

/// Installation Proxy may omit distribution flags. Read the optional local
/// LaunchServices fields for the same installed bundle when iOS exposes them.
enum LocalAppMetadata {
	static func enrich(_ app: InstalledApp) -> InstalledApp {
		let selector = NSSelectorFromString("applicationProxyForIdentifier:")
		guard let proxyClass = NSClassFromString("LSApplicationProxy"),
			let method = class_getClassMethod(proxyClass, selector) else { return app }
		typealias Lookup = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
		let lookup = unsafeBitCast(method_getImplementation(method), to: Lookup.self)
		guard let proxy = lookup(proxyClass as AnyObject, selector, app.id as NSString)?.takeUnretainedValue() as? NSObject,
			_string(proxy, "bundleIdentifier") == app.id,
			_bool(proxy, "isInstalled") != false, _bool(proxy, "isPlaceholder") != true else { return app }

		var enriched = app
		enriched.evidence.isBeta = app.evidence.isBeta || _bool(proxy, "isBetaApp") == true
		enriched.evidence.isStoreVendable = app.evidence.isStoreVendable || _bool(proxy, "isAppStoreVendable") == true
		enriched.evidence.isDeveloper = app.evidence.isDeveloper || _bool(proxy, "isAdHocCodeSigned") == true
		enriched.evidence.source = _string(proxy, "sourceAppIdentifier") ?? app.evidence.source
		enriched.teamID = app.teamID ?? _string(proxy, "teamID")
		enriched.signer = app.signer ?? _string(proxy, "signerIdentity")
		return enriched
	}

	private static func _string(_ proxy: NSObject, _ key: String) -> String? {
		let selector = NSSelectorFromString(key)
		guard proxy.responds(to: selector),
			let value = proxy.perform(selector)?.takeUnretainedValue() as? String, !value.isEmpty else { return nil }
		return value
	}

	private static func _bool(_ proxy: NSObject, _ key: String) -> Bool? {
		let selector = NSSelectorFromString(key)
		guard let method = class_getInstanceMethod(type(of: proxy), selector) else { return nil }
		let encoding = method_copyReturnType(method)
		defer { free(encoding) }
		let implementation = method_getImplementation(method)
		switch String(cString: encoding) {
		case "B":
			typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
			return unsafeBitCast(implementation, to: Getter.self)(proxy, selector)
		case "c":
			typealias Getter = @convention(c) (AnyObject, Selector) -> Int8
			return unsafeBitCast(implementation, to: Getter.self)(proxy, selector) != 0
		default:
			return nil
		}
	}
}
