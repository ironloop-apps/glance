import Foundation

struct ProblemSubject: Hashable, Codable {
    enum Kind: String, Codable, Hashable {
        case service, monitor, backup, disk, host, unknown

        init(from decoder: Decoder) throws {
            let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
            self = Self(rawValue: raw.lowercased()) ?? .unknown
        }
    }

    let kind: Kind
    let name: String
}

enum ProblemState: String, Decodable, Equatable {
    case broken, warning, fine, unknown

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Self(rawValue: raw.lowercased()) ?? .unknown
    }
}

enum ProblemConfidence: String, Decodable, Equatable {
    case sure, likely, unknown

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = Self(rawValue: raw.lowercased()) ?? .unknown
    }
}

struct ProblemCheckedItem: Decodable, Equatable, Hashable, Identifiable {
    let label: String
    let value: String

    var id: String { "\(label)\0\(value)" }

    enum CodingKeys: String, CodingKey { case label, value }

    init(label: String, value: String) {
        self.label = label
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        value = (try? c.decodeIfPresent(String.self, forKey: .value)) ?? ""
    }
}

struct ProblemFix: Decodable, Equatable, Hashable, Identifiable {
    let service: String?
    let action: String?
    let label: String
    let detail: String
    let recommended: Bool
    let confirm: Bool

    var id: String { "\(service ?? "")|\(action ?? "")|\(label)" }
    var isRunnable: Bool { !(service ?? "").isEmpty || !(action ?? "").isEmpty }

    enum CodingKeys: String, CodingKey {
        case service, action, label, detail, recommended, confirm
    }

    init(
        service: String? = nil,
        action: String? = nil,
        label: String,
        detail: String = "",
        recommended: Bool = false,
        confirm: Bool = false
    ) {
        self.service = service
        self.action = action
        self.label = label
        self.detail = detail
        self.recommended = recommended
        self.confirm = confirm
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        service = try? c.decodeIfPresent(String.self, forKey: .service)
        action = try? c.decodeIfPresent(String.self, forKey: .action)
        label = (try? c.decodeIfPresent(String.self, forKey: .label)) ?? ""
        detail = (try? c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
        recommended = (try? c.decodeIfPresent(Bool.self, forKey: .recommended)) ?? false
        confirm = (try? c.decodeIfPresent(Bool.self, forKey: .confirm)) ?? false
    }
}

struct ProblemDetail: Decodable, Equatable {
    let kind: ProblemSubject.Kind
    let name: String
    let state: ProblemState
    let title: String
    let cause: String
    let confidence: ProblemConfidence
    let checked: [ProblemCheckedItem]
    let log: [String]
    let fixes: [ProblemFix]
    let advice: String?
    let since: Date?
    let timesThisWeek: Int?

    enum CodingKeys: String, CodingKey {
        case kind, name, state, title, cause, confidence, checked, log, fixes, advice, since, timesThisWeek
    }

    init(
        kind: ProblemSubject.Kind = .unknown,
        name: String = "",
        state: ProblemState = .unknown,
        title: String = "",
        cause: String = "",
        confidence: ProblemConfidence = .unknown,
        checked: [ProblemCheckedItem] = [],
        log: [String] = [],
        fixes: [ProblemFix] = [],
        advice: String? = nil,
        since: Date? = nil,
        timesThisWeek: Int? = nil
    ) {
        self.kind = kind
        self.name = name
        self.state = state
        self.title = title
        self.cause = cause
        self.confidence = confidence
        self.checked = checked
        self.log = log
        self.fixes = fixes
        self.advice = advice
        self.since = since
        self.timesThisWeek = timesThisWeek
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(ProblemSubject.Kind.self, forKey: .kind)) ?? .unknown
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        state = (try? c.decodeIfPresent(ProblemState.self, forKey: .state)) ?? .unknown
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        cause = (try? c.decodeIfPresent(String.self, forKey: .cause)) ?? ""
        confidence = (try? c.decodeIfPresent(ProblemConfidence.self, forKey: .confidence)) ?? .unknown
        checked = (try? c.decodeIfPresent([ProblemCheckedItem].self, forKey: .checked)) ?? []
        log = (try? c.decodeIfPresent([String].self, forKey: .log)) ?? []
        fixes = (try? c.decodeIfPresent([ProblemFix].self, forKey: .fixes)) ?? []
        advice = try? c.decodeIfPresent(String.self, forKey: .advice)
        since = try? c.decodeIfPresent(Date.self, forKey: .since)
        timesThisWeek = try? c.decodeIfPresent(Int.self, forKey: .timesThisWeek)
    }

    var confidenceNote: String? {
        switch confidence {
        case .sure: nil
        case .likely: "Probably"
        case .unknown: "The cause isn't clear"
        }
    }

