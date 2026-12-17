import SwiftUI
import UIKit

/// Fontul aplicației: Onest (Google Fonts, licență SIL OFL – Fonts/Onest-OFL.txt), peste tot (David, 9 dec).
/// Cinci grosimi statice, generate din fontul variabil: Regular 400, Medium 500, SemiBold 600, Bold 700, ExtraBold 800.
/// Mărimile urmează stilurile iOS (Dynamic Type): textul crește odată cu setarea de mărime a telefonului.
enum Onest {
    static func name(_ w: Font.Weight) -> String {
        switch w {
        case .medium: return "Onest-Medium"
        case .semibold: return "Onest-SemiBold"
        case .bold: return "Onest-Bold"
        case .heavy, .black: return "Onest-ExtraBold"
        default: return "Onest-Regular"
        }
    }
    /// Mărimea și grosimea implicită a fiecărui stil iOS (la mărimea standard a textului).
    static func metrics(_ s: Font.TextStyle) -> (CGFloat, Font.Weight) {
        switch s {
        case .largeTitle: return (34, .regular)
        case .title: return (28, .regular)
        case .title2: return (22, .regular)
        case .title3: return (20, .regular)
        case .headline: return (17, .semibold)
        case .callout: return (16, .regular)
        case .subheadline: return (15, .regular)
        case .footnote: return (13, .regular)
        case .caption: return (12, .regular)
        case .caption2: return (11, .regular)
        default: return (17, .regular)       // body
        }
    }

    /// Bara de navigare, tab bar-ul și controalele UIKit (Picker segmentat) în Onest.
    static func applyAppearance() {
        let nav = UINavigationBar.appearance()
        if let big = UIFont(name: "Onest-Bold", size: 34) { nav.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: big)] }
        if let small = UIFont(name: "Onest-SemiBold", size: 17) { nav.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: small)] }
        if let bar = UIFont(name: "Onest-Regular", size: 17) {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font: bar], for: .normal)
        }
        if let tab = UIFont(name: "Onest-Medium", size: 10) {
            UITabBarItem.appearance().setTitleTextAttributes([.font: tab], for: .normal)
            UITabBarItem.appearance().setTitleTextAttributes([.font: tab], for: .selected)
        }
        if let seg = UIFont(name: "Onest-Medium", size: 13), let segOn = UIFont(name: "Onest-SemiBold", size: 13) {
            UISegmentedControl.appearance().setTitleTextAttributes([.font: seg], for: .normal)
            UISegmentedControl.appearance().setTitleTextAttributes([.font: segOn], for: .selected)
        }
    }
}

extension Font {
    /// Onest pe un stil iOS (crește cu Dynamic Type): `.font(.onest(.subheadline, .semibold))`.
    static func onest(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        let (size, w) = Onest.metrics(style)
        return .custom(Onest.name(weight ?? w), size: size, relativeTo: style)
    }
    /// Onest la mărime fixă (ca `.system(size:)`): pentru butoanele hărții și elementele din design cu mărimi exacte.
    static func onest(size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(Onest.name(weight), fixedSize: size)
    }
    /// Onest la mărimea exactă din design, dar care crește cu Dynamic Type (ca stilul `style`).
    static func onest(size: CGFloat, _ weight: Font.Weight, relativeTo style: Font.TextStyle) -> Font {
        .custom(Onest.name(weight), size: size, relativeTo: style)
    }
}

extension UIFont {
    /// Onest pentru desenele UIKit (insignele și bula cu minutele de pe hartă).
    static func onest(_ size: CGFloat, _ weight: Font.Weight = .regular) -> UIFont {
        UIFont(name: Onest.name(weight), size: size) ?? .systemFont(ofSize: size, weight: .semibold)
    }
}
