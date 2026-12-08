import XCTest

final class SettingsCapture: XCTestCase {
    private enum CaptureProblem: Error {
        case settings, row(String), screen(String), serverResponse
    }

    @MainActor func testLight() async throws { try await capture(theme: "light") }
    @MainActor func testDark() async throws { try await capture(theme: "dark") }

    @MainActor private func capture(theme: String) async throws {
        let hub = "http://127.0.0.1:18772"
        let after = ProcessInfo.processInfo.environment["PERSONA_SETTINGS_V2_EDITION"] == "after"
        try await command("\(hub)/mock/settings-v2-appearance?theme=\(theme)")
        let app = XCUIApplication(bundleIdentifier: "org.example.persona.settingsci")
        let encoded = try XCTUnwrap(hub.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        app.launchArguments = [
            "-pairURL", "persona://pair?url=\(encoded)&token=mock", "-tab", "settings", "-dev.openChat", "",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-ui.scheme", "system",
            "-ui.style", "glass", "-ui.screenshotBanner", "NO", "-app.navigation", "separate",
        ]
        app.launch()
        defer { app.terminate() }

        let home = app.collectionViews["settings-v2-list"].firstMatch
        guard home.waitForExistence(timeout: 40) else {
            XCTFail("Settings v2 home did not open")
            throw CaptureProblem.settings
        }
        if after {
            let card = app.descendants(matching: .any).matching(identifier: "settings-v2-quota").firstMatch
            guard card.waitForExistence(timeout: 20) else {
                XCTFail("Quota summary did not appear with the fixture")
                throw CaptureProblem.screen("quota")
            }
            try await screenshot("home", in: app, hub: hub, theme: theme)
        }

        let pages = after ? ["models", "appearance", "agents"] : ["appearance", "agents"]
        for page in pages {
            let target = app.buttons["settings-v2-category-\(page)"].firstMatch
            let top = app.buttons["settings-v2-category-\(after ? "models" : "general")"].firstMatch
            if !target.isHittable {
                for _ in 0..<4 {
                    if top.isHittable { break }
                    home.swipeDown()
                }
                for _ in 0..<7 {
                    if target.isHittable { break }
                    home.swipeUp()
                }
            }
            guard target.isHittable else {
                XCTFail("The \(page) category button was not available")
                throw CaptureProblem.row(page)
            }
            target.tap()
            let expected = after ? [
                "models": "model-effective-overview", "appearance": "settings-color", "agents": "settings-agent-claude",
            ][page] : "settings-v2-category-list-\(page)"
            let identifiers = after && page == "models"
                ? ["model-effective-overview", "model-config-advanced"]
                : [try XCTUnwrap(expected)]
            let destination = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier IN %@", identifiers)).firstMatch
            guard destination.waitForExistence(timeout: 25) else {
                XCTFail("Tapping \(page) did not open its expected destination")
                throw CaptureProblem.screen(page)
            }
            if after && page == "models" {
                XCTAssertTrue(app.navigationBars["Models"].exists)
                XCTAssertFalse(app.descendants(matching: .any)["settings-v2-category-list-models"].exists)
            }
            try await screenshot(page, in: app, hub: hub, theme: theme)
            let back = app.navigationBars.buttons["BackButton"].firstMatch
            guard back.waitForExistence(timeout: 10) else {
                XCTFail("The \(page) destination had no Back button")
                throw CaptureProblem.screen(page)
            }
            back.tap()
            guard home.waitForExistence(timeout: 15) else {
                XCTFail("Back from \(page) did not return to Settings v2")
                throw CaptureProblem.settings
            }
        }

        if after {
            let card = app.descendants(matching: .any)["settings-v2-quota"].firstMatch
            for _ in 0..<5 {
                if card.isHittable { break }
                home.swipeDown()
            }
            guard card.isHittable else {
                XCTFail("Quota summary was not reachable from Settings")
                throw CaptureProblem.row("quota")
            }
            card.tap()
            guard app.navigationBars["Quota"].waitForExistence(timeout: 15) else {
                XCTFail("The quota summary did not open its detail page")
                throw CaptureProblem.screen("quota")
            }
        }
    }

    @MainActor private func screenshot(_ page: String, in app: XCUIApplication, hub: String, theme: String) async throws {
        guard app.state == .runningForeground else {
            XCTFail("Persona must be in the foreground for the \(page) capture")
            throw CaptureProblem.screen(page)
        }
        try await command("\(hub)/mock/settings-v2-image?name=\(theme)-\(page)")
    }

    private func command(_ value: String) async throws {
        let url = try XCTUnwrap(URL(string: value))
        let request = URLRequest(url: url, timeoutInterval: 35)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            XCTFail("The simulator did not accept the capture command")
            throw CaptureProblem.serverResponse
        }
    }
}
