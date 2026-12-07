import Foundation

/// Opaque-box E2E support namespace (M_E2E_1 scaffold; expanded in M_E2E_2).
public enum E2ETestSupportInfo {
    public static let suiteName = "ERideKitE2ETests"

    /// Resolves a canonical fixture URL bundled under `Sources/E2ETestSupport/Fixtures/`.
    public static func fixtureURL(named filename: String) -> URL? {
        Bundle.module.url(forResource: filename, withExtension: nil, subdirectory: "Fixtures")
    }
}
