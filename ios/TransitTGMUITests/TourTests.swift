import XCTest

/// Turul aplicației în Simulator (CI, la cerere): capturi de ecran ale fiecărui ecran, cu date reale.
/// Locația Simulatorului e pusă de workflow în centrul Târgu Mureșului, iar permisiunea e dată dinainte.
/// Testul nu pică dacă un pas nu se găsește (datele live diferă de la o oră la alta) – doar face mai puține capturi.
final class TourTests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    @MainActor
    func testTour() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-TGMTour"]           // autobuzele la ≤ 10 cadre/s, ca XCUITest să vadă aplicația „liniștită”
        app.launch()
        let search = app.buttons["Caută o linie sau o stație"].firstMatch

        // 1. harta cu foaia „Aproape” la jumătate (autobuzele apar după prima listă)
        sleep(12)
        shot("01-aproape", app)

        // 2. foaia trasă sus de mâner (ca un deget, nu un „flick”): lista în prim-plan
        if search.waitForExistence(timeout: 5) { drag(app, from: search, dy: -0.15, toY: 0.08) }
        sleep(2)
        shot("02-aproape-sus", app)

        // 3. foaia mică: harta în prim-plan
        if search.exists { drag(app, from: search, dy: -0.15, toY: 0.97) }
        sleep(3)
        shot("03-harta", app)

        // 4. un autobuz de pe hartă → pagina lui (foaia mică, harta îl urmărește)
        // autobuzele de pe hartă (adnotările MapKit pot apărea ca butoane sau ca alte elemente)
        // MapKit nu le raportează „hittable” → primul autobuz vizibil deasupra foii (foaia e mică acum), apăsat pe coordonată
        let buses = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Linia' AND label CONTAINS ', live'"))
        _ = buses.firstMatch.waitForExistence(timeout: 5)
        let size = app.frame.size
        let bus = buses.allElementsBoundByIndex.prefix(30).first { e in
            let f = e.frame
            return !f.isEmpty && f.midY > 120 && f.midY < size.height * 0.7 && f.midX > 24 && f.midX < size.width - 24
        }
        if let bus {
            bus.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            sleep(4)
            shot("04-autobuz", app)
            // foaia e mică: o tragem sus din antet (butonul de închidere e mereu vizibil acolo)
            let close = app.buttons["Închide"].firstMatch
            if close.waitForExistence(timeout: 3) { drag(app, from: close, toY: 0.1) }
            sleep(2)
            shot("05-autobuz-statii", app)
            closeAll(app)
        }

        // 5. căutarea: linia 20 → pagina liniei → o stație
        if search.waitForExistence(timeout: 5) {
            search.tap()
            sleep(1)
            dismissKeyboardTip(app)
            app.typeText("20")
            sleep(2)
            dismissKeyboardTip(app)
            shot("06-cautare", app)
            // rândul din rezultate, nu autobuzul liniei 20 de pe hartă (acela e „Linia 20, spre …, live”)
            let line = app.buttons.matching(NSPredicate(format:
                "label BEGINSWITH 'Linia 20,' AND NOT (label CONTAINS 'live') AND NOT (label CONTAINS 'poziție veche')")).firstMatch
            if line.waitForExistence(timeout: 5) {
                line.tap()
                sleep(6)
                shot("07-linia", app)
                // rândul unei stații cunoscute a liniei 20 (al 6-lea rând putea fi autobuzul dintre stații)
                let byName = NSPredicate(format: "label BEGINSWITH 'Liceul Electromureș'")
                let cell = app.cells.containing(byName).firstMatch
                let button = app.buttons.matching(byName).firstMatch
                let stop = cell.exists ? cell : button.exists ? button : app.cells.element(boundBy: 5)
                if stop.exists, stop.isHittable { stop.tap(); sleep(5); shot("08-statia", app) }
            }
            closeAll(app)
        }

        // 6. „Despre”
        if search.waitForExistence(timeout: 5) { drag(app, from: search, dy: -0.15, toY: 0.08); sleep(1) }
        let about = app.buttons["Cum calculăm timpii · Despre"].firstMatch
        for _ in 0..<10 where !(about.exists && about.isHittable) { app.swipeUp() }
        if about.exists, about.isHittable { about.tap(); sleep(2); shot("09-despre", app) }
    }

    /// Trage foaia încet, ca un deget, până la `toY` (0 = sus, 1 = jos), pornind din punctul `dy` al elementului
    /// (0 = marginea lui de sus). Pornită din mijlocul câmpului de căutare, tragerea în sus nu mișca mereu foaia
    /// (18 dec: o dată da, de două ori nu) → de acolo pornim din mâner: la 6 pt deasupra câmpului (dy −0,15; măsurat
    /// pe captură: marginea foii la 415 pt, mânerul la 420–424 pt, câmpul de la 428,5 pt). iOS nu expune mânerul
    /// pentru teste.
    @MainActor
    private func drag(_ app: XCUIApplication, from e: XCUIElement, dy: CGFloat = 0.5, toY y: CGFloat) {
        let start = e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    /// Sfatul tastaturii din Simulator („Speed up your typing…”) acoperă capturile – îl închidem, dacă apare.
    @MainActor
    private func dismissKeyboardTip(_ app: XCUIApplication) {
        let tip = app.buttons["Continue"].firstMatch
        if tip.exists, tip.isHittable { tip.tap(); sleep(1) }
    }

    /// Înapoi la „Aproape”: „Înapoi” din bara foii sau „Închide”, de câte ori e nevoie.
    @MainActor
    private func closeAll(_ app: XCUIApplication) {
        for _ in 0..<5 {
            let close = app.buttons["Închide"].firstMatch
            if close.exists, close.isHittable { close.tap(); sleep(1); continue }
            let cancel = app.buttons["Anulează"].firstMatch
            if cancel.exists, cancel.isHittable { cancel.tap(); sleep(1); continue }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists, back.isHittable { back.tap(); sleep(1); continue }
            break
        }
    }

    @MainActor
    private func shot(_ name: String, _ app: XCUIApplication) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
