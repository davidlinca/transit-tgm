import XCTest

/// Turul aplicației în Simulator (CI, la cerere): capturi de ecran ale fiecărui ecran, cu date reale.
/// Locația Simulatorului e pusă de workflow în centrul Târgu Mureșului, iar permisiunea e dată dinainte.
final class TourTests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    @MainActor
    func testTour() throws {
        let app = XCUIApplication()
        app.launch()

        // 1. harta cu foaia „Aproape” (autobuzele apar după prima listă)
        sleep(10)
        shot("1-harta-aproape", app)

        // 2. foaia trasă sus (lista în prim-plan)
        let sheet = app.otherElements["Caută o linie sau o stație"].firstMatch
        if sheet.exists { sheet.swipeUp() }
        sleep(2)
        shot("2-aproape-sus", app)

        // 3. căutarea: linia 20
        let search = app.buttons["Caută o linie sau o stație"].firstMatch
        if search.waitForExistence(timeout: 5) {
            search.tap()
            app.typeText("20")
            sleep(2)
            shot("3-cautare", app)
            let line = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Linia 20'")).firstMatch
            if line.waitForExistence(timeout: 5) {
                line.tap()
                sleep(6)
                shot("4-linia", app)
                // 4b. o stație din linie
                let stop = app.cells.element(boundBy: 4)
                if stop.exists { stop.tap(); sleep(5); shot("5-statia", app) }
            }
        }

        // 5. înapoi la „Aproape”, foaia mică: harta în prim-plan
        for _ in 0..<3 {
            let close = app.buttons["Închide"].firstMatch
            if close.exists { close.tap(); sleep(1) }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap(); sleep(1) }
        }
        sleep(2)
        shot("6-harta", app)

        // 6. „Despre”
        app.swipeUp()
        let about = app.buttons["Cum calculăm timpii · Despre"].firstMatch
        if about.waitForExistence(timeout: 3) { about.tap(); sleep(2); shot("7-despre", app) }
    }

    @MainActor
    private func shot(_ name: String, _ app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
