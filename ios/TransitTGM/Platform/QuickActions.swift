import UIKit

/// Apăsarea lungă pe iconița aplicației (ca la aplicațiile Apple): „Caută” și primele 3 stații salvate.
/// Fiecare acțiune e un link al aplicației (transittgm://…), tratat la fel ca cele din widget.
enum QuickActions {
    /// Link-ul primit la pornirea aplicației dintr-o acțiune (înainte să existe interfața).
    nonisolated(unsafe) static var pendingURL: URL?

    static func url(for item: UIApplicationShortcutItem) -> URL? {
        (item.userInfo?["url"] as? String).flatMap(URL.init(string:))
    }

    /// Lista de pe iconiță, din stațiile salvate (o refacem când se schimbă).
    static func update(saved: [SharedStore.SavedStop]) {
        var items = saved.prefix(3).map { s in
            UIApplicationShortcutItem(type: "ro.transittgm.app.stop", localizedTitle: s.name, localizedSubtitle: String(localized: "Sosirile în stație"),
                                      icon: UIApplicationShortcutIcon(systemImageName: "star.fill"),
                                      userInfo: ["url": TransitLinks.stop(s.platformID).absoluteString as NSString])
        }
        items.append(UIApplicationShortcutItem(type: "ro.transittgm.app.search", localizedTitle: String(localized: "Caută o linie sau o stație"),
                                               localizedSubtitle: nil, icon: UIApplicationShortcutIcon(type: .search),
                                               userInfo: ["url": "transittgm://search" as NSString]))
        UIApplication.shared.shortcutItems = items
    }
}

/// Primește acțiunile de pe iconiță (pornire la rece și cu aplicația deja deschisă).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem { QuickActions.pendingURL = QuickActions.url(for: item) }
        let c = UISceneConfiguration(name: nil, sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        guard let url = QuickActions.url(for: shortcutItem) else { completionHandler(false); return }
        // aplicația e deja pornită: același drum ca un link deschis din afară
        AppState.shared?.incomingURL = url
        completionHandler(true)
    }
}
