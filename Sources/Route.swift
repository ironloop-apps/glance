import Foundation

enum AppTab: Hashable {
    case home, actions, watch, ai
}

/// Screens that open from Home.
enum HomePlace: Hashable {
    case services
    case service(String)
    case backups, server, renewals
}

/// Screens that open from Actions.
enum ActionPlace: Hashable {
    case group(String)
    case runs, installs
    case run(String)
    case builds(String)
}

/// Screens reachable from a `glance://` link, e.g. in a notification:
/// `glance://action/<id>`, `glance://actions`, `glance://services`.
enum Route: Hashable {
    case home
    case actions
    case action(String)
    case services
    case backups
    case server
    case watchNext
    case ai
    case checkup
    case apps

    init?(url: URL) {
        guard url.scheme?.lowercased() == "glance" else { return nil }
        switch url.host()?.lowercased() {
        case "home": self = .home
        case "actions": self = .actions
        case "services": self = .services
        case "backups": self = .backups
        case "server": self = .server
        case "watch-next": self = .watchNext
        case "ai": self = .ai
        case "check-up": self = .checkup
        case "apps": self = .apps
        case "action":
            guard url.path.hasPrefix("/") else { return nil }
            let rest = url.path.dropFirst()
            let id = String(rest.hasSuffix("/") ? rest.dropLast() : rest)
            guard id.range(of: "^[a-z0-9-]{1,64}$", options: .regularExpression) != nil else { return nil }
            self = .action(id)
        default: return nil
        }
    }
}
