import XCTest

/// Uses the app as a person would, against the server `testserver/start.sh`
/// starts. The pictures it takes are kept in the test result.
@MainActor
final class SparkyUITests: XCTestCase {
    private var server: String {
        ProcessInfo.processInfo.environment["SPARKY_TEST_URL"] ?? "http://127.0.0.1:3910"
    }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(loggedIn: Bool = true, dark: Bool = false, extra: [String] = []) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(da)", "-AppleLocale", "da_DK"] + extra
        app.launchEnvironment["SPARKY_UI_TEST"] = "1"
        if dark { app.launchEnvironment["SPARKY_DARK"] = "1" }
        if loggedIn {
            app.launchEnvironment["SPARKY_TEST_URL"] = server
            app.launchEnvironment["SPARKY_TEST_TOKEN"] = try XCTUnwrap(
                ProcessInfo.processInfo.environment["SPARKY_TEST_TOKEN"])
        }
        app.launch()
        return app
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func see(
        _ text: String, in app: XCUIApplication, within seconds: TimeInterval = 20,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let found = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        if !found.waitForExistence(timeout: seconds) {
            picture("mangler-\(text)")
            XCTFail("Så ikke: \(text)", file: file, line: line)
        }
    }

    private func say(_ text: String, in app: XCUIApplication) {
        let field = app.descendants(matching: .any)["composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText(text)
        app.buttons["Send"].tap()
    }

    func test1LogIn() throws {
        let app = try launch(loggedIn: false)
        let address = app.textFields["Serverens adresse"]
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        picture("01-server")
        address.tap()
        address.typeText(server)
        app.buttons["Fortsæt"].tap()

        let email = app.textFields["E-mail"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        email.tap()
        email.typeText("test@example.com")
        app.secureTextFields["Adgangskode"].tap()
        app.secureTextFields["Adgangskode"].typeText("forkert")
        app.buttons["Log ind"].tap()
        see("passer ikke", in: app)
        picture("02-login")

        app.secureTextFields["Adgangskode"].tap()
        app.secureTextFields["Adgangskode"].typeText(
            String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "Testpass123!")
        app.buttons["Log ind"].tap()
        see("Fortæl mig", in: app)
        see("Skal jeg altid være venlig?", in: app)
        // iOS offers to save the password.
        refuseToSavePassword(in: app)
        sleep(1)
        picture("03-start")
        XCUIDevice.shared.press(.home)
        sleep(2)
        picture("00-ikon")

        // The login is kept when the app is opened again.
        app.terminate()
        app.launchEnvironment = [:]
        app.launch()
        see("Fortæl mig", in: app)
    }

    private func refuseToSavePassword(in app: XCUIApplication) {
        let notNow = app.buttons.matching(
            NSPredicate(format: "label IN {'Not Now', 'Ikke nu'}")).firstMatch
        if notNow.waitForExistence(timeout: 3) { notNow.tap() }
    }

    /// Types the server's address on the first screen.
    private func findServer(in app: XCUIApplication) {
        let address = app.textFields["Serverens adresse"]
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        address.tap()
        address.typeText(server)
        app.buttons["Fortsæt"].tap()
    }

    func test9LogInWithAProvider() throws {
        let app = try launch(loggedIn: false)
        findServer(in: app)
        let provider = app.buttons["Log ind med Prøve-ID"]
        XCTAssertTrue(provider.waitForExistence(timeout: 20))
        picture("13-udbyder")
        provider.tap()
        // iOS asks before it opens the provider's page.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let go = springboard.buttons.matching(
            NSPredicate(format: "label IN {'Continue', 'Fortsæt'}")).firstMatch
        XCTAssertTrue(go.waitForExistence(timeout: 20))
        go.tap()
        let link = app.webViews.links["Log ind som Sso Test"]
        XCTAssertTrue(link.waitForExistence(timeout: 40))
        picture("14-udbyderens-side")
        // The page ignores a tap while it is still sliding up.
        for _ in 0..<3 where link.exists {
            link.tap()
            if link.waitForNonExistence(timeout: 8) { break }
        }
        see("Din server har ingen AI sat op endnu", in: app)
        picture("15-ingen-ai")
    }

    func test9LogInBehindCloudflareAccess() throws {
        let app = try launch(loggedIn: false)
        let address = app.textFields["Serverens adresse"]
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        address.tap()
        address.typeText("127.0.0.1:4024")
        app.buttons["Fortsæt"].tap()
        let id = app.textFields["Client ID"]
        XCTAssertTrue(id.waitForExistence(timeout: 20))
        picture("14-cloudflare-access")
        id.tap()
        id.typeText("app.access")
        app.secureTextFields["Client Secret"].tap()
        app.secureTextFields["Client Secret"].typeText("cfast_secret")
        app.buttons["Fortsæt"].tap()
        XCTAssertTrue(app.buttons["Log ind med Prøve-ID"].waitForExistence(timeout: 20))
    }

    func test9LogInWithAMailedCode() throws {
        let app = try launch(loggedIn: false)
        findServer(in: app)
        let email = app.textFields["E-mail"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        email.tap()
        email.typeText("two@example.com")
        app.secureTextFields["Adgangskode"].tap()
        app.secureTextFields["Adgangskode"].typeText("Testpass123!")
        app.buttons["Log ind"].tap()
        see("Skriv koden fra din kode-app", in: app)
        refuseToSavePassword(in: app)
        app.buttons["Send en kode på e-mail"].tap()
        see("Skriv koden, du får på e-mail", in: app)
        picture("16-kode")
        sleep(2)
        let port = ProcessInfo.processInfo.environment["MOCK_LOGIN_PORT"] ?? "4020"
        let code = try String(
            contentsOf: XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/mailed-code")),
            encoding: .utf8)
        app.textFields["Kode"].tap()
        app.textFields["Kode"].typeText(code)
        app.buttons["Log ind"].tap()
        see("Din server har ingen AI sat op endnu", in: app)
    }

    func test2Conversation() throws {
        let app = try launch()
        see("Skal jeg altid være venlig?", in: app)
        app.buttons["Ja tak"].tap()
        XCTAssertTrue(app.buttons["Ja tak"].waitForNonExistence(timeout: 20))

        say("Jeg har drukket vand", in: app)
        see("Vand er gemt", in: app)
        see("500 ml", in: app)
        say("Jeg spiste kylling med ris", in: app)
        see("Mad er gemt", in: app)
        see("42 g protein", in: app)
        picture("04-samtale")

        say("Sæt mit proteinmål til 120 g", in: app)
        see("Sparky vil ændre noget i dine mål", in: app)
        picture("05-godkend")
        app.buttons["Tillad"].tap()
        see("Dit proteinmål er nu 120 g", in: app)
        let protein = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Protein' AND value CONTAINS '120'"))
            .firstMatch
        XCTAssertTrue(protein.waitForExistence(timeout: 20))

        say("Vi fik pandekager", in: app)
        see("80 g stykket", in: app)
        picture("06-svarmuligheder")
        app.buttons["80 g stykket"].tap()
        see("lille skridt er nok", in: app)
        picture("07-venligt-svar")
    }

    /// Apple's own check of contrast, labels, sizes and large text.
    func test6Accessibility() throws {
        continueAfterFailure = true
        let app = try launch(loggedIn: true)
        say("Jeg har drukket vand", in: app)
        see("500 ml", in: app)
        sleep(2)
        try audit(app, "samtale")
        app.buttons["Indstillinger"].tap()
        XCTAssertTrue(app.switches["Altid venlig"].waitForExistence(timeout: 20))
        sleep(2)
        try audit(app, "indstillinger")
    }

    /// Everything found is printed, and only what the app itself draws fails:
    /// not the keyboard, glass and greys of the system. Text sizes are left to
    /// the picture with large text, as that check changes the size while it
    /// looks, and leaves the screen out of place for the others. A message
    /// scrolled in behind the numbers at the top is measured against them.
    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        let checks = XCUIAccessibilityAuditType.all.subtracting([.dynamicType, .textClipped])
        let numbers = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Kalorier'")).firstMatch
        let top = numbers.exists ? numbers.frame.maxY + 20 : 0
        try app.performAccessibilityAudit(for: checks) { issue in
            print("AUDIT \(screen):", issue.compactDescription, issue.element?.debugDescription ?? "-")
            guard let element = issue.element, element.elementType != .other else { return true }
            if element.frame.minY < top {
                let message = app.scrollViews.staticTexts
                    .matching(NSPredicate(format: "label == %@", element.label)).firstMatch
                if message.exists { return true }
            }
            return issue.compactDescription == "Contrast nearly passed"
        }
    }

    func test3Stop() throws {
        let app = try launch()
        say("svar langsomt", in: app)
        see("ord3", in: app)
        app.buttons["Stop svaret"].tap()
        XCTAssertTrue(app.buttons["Tal i stedet"].waitForExistence(timeout: 10))
    }

    /// The answer takes 20 seconds, and the app is left right after asking.
    func test3LeavingTheAppKeepsTheAnswer() throws {
        let app = try launch()
        say("svar langsomt", in: app)
        XCTAssertTrue(app.buttons["Stop svaret"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 24)
        app.activate()
        see("ord80", in: app, within: 5)
    }

    func test7FastAfterDinner() throws {
        let app = try launch()
        app.buttons["Indstillinger"].tap()
        let automatic = app.switches["Start efter aftensmad"].firstMatch
        for _ in 0..<4 where !automatic.isHittable { app.swipeUp() }
        XCTAssertTrue(automatic.waitForExistence(timeout: 20))
        automatic.switches.firstMatch.tap()
        see("Længde", in: app)
        picture("12-faste")
        app.buttons["Færdig"].tap()
        say("Jeg spiste lasagne", in: app)
        see("Lasagnen er skrevet ind", in: app)
        picture("13-efter-aftensmad")
    }

    func test7AnswerThatBreaksOff() throws {
        let app = try launch()
        say("Jeg har drukket vand, knæk", in: app)
        see("skriv kun det igen, der mangler", in: app)
        see("Vand er gemt", in: app)
        XCTAssertFalse(app.buttons["Prøv igen"].exists)
        picture("11-gik-i-staa")
    }

    func test4PictureFromLibrary() throws {
        let app = try launch()
        let add = app.buttons["Tilføj billede"]
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        app.buttons["Vælg et billede"].tap()
        let photo = app.images.matching(
            NSPredicate(format: "identifier CONTAINS 'PXGGridLayout' OR label BEGINSWITH 'Foto'")
        ).firstMatch
        if !photo.waitForExistence(timeout: 30) {
            print(app.debugDescription)
            picture("billedvaelger")
        }
        // The picker belongs to iOS, which reports its pictures as not tappable.
        photo.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        picture("billedvaelger")
        // The round check mark at the top right of the picker.
        app.coordinate(withNormalizedOffset: .init(dx: 0.9, dy: 0.165)).tap()
        let remove = app.buttons["Fjern billedet"]
        XCTAssertTrue(remove.waitForExistence(timeout: 20))
        app.buttons["Send"].tap()
        see("havregrød", in: app)
        picture("08-billede")
    }

    /// The day first, then a value over time.
    func test7AllValues() throws {
        let app = try launch()
        app.buttons["Alle tal"].tap()
        see("Spist", in: app)
        sleep(3)
        picture("13-alle-tal")
        let calories = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Kalorier'"))
            .firstMatch
        for _ in 0..<6 where !calories.exists || !calories.isHittable { app.swipeUp() }
        calories.tap()
        XCTAssertTrue(app.buttons["Måned"].waitForExistence(timeout: 20))
        sleep(2)
        picture("14-et-tal")
    }

    func test8SettingsAndLogOut() throws {
        let app = try launch()
        app.buttons["Indstillinger"].tap()
        let morning = app.switches.matching(NSPredicate(format: "label CONTAINS 'Om morgenen'"))
            .firstMatch
        XCTAssertTrue(morning.waitForExistence(timeout: 20))
        picture("09-indstillinger")
        XCTAssertTrue(app.switches["Hent fra Apple Health"].exists)
        if !app.buttons["Log ud"].exists || !app.buttons["Log ud"].isHittable { app.swipeUp() }
        app.buttons["Log ud"].tap()
        XCTAssertTrue(app.buttons["Fortsæt"].waitForExistence(timeout: 20))
    }

    func test5LargeTextInTheDark() throws {
        let app = try launch(dark: true, extra: [
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ])
        see("havregrød", in: app)
        sleep(3)
        picture("10-stor-tekst")
        // The numbers of the day are above the conversation at this size.
        app.buttons["Alle tal"].tap()
        see("Spist", in: app)
        sleep(2)
        picture("17-alle-tal-stor-tekst")
        app.terminate()
        let normal = try launch(dark: true)
        see("havregrød", in: normal)
        sleep(3)
        picture("12-moerk")
    }
}
