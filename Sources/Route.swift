import Foundation

enum AppTab: Hashable {
    case home, actions, watch, ai
}

/// Screens that open from Home.
enum HomePlace: Hashable {
    case services
    case service(String)
    case backups, server, renewals
    case problem(ProblemSubject, title: String, level: Finding.Level?, target: Finding.Target?)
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
    case ask
    case buy
    case problem(ProblemSubject)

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
        case "buy": self = .buy
        case "ask":
            guard url.path.isEmpty || url.path == "/" else { return nil }
            self = .ask
        case "problem":
            let rawPath = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
            guard rawPath.hasPrefix("/") else { return nil }
            let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropFirst().dropLast()) : String(rawPath.dropFirst())
            let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let kind = ProblemSubject.Kind(rawValue: String(parts[0]).lowercased()),
                  kind != .unknown,
                  let name = String(parts[1]).removingPercentEncoding,
                  !name.trimmingCharacters(in: .whitespaces).isEmpty,
                  name.count <= 80,
                  name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "." || $0 == "_" || $0 == "-" }) else {
                return nil
            }
            self = .problem(ProblemSubject(kind: kind, name: name))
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
