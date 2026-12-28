import NOOPLogic
import UIKit

/// Each quick action opens a destination. Only an explicit tap in the app starts a recording.
enum IconAction: String, CaseIterable {
    case heart = "live-heart-rate", workout = "start-workout", journal = "log-journal", breathe
    private static let prefix = "com.noop.quick-action."

    var route: ExternalRoute {
        switch self {
        case .heart: .heart
        case .workout: .beginWorkout
        case .journal: .journal(nil)
        case .breathe: .breathe
        }
    }

    @MainActor var item: UIApplicationShortcutItem {
        let (title, symbol): (String, String) = switch self {
        case .heart: (String(localized: "Live heart rate"), "waveform.path.ecg")
        case .workout: (String(localized: "Start workout"), "figure.run")
        case .journal: (String(localized: "Log journal"), "square.and.pencil")
        case .breathe: (String(localized: "Breathe"), "wind")
        }
        return UIApplicationShortcutItem(type: Self.prefix + rawValue, localizedTitle: title,
                                         localizedSubtitle: nil, icon: .init(systemImageName: symbol))
    }

    @MainActor static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type.hasPrefix(prefix), let action = Self(rawValue: String(item.type.dropFirst(prefix.count))) else { return false }
        ApplicationServices.shared.hub.openExternal(action.route)
        return true
    }
}

extension NOOPDelegate {
    func application(_ application: UIApplication, configurationForConnecting sceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: sceneSession.role)
        if sceneSession.role == .windowApplication { configuration.delegateClass = WindowEvents.self }
        return configuration
    }
}

@MainActor final class WindowEvents: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { _ = IconAction.handle(item) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(IconAction.handle(shortcutItem))
    }
}
