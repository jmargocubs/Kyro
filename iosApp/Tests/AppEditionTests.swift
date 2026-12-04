import XCTest
@testable import Silo

final class AppEditionTests: XCTestCase {
    /// Existing installs depend on these exact names; a change signs people out.
    func testStableKeepsItsIdentity() {
        XCTAssertEqual(AppEdition.named(nil), .stable)
        XCTAssertEqual(AppEdition.named("stable"), .stable)
        XCTAssertEqual(AppEdition.named("$(KYRO_TV_EDITION)"), .stable)
        XCTAssertEqual(AppEdition.stable.appGroup, "group.com.cubbiestream.kyro")
        XCTAssertEqual(AppEdition.stable.keychainService, "com.cubbiestream.kyro")
        XCTAssertEqual(AppEdition.stable.keychainGroup, "com.cubbiestream.kyro.shared")
        XCTAssertEqual(AppEdition.stable.urlScheme, "kyro")
        XCTAssertTrue(AppEdition.stable.inheritsLegacyData)
    }

    func testMarqueeSharesNothingWithStable() {
        let marquee = AppEdition.named("marquee-tv"), stable = AppEdition.stable
        XCTAssertNotEqual(marquee.appGroup, stable.appGroup)
        XCTAssertNotEqual(marquee.keychainService, stable.keychainService)
        XCTAssertNotEqual(marquee.keychainGroup, stable.keychainGroup)
        XCTAssertNotEqual(marquee.urlScheme, stable.urlScheme)
        XCTAssertFalse(marquee.keychainGroup.hasSuffix("." + stable.keychainGroup))
        XCTAssertFalse(marquee.inheritsLegacyData)
    }
}