    /// Formats e.g. "Since 14:05 · 3rd time this week" when known.
    func sinceLine(now: Date = Date(), calendar: Calendar = .current) -> String? {
        if state == .fine { return nil }
        var parts: [String] = []
        if let since {
            let days = DateText.dayOffset(since, now: now, calendar: calendar)
            if days == 0 {
                parts.append("Since \(since.formatted(date: .omitted, time: .shortened))")
            } else {
                parts.append("Since \(DateText.inline(since, now: now, calendar: calendar))")
            }
        }
        if let times = timesThisWeek, times > 1 {
            parts.append("\(Self.ordinal(times)) time this week")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func ordinal(_ n: Int) -> String {
        let mod100 = n % 100
        if (11...13).contains(mod100) { return "\(n)th" }
        switch n % 10 {
        case 1: return "\(n)st"
        case 2: return "\(n)nd"
        case 3: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    var recommendedFix: ProblemFix? {
        fixes.first(where: \.recommended)
    }

    var otherFixes: [ProblemFix] {
        guard let recommended = recommendedFix else { return fixes }
        var skippedRecommended = false
        return fixes.filter { fix in
            if !skippedRecommended && fix == recommended {
                skippedRecommended = true
                return false
            }
            return true
        }
    }
}

struct HomeHistory: Decodable, Equatable {
    let events: [HomeHistoryEvent]

    enum CodingKeys: String, CodingKey { case events }

    init(events: [HomeHistoryEvent] = []) {
        self.events = events
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = (try? c.decodeIfPresent([HomeHistoryEvent].self, forKey: .events)) ?? []
    }
}

struct HomeHistoryEvent: Decodable, Equatable, Hashable {
    let at: Date?
    let kind: ProblemSubject.Kind
    let name: String
    let from: String
    let to: String

    enum CodingKeys: String, CodingKey { case at, kind, name, from, to }

    init(at: Date?, kind: ProblemSubject.Kind, name: String, from: String, to: String) {
        self.at = at
        self.kind = kind
        self.name = name
        self.from = from
        self.to = to
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        at = try? c.decodeIfPresent(Date.self, forKey: .at)
        kind = (try? c.decodeIfPresent(ProblemSubject.Kind.self, forKey: .kind)) ?? .unknown
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        from = (try? c.decodeIfPresent(String.self, forKey: .from)) ?? ""
        to = (try? c.decodeIfPresent(String.self, forKey: .to)) ?? ""
    }

    /// Plain-language description of the state change, e.g. "Emby stopped working".
    var sentence: String {
        let label = name.isEmpty ? "Item" : name
        let target = to.lowercased()
        let isGood = ["fine", "ok", "up", "running", "healthy"].contains(target)
        let isBroken = ["broken", "down", "failed", "unhealthy", "stopped", "exited", "dead"].contains(target)
        let isWarning = ["warning", "partial", "overdue", "stale", "degraded", "pending"].contains(target)

        switch kind {
        case .service, .monitor:
            if isGood { return "\(label) works again" }
            if isBroken { return "\(label) stopped working" }
            if target == "pending" { return "\(label) stopped answering" }
            if isWarning { return "\(label) had a warning" }
        case .backup:
            let job = label.prefix(1).uppercased() + label.dropFirst()
            if isGood { return "\(job) backup works again" }
            if target == "partial" { return "\(job) backup was incomplete" }
            if target == "overdue" || target == "stale" { return "\(job) backup was overdue" }
            if isBroken || isWarning { return "\(job) backup failed" }
        case .disk:
            let mount = label.prefix(1).uppercased() + label.dropFirst()
            if isGood { return "\(mount) disk has space again" }
            if isBroken || isWarning { return "\(mount) disk ran low on space" }
        case .host:
            if isGood { return "\(label) is back up" }
            if isBroken { return "\(label) stopped reporting" }
            if isWarning { return "\(label) had a warning" }
        case .unknown:
            if isGood { return "\(label) works again" }
            if isBroken { return "\(label) stopped working" }
            if isWarning { return "\(label) had a warning" }
        }
        return to.isEmpty ? label : "\(label): \(to)"
    }
}

struct AskTurnInput: Encodable, Equatable {
    let question: String
    let answer: String
}

struct AskRequest: Encodable, Equatable {
    let question: String
    let earlier: [AskTurnInput]
}

struct AskAboutItem: Decodable, Equatable, Hashable, Identifiable {
    let kind: ProblemSubject.Kind
    let name: String
    let title: String

    var id: String { "\(kind.rawValue):\(name):\(title)" }
    var subject: ProblemSubject { ProblemSubject(kind: kind, name: name) }
    var displayTitle: String { title.isEmpty ? name : title }

    enum CodingKeys: String, CodingKey { case kind, name, title }

    init(kind: ProblemSubject.Kind, name: String, title: String) {
        self.kind = kind
        self.name = name
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(ProblemSubject.Kind.self, forKey: .kind)) ?? .unknown
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
    }
}

struct AskResponse: Decodable, Equatable {
    let answer: String
    let about: [AskAboutItem]
    let checked: [String]
    let at: Date?
    let by: String?

    enum CodingKeys: String, CodingKey { case answer, about, checked, at, by }

    init(
        answer: String = "",
        about: [AskAboutItem] = [],
        checked: [String] = [],
        at: Date? = nil,
        by: String? = nil
    ) {
        self.answer = answer
        self.about = about
        self.checked = checked
        self.at = at
        self.by = by
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answer = (try? c.decodeIfPresent(String.self, forKey: .answer)) ?? ""
        about = (try? c.decodeIfPresent([AskAboutItem].self, forKey: .about)) ?? []
        checked = (try? c.decodeIfPresent([String].self, forKey: .checked)) ?? []
        at = try? c.decodeIfPresent(Date.self, forKey: .at)
        by = try? c.decodeIfPresent(String.self, forKey: .by)
    }

    /// e.g. "From services and backups · Gemini"
    var attributionLine: String? {
        let sources = checked.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        var parts: [String] = []
        if !sources.isEmpty {
            let joined: String
            switch sources.count {
            case 1: joined = sources[0]
            case 2: joined = "\(sources[0]) and \(sources[1])"
            default: joined = sources.dropLast().joined(separator: ", ") + " and " + sources[sources.count - 1]
            }
            parts.append("From \(joined)")
        }
        if let by = by?.trimmingCharacters(in: .whitespacesAndNewlines), !by.isEmpty {
            parts.append(by)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
