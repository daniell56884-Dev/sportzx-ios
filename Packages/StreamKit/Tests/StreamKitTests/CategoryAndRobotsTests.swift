import XCTest
@testable import StreamKit

final class CategoryAndRobotsTests: XCTestCase {
    func testCombinedCategoriesAreSplit() {
        XCTAssertEqual(Normalizer.categories("Outdoor; Sports;Sports"), ["Outdoor", "Sports"])
        XCTAssertEqual(Normalizer.categories("Undefined"), [])
        XCTAssertEqual(Normalizer.categories(nil), [])
    }

    func testRobotsAgentsSharingAGroup() {
        let rules = RobotsRules(parsing: "User-agent: *\nUser-agent: OtherBot\nDisallow: /private")
        XCTAssertFalse(rules.allows(path: "/private/a", agent: "StreamKit"))
        XCTAssertTrue(rules.allows(path: "/live", agent: "StreamKit"))
    }

    func testRobotsLongestRuleWins() {
        let rules = RobotsRules(parsing: "User-agent: *\nDisallow: /tv\nAllow: /tv/public\n\nUser-agent: OtherBot\nDisallow: /")
        XCTAssertFalse(rules.allows(path: "/tv/a", agent: "StreamKit"))
        XCTAssertTrue(rules.allows(path: "/tv/public/a", agent: "StreamKit"))
        XCTAssertTrue(rules.allows(path: "", agent: "StreamKit"))
    }
}
