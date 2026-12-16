import XCTest
@testable import VeilCore

final class SlackLocationTests: XCTestCase {
    func testParsesTitles() {
        let cases: [(String, String?, String?)] = [
            ("finance-core (Channel) - Acme - Slack", "finance-core", "Acme"),
            ("* finance-core (Channel) - Acme - Slack", "finance-core", "Acme"),
            ("finance-core (Channel) - Acme - 3 new items - Slack", "finance-core", "Acme"),
            ("Riya Shah (DM) - Acme - Slack", "Riya Shah", "Acme"),
            ("Slack | finance-core | Acme", "finance-core", "Acme"),
            ("Slack", nil, nil),
            ("", nil, nil),
        ]
        for (title, channel, workspace) in cases {
            let loc = SlackLocation.parse(windowTitle: title)
            XCTAssertEqual(loc?.channel, channel, title)
            XCTAssertEqual(loc?.workspace, workspace, title)
        }
    }

    func testChannelConfigMatching() {
        let config = ChannelConfig(workspace: "Acme", channel: "#Finance-Core", keyID: "c43d99f8")
        XCTAssertEqual(config.channel, "finance-core")
        XCTAssertTrue(config.matches(SlackLocation(channel: "finance-core", workspace: "acme")))
        XCTAssertTrue(config.matches(SlackLocation(channel: "finance-core", workspace: nil)))
        XCTAssertFalse(config.matches(SlackLocation(channel: "finance-core", workspace: "Other")))
        XCTAssertFalse(config.matches(SlackLocation(channel: "general", workspace: "Acme")))
    }
}
