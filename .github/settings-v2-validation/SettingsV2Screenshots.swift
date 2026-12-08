import XCTest

final class SettingsV2Screenshots: XCTestCase {
    @MainActor func testLightAppearance() async throws { try await verify(theme: "light") }
    @MainActor func testDarkAppearance() async throws { try await verify(theme: "dark") }

    @MainActor private func verify(theme: String) async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        let hub = try XCTUnwrap(environment["PERSONA_MOCK_HUB"])
        let before = environment["PERSONA_SETTINGS_V2_EDITION"] == "before"
        let appearanceURL = try XCTUnwrap(URL(string: "\(hub)/mock/settings-v2-appearance?theme=\(theme)"))
        let (_, appearanceResponse) = try await URLSession.shared.data(from: appearanceURL)
        XCTAssertEqual((appearanceResponse as? HTTPURLResponse)?.statusCode, 200)
        let app = XCUIApplication()
        let encodedHub = try XCTUnwrap(hub.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        app.launchArguments = [
            "-pairURL", "persona://pair?url=\(encodedHub)&token=mock",
            "-tab", "settings", "-dev.openChat", "",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ui.scheme", "system"
        ]
        app.launchPinned()
        defer { app.terminate() }

        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }

        func screenshot(_ name: String) async throws {
            let url = try XCTUnwrap(URL(string: "\(hub)/mock/settings-v2-image?name=\(theme)-\(name)"))
            let (_, response) = try await URLSession.shared.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        }

        let home = element("settings-v2-list")
        XCTAssertTrue(home.waitForExistence(timeout: 35))
        if before {
            XCTAssertFalse(element("settings-v2-quota").exists)
        } else {
            XCTAssertTrue(element("settings-v2-quota").waitForExistence(timeout: 15))
        }
        try await screenshot("home")

        let pages = [
            ("models", before ? "settings-v2-category-list-models" : "model-config-advanced"),
            ("appearance", before ? "settings-v2-category-list-appearance" : "settings-color"),
            ("agents", before ? "settings-v2-category-list-agents" : "settings-agent-claude")
        ]
        for (category, destination) in pages {
            let row = element("settings-v2-category-" + category)
            for _ in 0..<7 where !row.isHittable { home.swipeUp() }
            XCTAssertTrue(row.isHittable, "Missing \(category) in Settings v2")
            row.tap()
            let page = element(destination)
            if !before && category == "models" {
                XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 15))
                XCTAssertFalse(element("settings-v2-category-list-models").exists)
                XCTAssertTrue(element("model-effective-overview").waitForExistence(timeout: 15) || page.exists)
            } else {
                XCTAssertTrue(page.waitForExistence(timeout: 15), "Missing \(destination)")
            }
            if !before && category == "agents" {
                XCTAssertTrue(element("settings-repositories").exists)
                XCTAssertTrue(element("settings-agent-codex").exists)
                XCTAssertTrue(element("settings-agent-agy").exists)
                XCTAssertFalse(element("settings-v2-category-list-agents").exists)
            }
            try await screenshot(category)
            let back = app.navigationBars.buttons["BackButton"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 10))
            back.tap()
            XCTAssertTrue(home.waitForExistence(timeout: 10))
        }

        if !before {
            for _ in 0..<7 where !element("settings-v2-quota").isHittable { home.swipeDown() }
            element("settings-v2-quota").tap()
            XCTAssertTrue(app.navigationBars["Quota"].waitForExistence(timeout: 15))
        }
    }
}
