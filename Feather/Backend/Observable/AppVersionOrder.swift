import Foundation

enum AppVersionOrder {
	static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult? {
		if lhs == rhs { return .orderedSame }
		guard let left = Version(lhs), let right = Version(rhs) else { return nil }
		for index in 0..<max(left.release.count, right.release.count) {
			let a = index < left.release.count ? left.release[index] : 0
			let b = index < right.release.count ? right.release[index] : 0
			if a != b { return a < b ? .orderedAscending : .orderedDescending }
		}
		if left.prerelease.isEmpty != right.prerelease.isEmpty {
			return left.prerelease.isEmpty ? .orderedDescending : .orderedAscending
		}
		for (a, b) in zip(left.prerelease, right.prerelease) where a != b {
			switch (UInt64(a), UInt64(b)) {
			case let (first?, second?):
				if first != second { return first < second ? .orderedAscending : .orderedDescending }
			case (_?, nil): return .orderedAscending
			case (nil, _?): return .orderedDescending
			case (nil, nil): return a < b ? .orderedAscending : .orderedDescending
			}
		}
		if left.prerelease.count == right.prerelease.count { return .orderedSame }
		return left.prerelease.count < right.prerelease.count ? .orderedAscending : .orderedDescending
	}

	private struct Version {
		let release: [UInt64]
		let prerelease: [Substring]

		init?(_ raw: String) {
			let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
			let unprefixed = value.first == "v" || value.first == "V" ? value.dropFirst() : value[...]
			let core = unprefixed.prefix { $0 != "+" }
			let parts = core.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
			guard let first = parts.first else { return nil }
			let numbers = first.split(separator: ".", omittingEmptySubsequences: false)
			let release = numbers.compactMap { UInt64($0) }
			guard !release.isEmpty, release.count == numbers.count else { return nil }
			let prerelease = parts.dropFirst().first?.split(separator: ".", omittingEmptySubsequences: false) ?? []
			guard prerelease.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy {
				(48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
			} }) else { return nil }
			self.release = release
			self.prerelease = prerelease
		}
	}
}
