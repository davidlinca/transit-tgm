import SwiftUI
import UIKit
import CoreLocation

// Desenele hărții (o dată pe culoare / direcție, la rezoluția ecranului): macheta 3D, macheta 2D de rezervă,
// insigna liniei, pinii stațiilor, bulele. Pe hartă doar se mută și se rotesc.
enum BusSprite {
    // MARK: Macheta 3D în stilul Uber (v2, 9 dec seara): modelul de acum (acoperiș colorat, aer condiționat, oglinzi,
    // parbriz, faruri) randat din 36 de direcții (din 10 în 10°), cu o cameră înclinată FIXĂ la 56° și lumina fixă
    // (harta nu se rotește, deci umbrele rămân corecte) – ios/tools/render_bus3d.py. Față de v1 (52°, 24 de cadre):
    // camera mai sus → arată aproape la fel în orice direcție; pași de 10° + rotire fină ±5° → trecerea dintre cadre
    // nu se vede. Culoarea liniei NU mai e compusă pe telefon: masca e o imagine „template” (SDF) pe care harta o
    // colorează singură (`iconColor`) → aceleași 72 de imagini pentru toate liniile (≈ 4,7 MB dacă apar toate direcțiile;
    // înainte până la ~9 MB + o compunere de ~1 ms pe fiecare culoare × direcție nouă, pe firul principal).
    static let headings = 36
    static func bus3DIndex(_ bearing: Double) -> (index: Int, residual: Double) {
        let step = 360.0 / Double(headings)
        let b = (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let i = Int((b / step).rounded()) % headings
        var r = b - Double(i) * step
        if r > 180 { r -= 360 }
        return (i, r)
    }
    // Două seturi de cadre (9 dec noaptea): `bus3d` pentru harta plată (camera la 56°) și `bus3dt` pentru harta înclinată
    // din modul 3D (camera la 35°, exact unghiul hărții la pitch 55°) – aceeași machetă, văzută cum o vede harta.
    // Înainte, în modul 3D de aproape, autobuzul era o cutie ridicată (fill-extrusion) mărită de până la 4× ca să se vadă,
    // care se suprapunea cu vecinii și cu clădirile; acum e aceeași imagine ca în 2D, la mărimea ei.
    /// Numele imaginilor în stilul hărții (baza și masca unei direcții).
    static func bus3DBaseName(_ i: Int, tilted: Bool = false) -> String { String(format: tilted ? "b3tb-%02d" : "b3b-%02d", i) }
    static func bus3DMaskName(_ i: Int, tilted: Bool = false) -> String { String(format: tilted ? "b3tm-%02d" : "b3m-%02d", i) }
    static func bus3DBase(_ i: Int, tilted: Bool = false) -> UIImage? { UIImage(named: String(format: tilted ? "bus3dt-b-%02d" : "bus3d-b-%02d", i)) }
    /// Masca: „template” → MapLibre o tratează ca SDF și o colorează cu `iconColor` (culoarea liniei).
    static func bus3DMask(_ i: Int, tilted: Bool = false) -> UIImage? {
        UIImage(named: String(format: tilted ? "bus3dt-m-%02d" : "bus3d-m-%02d", i))?.withRenderingMode(.alwaysTemplate)
    }
    static var has3DModel: Bool { UIImage(named: "bus3d-b-00") != nil }
    static var hasTiltedModel: Bool { UIImage(named: "bus3dt-b-00") != nil }
    /// Mărimea autobuzului în imagine, la scara 1 (pt) – pentru ocolire.
    static let model3DBody = (length: 40.0, width: 15.0)

    // MARK: Macheta văzută de sus (rezervă, dacă lipsesc cadrele 3D): UN SINGUR model, văzut de sus, cu lumina de sus (simetrică) – arată la fel în orice
    // direcție, deci doar se rotește. Înainte (tgm-ios23): 24 de cadre randate din lateral, care se schimbau vizibil la
    // curbe (David: „unele apar într-un fel și după ce iau curba se schimbă”). Imaginile vin din
    // ios/tools/render_bus_top.py: „baza” (umbra, geamurile, aerul condiționat, umbrirea) și „masca” (culoarea liniei).
    // O imagine pe culoare de linie (12 culori ≈ 0,3 MB; înainte până la ~9 MB).
    /// Mărimea imaginii (pt) și a autobuzului din ea, la scara 1 – pentru ocolirea autobuzelor (Declutter).
    static let modelSize = CGSize(width: 18, height: 46)
    static let modelBody = (length: 40.0, width: 12.0)
    static func modelName(_ hex: String) -> String { "bm-" + hex.replacingOccurrences(of: "#", with: "").uppercased() }
    /// Nil dacă imaginile lipsesc din pachet (atunci folosim macheta desenată în cod).
    static func model(color: UIColor) -> UIImage? {
        guard let base = UIImage(named: "bus-top-base"), let mask = UIImage(named: "bus-top-mask") else { return nil }
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = base.scale
        return UIGraphicsImageRenderer(size: base.size, format: fmt).image { ctx in
            let r = CGRect(origin: .zero, size: base.size)
            // culoarea liniei doar unde e masca, apoi baza deasupra (umbrirea, geamurile, umbra)
            mask.draw(in: r)
            color.setFill()
            ctx.cgContext.setBlendMode(.sourceIn)
            ctx.cgContext.fill(r)
            ctx.cgContext.setBlendMode(.normal)
            base.draw(in: r)
        }
    }
    static var hasModel: Bool { UIImage(named: "bus-top-base") != nil }

    // MARK: Autobuzul plat (12 dec, harta nouă – 3D rămâne „harta imersivă”, separat): un cerc în culoarea liniei cu un
    // „nas” care arată încotro merge, contur alb și umbră discretă, numărul liniei drept deasupra (stratul insignei).
    // Ca în Transit / Citymapper / Uber: se citește de departe, nu se schimbă la curbe (doar nasul se rotește),
    // o imagine pe culoare de linie (~3 KB). Botul în sus = nord; harta îl rotește după direcția de mers.
    static let flatSize = CGSize(width: 46, height: 46)
    /// Diametrul cercului (pt, la scara 1) – și pentru ocolire.
    static let flatBody = (length: 25.0, width: 25.0)
    static func flatName(_ hex: String) -> String { "bf-" + hex.replacingOccurrences(of: "#", with: "").uppercased() }
    static func flat(color c: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: flatSize).image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: flatSize.width / 2, y: flatSize.height / 2), r: CGFloat = 12.5
            // cercul + nasul (vârful la 5,5 pt deasupra cercului, baza în interiorul lui)
            let shape = UIBezierPath(arcCenter: center, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
            let nose = UIBezierPath()
            nose.move(to: CGPoint(x: center.x, y: center.y - r - 5.5))
            nose.addLine(to: CGPoint(x: center.x + 6.5, y: center.y - r + 3))
            nose.addLine(to: CGPoint(x: center.x - 6.5, y: center.y - r + 3))
            nose.close()
            nose.lineJoinStyle = .round
            // conturul alb (2,25 pt) și umbra, o singură dată pentru tot
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 3, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            UIColor.white.setFill(); UIColor.white.setStroke()
            for p in [shape, nose] { p.lineWidth = 4.5; p.lineJoinStyle = .round; p.fill(); p.stroke() }
            cg.restoreGState()
            c.setFill()
            shape.fill(); nose.fill()
        }
    }
    /// Numărul liniei, alb (sau culoarea de text a liniei), drept, peste cercul autobuzului plat.
    static func flatLabelName(_ label: String, _ textHex: String?) -> String {
        "bl-\(label)-" + (textHex ?? "FFFFFF").replacingOccurrences(of: "#", with: "")
    }
    static func flatLabel(_ label: String, text: UIColor) -> UIImage {
        let font = UIFont.onest(label.count >= 3 ? 10.5 : 12.5, .heavy)
        let s = (label as NSString).size(withAttributes: [.font: font])
        let size = CGSize(width: ceil(s.width) + 4, height: ceil(s.height) + 2)
        return UIGraphicsImageRenderer(size: size).image { _ in
            (label as NSString).draw(at: CGPoint(x: (size.width - s.width) / 2, y: (size.height - s.height) / 2),
                                     withAttributes: [.font: font, .foregroundColor: text])
        }
    }

    static func name(_ hex: String) -> String { "bus-" + hex.replacingOccurrences(of: "#", with: "").uppercased() }
    static func badgeName(_ label: String, _ hex: String) -> String { "badge-\(label)-" + hex.replacingOccurrences(of: "#", with: "") }

    /// Insigna cu numărul liniei (culoarea liniei, contur alb), ca pe web și în listele aplicației.
    /// Mărimea insignei (pt, la scara 1) – și pentru ocolire (insigna stă pe acoperiș, face parte din contur).
    static func badgeSize(_ label: String) -> CGSize {
        if let s = badgeSizes[label] { return s }
        let w = max(22, (label as NSString).size(withAttributes: [.font: UIFont.onest(12, .heavy)]).width + 10)
        let s = CGSize(width: w + 3, height: 19)
        badgeSizes[label] = s
        return s
    }
    private static var badgeSizes: [String: CGSize] = [:]
    static func badge(_ label: String, color: UIColor, text: UIColor) -> UIImage {
        let font = UIFont.onest(12, .heavy)
        let size = badgeSize(label), w = size.width - 3
        return UIGraphicsImageRenderer(size: size).image { _ in
            let r = CGRect(x: 1.5, y: 1.5, width: w, height: 16)
            let p = UIBezierPath(roundedRect: r, cornerRadius: 5)
            color.setFill(); p.fill()
            UIColor.white.setStroke(); p.lineWidth = 1.5; p.stroke()
            let s = (label as NSString).size(withAttributes: [.font: font])
            (label as NSString).draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2),
                                     withAttributes: [.font: font, .foregroundColor: text])
        }
    }
    /// Macheta: autobuzul văzut de sus, cu lumină și umbră (pseudo-3D), botul în sus = nord. Caroseria în culoarea
    /// liniei (cu reflexie pe mijloc – acoperiș rotunjit), parbriz, oglinzi, aparatele de aer condiționat pe acoperiș,
    /// contur alb (se vede și pe traseul de aceeași culoare, și pe harta întunecată). Desenată o dată pe culoare,
    /// la rezoluția ecranului; pe hartă doar se rotește și se mută (8 dec, prototip verificat în imagini).
    static let spriteSize = CGSize(width: 30, height: 58)
    static func image(color c: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: spriteSize).image { ctx in
            let cg = ctx.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()
            let body = CGRect(x: 7, y: 4, width: 16, height: 50)
            let bodyPath = UIBezierPath(roundedRect: body, cornerRadius: 4.5)

            // umbra + conturul alb (silueta puțin mai mare), o singură umbră pentru tot
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1.3), blur: 4.5, color: UIColor.black.withAlphaComponent(0.42).cgColor)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: body.insetBy(dx: -1.2, dy: -1.2), cornerRadius: 5.7).fill()
            cg.restoreGState()

            // oglinzile (în față, ies din caroserie)
            for x in [4.4, 22.6] as [CGFloat] {
                let m = UIBezierPath(roundedRect: CGRect(x: x, y: 8.2, width: 3, height: 4.2), cornerRadius: 1.2)
                mix(c, .black, 0.4).setFill(); m.fill()
                UIColor.white.setStroke(); m.lineWidth = 0.8; m.stroke()
            }

            // caroseria: întunecată la margini, luminoasă pe mijloc
            cg.saveGState()
            bodyPath.addClip()
            let shade = [mix(c, .black, 0.28), c, mix(c, .white, 0.14), c, mix(c, .black, 0.28)].map(\.cgColor) as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: shade, locations: [0, 0.2, 0.5, 0.8, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: body.minX, y: 0), end: CGPoint(x: body.maxX, y: 0), options: [])
            }
            let glow = [UIColor.white.withAlphaComponent(0.25).cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: glow, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.minY + 8), options: [])
            }
            cg.restoreGState()

            // parbriz (sticlă închisă, cu o reflexie)
            let ws = CGRect(x: 8.7, y: 5.4, width: 12.6, height: 5.6)
            cg.saveGState()
            UIBezierPath(roundedRect: ws, cornerRadius: 2.4).addClip()
            let glass = [UIColor(hex: "#0B1118")!.cgColor, UIColor(hex: "#34404F")!.cgColor] as CFArray
            if let g = CGGradient(colorsSpace: cs, colors: glass, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: CGPoint(x: 0, y: ws.minY), end: CGPoint(x: 0, y: ws.maxY), options: [])
            }
            cg.restoreGState()
            let hl = UIBezierPath(); hl.move(to: CGPoint(x: 10.2, y: 7.0)); hl.addLine(to: CGPoint(x: 13.4, y: 6.2))
            UIColor.white.withAlphaComponent(0.45).setStroke(); hl.lineWidth = 0.6; hl.stroke()

            // aerul condiționat pe acoperiș (două aparate, cu grile)
            for (y, h) in [(17.0, 10.0), (33.0, 7.5)] as [(CGFloat, CGFloat)] {
                let r = CGRect(x: 10, y: y, width: 10, height: h)
                let unit = UIBezierPath(roundedRect: r, cornerRadius: 1.8)
                cg.saveGState()
                unit.addClip()
                let metal = [UIColor(hex: "#CDD4DB")!.cgColor, UIColor(hex: "#F3F5F7")!.cgColor, UIColor(hex: "#CDD4DB")!.cgColor] as CFArray
                if let g = CGGradient(colorsSpace: cs, colors: metal, locations: [0, 0.5, 1]) {
                    cg.drawLinearGradient(g, start: CGPoint(x: r.minX, y: 0), end: CGPoint(x: r.maxX, y: 0), options: [])
                }
                cg.restoreGState()
                UIColor.black.withAlphaComponent(0.18).setStroke(); unit.lineWidth = 0.5; unit.stroke()
                let grill = UIBezierPath()
                for i in 1...3 { let yy = y + h * CGFloat(i) / 4; grill.move(to: CGPoint(x: 11.5, y: yy)); grill.addLine(to: CGPoint(x: 18.5, y: yy)) }
                UIColor.black.withAlphaComponent(0.14).setStroke(); grill.lineWidth = 0.45; grill.stroke()
            }
            // trapa și luneta
            UIColor.black.withAlphaComponent(0.18).setFill()
            UIBezierPath(roundedRect: CGRect(x: 12.5, y: 44.5, width: 5, height: 3.4), cornerRadius: 1).fill()
            UIColor(hex: "#141A22")!.setFill()
            UIBezierPath(roundedRect: CGRect(x: 9.6, y: 50.4, width: 10.8, height: 2.3), cornerRadius: 1).fill()
        }
    }

    /// Bula cu minutele până la stația ta (ca la Uber): „3 min”, „acum”, „în stație”, „14:05”. Neagră pe harta
    /// deschisă, albă pe cea întunecată; punct verde = după GPS (sursa e mereu vizibilă).
    static func etaName(_ big: String, _ small: String?, live: Bool, dark: Bool) -> String {
        "eta-\(big)-\(small ?? "")-\(live ? 1 : 0)\(dark ? 1 : 0)"
    }
    static func eta(_ big: String, _ small: String?, live: Bool, dark: Bool) -> UIImage {
        let bg = dark ? UIColor.white : UIColor(hex: "#111827")!
        let fg = dark ? UIColor(hex: "#111827")! : UIColor.white
        let fBig = UIFont.onest(15, .heavy), fSmall = UIFont.onest(11, .semibold)
        let sBig = (big as NSString).size(withAttributes: [.font: fBig])
        let sSmall = small.map { ($0 as NSString).size(withAttributes: [.font: fSmall]) } ?? .zero
        let dot: CGFloat = live ? 11 : 0
        let w = ceil(12 + dot + sBig.width + (small == nil ? 0 : 3 + sSmall.width) + 12)
        let pill = CGRect(x: 4, y: 3, width: w, height: 28)
        return UIGraphicsImageRenderer(size: CGSize(width: w + 8, height: 41)).image { ctx in
            let cg = ctx.cgContext
            let shape = UIBezierPath(roundedRect: pill, cornerRadius: 14)
            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: pill.midX - 6, y: pill.maxY - 1))
            tip.addLine(to: CGPoint(x: pill.midX, y: pill.maxY + 7))
            tip.addLine(to: CGPoint(x: pill.midX + 6, y: pill.maxY - 1))
            tip.close()
            shape.append(tip)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            bg.setFill(); shape.fill()
            cg.restoreGState()
            var x = pill.minX + 12
            if live {
                UIColor.systemGreen.setFill()
                UIBezierPath(ovalIn: CGRect(x: x, y: pill.midY - 3.5, width: 7, height: 7)).fill()
                x += dot
            }
            (big as NSString).draw(at: CGPoint(x: x, y: pill.midY - sBig.height / 2), withAttributes: [.font: fBig, .foregroundColor: fg])
            if let small {
                (small as NSString).draw(at: CGPoint(x: x + sBig.width + 3, y: pill.midY - sSmall.height / 2 + 1.5),
                                         withAttributes: [.font: fSmall, .foregroundColor: fg])
            }
        }
    }

    // MARK: Stațiile (ca în aplicația TfL din Londra): ținte mari, ușor de apăsat
    private static func busGlyph(_ size: CGFloat, _ color: UIColor) -> UIImage? {
        UIImage(systemName: "bus.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }
    /// Stația pe hartă (10 dec, după „greu de văzut”): disc PLIN cu contrast mare – negru cu autobuz alb pe harta
    /// deschisă, alb cu autobuz negru pe cea întunecată –, inel alb/negru în jur și umbră; 36 pt la zoom mare.
    static func stopPin(dark: Bool) -> UIImage {
        let fill = dark ? UIColor.white : UIColor(hex: "#111111")!
        let ring = dark ? UIColor(hex: "#111111")! : UIColor.white
        return UIGraphicsImageRenderer(size: CGSize(width: 36, height: 36)).image { ctx in
            let cg = ctx.cgContext
            let r = CGRect(x: 3, y: 3, width: 30, height: 30)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.35).cgColor)
            ring.setFill(); UIBezierPath(ovalIn: r).fill()
            cg.restoreGState()
            fill.setFill(); UIBezierPath(ovalIn: r.insetBy(dx: 2.5, dy: 2.5)).fill()
            if let g = busGlyph(13, ring) { g.draw(in: CGRect(x: 18 - g.size.width / 2, y: 18 - g.size.height / 2, width: g.size.width, height: g.size.height)) }
        }
    }
    /// Stația de departe (12 dec): punct mic – alb cu inel închis pe harta deschisă, invers pe cea întunecată. Se vede,
    /// dar nu încarcă harta; de aproape (zoom ≥ 16,5) devine pinul cu autobuz de mai sus.
    static func stopDot(dark: Bool) -> UIImage {
        let fill = dark ? UIColor(hex: "#26282B")! : UIColor.white
        let ring = dark ? UIColor.white : UIColor(hex: "#111111")!
        return UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18)).image { ctx in
            let cg = ctx.cgContext
            let r = CGRect(x: 3, y: 3, width: 12, height: 12)
            cg.saveGState()
            cg.setShadow(offset: .zero, blur: 2, color: UIColor.black.withAlphaComponent(0.25).cgColor)
            ring.setFill(); UIBezierPath(ovalIn: r).fill()
            cg.restoreGState()
            fill.setFill(); UIBezierPath(ovalIn: r.insetBy(dx: 2.5, dy: 2.5)).fill()
        }
    }
    /// Stația aleasă: pin înalt (capsulă cu autobuzul sus și un punct jos), ancorat jos – ca în Londra; 44 × 64 pt.
    static func stopPinSelected(dark: Bool) -> UIImage {
        let ink = dark ? UIColor.white : UIColor(hex: "#111111")!
        let fill = dark ? UIColor(hex: "#26282B")! : UIColor.white
        return UIGraphicsImageRenderer(size: CGSize(width: 44, height: 64)).image { ctx in
            let cg = ctx.cgContext
            let cap = CGRect(x: 6, y: 3, width: 32, height: 54)
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(0.4).cgColor)
            fill.setFill(); UIBezierPath(roundedRect: cap, cornerRadius: 16).fill()
            cg.restoreGState()
            ink.setStroke(); let o = UIBezierPath(roundedRect: cap.insetBy(dx: 1.25, dy: 1.25), cornerRadius: 15); o.lineWidth = 2.5; o.stroke()
            if let g = busGlyph(15, UIColor(Color.mapAccent)) { g.draw(in: CGRect(x: 22 - g.size.width / 2, y: 19 - g.size.height / 2, width: g.size.width, height: g.size.height)) }
            ink.setFill(); UIBezierPath(ovalIn: CGRect(x: 17, y: 37, width: 10, height: 10)).fill()
        }
    }
    /// Bula mică deasupra autobuzului ales: „actualizat acum 8 s” (cât de proaspătă e poziția).
    static func bubble(_ text: String, dark: Bool) -> UIImage {
        let bg = dark ? UIColor.white : UIColor(hex: "#111111")!
        let fg = dark ? UIColor(hex: "#111111")! : UIColor.white
        let f = UIFont.onest(12, .medium)
        let sz = (text as NSString).size(withAttributes: [.font: f])
        let pill = CGRect(x: 3, y: 2, width: ceil(sz.width) + 20, height: 24)
        return UIGraphicsImageRenderer(size: CGSize(width: pill.width + 6, height: 34)).image { ctx in
            let shape = UIBezierPath(roundedRect: pill, cornerRadius: 12)
            let tip = UIBezierPath()
            tip.move(to: CGPoint(x: pill.midX - 5, y: pill.maxY - 1)); tip.addLine(to: CGPoint(x: pill.midX, y: pill.maxY + 6))
            tip.addLine(to: CGPoint(x: pill.midX + 5, y: pill.maxY - 1)); tip.close()
            shape.append(tip)
            ctx.cgContext.saveGState()
            ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.25).cgColor)
            bg.setFill(); shape.fill()
            ctx.cgContext.restoreGState()
            (text as NSString).draw(at: CGPoint(x: pill.minX + 10, y: pill.midY - sz.height / 2), withAttributes: [.font: f, .foregroundColor: fg])
        }
    }

    private static func mix(_ a: UIColor, _ b: UIColor, _ k: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1); b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * k, green: g1 + (g2 - g1) * k, blue: b1 + (b2 - b1) * k, alpha: 1)
    }
}
