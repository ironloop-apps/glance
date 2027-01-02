import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The home server, made up: it keeps state, takes its time and sometimes refuses,
/// so a test presses the same buttons and runs the same code as a person at home.
actor SampleServer {
    static let shared = SampleServer()

    typealias Object = [String: Any]

    private var broken: Set<String> = ["scraper"]
    private var jobs: [Object]
    /// Runs in flight: when they end, and how.
    private var ends: [String: (at: Date, ok: Bool)] = [:]
    private var made = 0
    private var ai = SampleData.object(SampleData.aiJSON)
    private var background = SampleData.object(SampleData.backgroundJSON)
    private var checkup = SampleData.object(SampleData.checkupJSON)
    private var bookPool = false
    private var buys = SampleData.object(SampleData.buyJSON)["checks"] as? [Object] ?? []
    private var buyThings = "Desktop PC with Linux\nA phone and a tablet"
    private var buyDone = Date.distantPast
    private var buyAsked = false
    private var photoKeep: [String: Int] = [:]
    private var watch = SampleData.object(SampleData.watchNextJSON)
    private var picksDone: Date?
    private var filterPaused = false
    private var signing: [String: Date] = [:]
    private var scraperStartingUntil: Date?

    init() {
        jobs = SampleData.object(SampleData.jobsJSON)["jobs"] as? [Object] ?? []
        if SampleMode.has("healthy") { broken = [] }
        if SampleMode.has("empty") {
            watch["library"] = [Object]()
            watch["discover"] = [Object]()
        }
        // one run is under way, as when it was started from somewhere else
        if SampleMode.has("running") {
            ends["j3"] = (Date().addingTimeInterval(12), true)
        } else {
            jobs.removeAll { $0["state"] as? String == "running" }
        }
    }

    func answer(_ request: URLRequest) async throws -> (Data, Int) {
        if SampleMode.has("offline") { throw APIError.transport("The request timed out.") }
        let path = request.url?.path ?? ""
        let parts = path.split(separator: "/").map(String.init)
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? Object } ?? [:]
        try await pause(0.15)

        switch (request.httpMethod ?? "GET", path) {
        case ("GET", "/api/v1/status"): return json(status())
        case ("GET", "/api/v1/services"): return json(["services": services()])
        case ("POST", _) where path.hasSuffix("/restart"):
            try await pause(2)
            if parts[3] == "library" { return text(502, "docker: no answer within 10s") }
            broken.remove(parts[3])
            if parts[3] == "scraper" {
                scraperStartingUntil = Date().addingTimeInterval(4.5)
            }
            return (Data(), 204)
        case ("GET", "/api/v1/actions"): return json(["actions": actions()])
        case ("POST", _) where path.hasPrefix("/api/v1/actions/"): return try await run(parts[3])
        case ("GET", "/api/v1/jobs"):
            settle()
            return json(["jobs": jobs])
        case ("GET", _) where path.hasPrefix("/api/v1/jobs/"):
            settle()
            guard let job = jobs.first(where: { $0["id"] as? String == parts[3] }) else { return text(404, "unknown job") }
            return json(job)
        case ("GET", "/api/v1/ai"): return json(ai)
        case ("POST", "/api/v1/ai/order"):
            try await pause(0.8)
            let list = ai["order"] as? [Object] ?? []
            ai["order"] = (body["order"] as? [String] ?? []).compactMap { key in list.first { $0["key"] as? String == key } }
            markAnswering()
            return json(ai)
        case ("POST", "/api/v1/ai/account"):
            try await pause(0.8)
            let key = "\(body["provider"] ?? "")/\(body["account"] ?? "")"
            // this one it can't switch
            if key == "claude/plan" { return json(["error": "Couldn't save that. Nothing was changed."], code: 500) }
            ai["order"] = (ai["order"] as? [Object] ?? []).map { account in
                account["key"] as? String == key ? account.merging(["on": body["on"] ?? true]) { $1 } : account
            }
            markAnswering()
            return json(ai)
        case (_, "/api/v1/ai/background") where SampleMode.has("older"): return text(404, "404 page not found")
        case ("GET", "/api/v1/ai/background"): return json(background)
        case ("POST", "/api/v1/ai/background"):
            try await pause(0.5)
            // this one it can't change
            if body["work"] as? String == "timeline" { return json(["error": "the book server is not answering"], code: 502) }
            changeBackground(body)
            return json(background)
        case (_, "/api/v1/bookpool") where SampleMode.has("older"): return text(404, "404 page not found")
        case (_, "/api/v1/bookpool"):
            if let on = body["on"] as? Bool {
                try await pause(0.5)
                bookPool = on
            }
            return json(["on": bookPool, "count": 9412, "line": bookPool ? "9,412 novels to choose from" : "Off, 9,412 novels kept"])
        case ("GET", "/api/v1/capture/targets"):
            return json(["targets": [["id": "zipline", "label": "Zipline", "accepts": "file"], ["id": "memos", "label": "Memos", "accepts": "text"]]])
        case ("POST", "/api/v1/capture/look"):
            try await pause(0.6)
            return json(["suggestions": look(body)])
        case ("POST", _) where path.hasPrefix("/api/v1/capture/"):
            try await pause(1.5)
            return parts[3] == "book"
                ? json(["target": "book", "ok": false, "detail": "Couldn't add the book. The file may be damaged."], code: 502)
                : json(["target": parts[3], "ok": true])
        case (_, _) where path.hasPrefix("/api/v1/buy"): return try await buy(request.httpMethod ?? "GET", parts, body)
        case (_, _) where path.hasPrefix("/api/v1/darkroom"): return try await photos(request.httpMethod ?? "GET", parts, body)
        case (_, _) where path.hasPrefix("/api/v1/checkup"): return try await checkup(request.httpMethod ?? "GET", parts, body)
        case (_, _) where path.hasPrefix("/api/v1/house/"): return try await homeFeature(request.httpMethod ?? "GET", request: request, path: path, body: body)
        default:
            return try await more(request.httpMethod ?? "GET", path, parts, body)
        }
    }

    private func photos(_ method: String, _ parts: [String], _ body: Object) async throws -> (Data, Int) {
        if SampleMode.has("older") { return text(404, "404 page not found") }
        if parts.count > 4, parts[3] == "photo" { return (SamplePhoto.data(parts[4]), 200) }
        if parts.count > 4, parts[3] == "series" {
            try await pause(0.3)
            photoKeep[parts[4]] = method == "PUT" ? (body["keep"] as? [String])?.count ?? 1 : nil
        }
        let sizes = [4, 2, 3]
        let all: [Object] = sizes.indices.map { n in
            let list: [Object] = (0..<sizes[n]).map { i in
                var p: Object = ["id": "s\(n)p\(i)", "size": 4_200_000, "faces": n == 1 ? [] : [[0.42, 0.28, 0.58, 0.48]]]
                if i != 1 { p["note"] = i == 0 ? "Faces softer" : "Faces blurred" }
                return p
            }
            return ["id": "s\(n)", "taken": "2026-08-1\(n)T17:30:00Z", "best": "s\(n)p1", "sure": n != 1, "photos": list]
        }
        let open = all.filter { photoKeep[$0["id"] as? String ?? ""] == nil }
        let spares = sizes.indices.reduce(0) { sum, n in sum + (photoKeep["s\(n)"].map { sizes[n] - $0 } ?? 0) }
        return json(["left": open.count, "done": photoKeep.count, "spares": spares, "spareSize": spares * 4_200_000, "series": open])
    }

    private func buy(_ method: String, _ parts: [String], _ body: Object) async throws -> (Data, Int) {
        if SampleMode.has("older") { return text(404, "404 page not found") }
        try await pause(0.4)
        for i in buys.indices where buys[i]["state"] as? String == "working" && Date() >= buyDone {
            let fails = (buys[i]["title"] as? String ?? "").contains("nothing")
            buys[i]["state"] = fails ? "failed" : "done"
            if fails {
                buys[i]["error"] = "No product could be made out. Share its page, or type its name."
            } else {
                buys[i]["title"] = "Harbour Portable 4 TB"
                buys[i]["answer"] = SampleData.object(SampleData.buyAnswerJSON)
            }
        }
        let id = parts.count > 3 ? parts[3] : ""
        let index = buys.firstIndex { $0["id"] as? String == id }
        switch (method, parts.count) {
        case ("GET", 3): return json(["checks": SampleMode.has("empty") && !buyAsked ? [] : buys, "things": buyThings])
        case ("PUT", 4):
            buyThings = body["things"] as? String ?? ""
            return json(["ok": true])
        case ("POST", 3):
            let words = body["text"] as? String ?? "A picture"
            if words.contains("error") { return json(["error": "Several are being looked at already. Wait for one of them."], code: 400) }
            buyAsked = true
            buyDone = Date().addingTimeInterval(4)
            buys.insert(["id": "new\(buys.count)", "at": Date.iso8601Plain.string(from: Date()), "state": "working", "title": words,
                         "link": body["url"] as? String ?? ""], at: 0)
            return json(buys[0], code: 202)
        case ("POST", 5):
            guard let index else { return json(["error": "this one is gone"], code: 404) }
            buyDone = Date().addingTimeInterval(4)
            buys[index]["state"] = "working"
            return json(buys[index], code: 202)
        case ("DELETE", 4):
            if let index { buys.remove(at: index) }
            return json(["ok": true])
        default: return text(404, "404 page not found")
        }
    }

    private func look(_ body: Object) -> [Object] {
        let link = body["url"] as? String ?? ""
        if link.contains("royalroad") {
            return [["id": "novel", "label": "Add to your library", "title": "The Lamp at the End of the Very Long Harbour Road", "detail": "Royal Road", "icon": "books.vertical"]]
        }
        if link.contains("amazon") {
            return [["id": "buy", "label": "Should I buy this?", "detail": "Price, complaints, and if it fits", "icon": "cart"],
                    ["id": "note", "label": "Note or to-do", "detail": "Ironloop", "icon": "checklist"]]
        }
        if link.contains("imdb") {
            return [["id": "watch", "label": "Already on Emby", "title": "The Film", "detail": "Film, 1999", "icon": "film", "done": true]]
        }
        guard (body["filename"] as? String ?? "").hasSuffix(".epub") else { return [] }
        return [["id": "book", "label": "Add to your books", "title": "The Long Harbour", "icon": "book.closed"]]
    }

    private func more(_ method: String, _ path: String, _ parts: [String], _ body: Object) async throws -> (Data, Int) {
        switch (method, path) {
        case ("GET", "/api/v1/watch-next"):
            if let done = picksDone {
                watch["refreshing"] = Date() < done
                if Date() >= done {
                    watch["generatedAt"] = Date.iso8601Plain.string(from: Date())
                    picksDone = nil
                }
            }
            return json(watch)
        case ("POST", "/api/v1/watch-next/refresh"):
            picksDone = Date().addingTimeInterval(6)
            watch["refreshing"] = true
            return json(["refreshing": true, "started": true], code: 202)
        case ("POST", "/api/v1/watch-next/dismiss"):
            if body["embyId"] as? String == "4" { return text(502, "the list could not be saved") }
            for (list, key) in [("library", "embyId"), ("discover", "tmdbId")] {
                watch[list] = (watch[list] as? [Object] ?? []).filter { "\($0[key] ?? "")" != "\(body[key] ?? "-")" }
            }
            return (Data(), 204)
        case ("POST", "/api/v1/watch-next/request"):
            try await pause(1)
            // somebody else asked for this one already
            if "\(body["tmdbId"] ?? "")" == "11" { return text(409, "already requested") }
            return "\(body["tmdbId"] ?? "")" == "12" ? text(502, "request failed") : json(["status": "requested"])
        case ("GET", "/api/apps"): return json(SampleData.list(SampleData.appsJSON))
        case ("GET", _) where path.hasSuffix("/icon"):
            return (Data(base64Encoded: SampleData.appIcon) ?? Data(), 200)
        case ("GET", _) where path.hasSuffix("/builds"): return json(SampleData.list(SampleData.buildsJSON))
        case ("POST", _) where path.hasPrefix("/api/apps/"):
            signing[parts[2]] = Date().addingTimeInterval(3)
            return json(["id": parts[2], "app": parts[2], "state": "running", "changed": false])
        case ("GET", _) where path.hasPrefix("/api/jobs/"):
            let running = signing[parts[2]].map { Date() < $0 } ?? false
            return json(["id": parts[2], "app": parts[2], "state": running ? "running" : "done", "changed": !running])
        default: return text(404, "not here")
        }
    }

    private func homeFeature(_ method: String, request: URLRequest, path: String, body: Object) async throws -> (Data, Int) {
        if SampleMode.has("older") { return text(404, "404 page not found") }
        switch (method, path) {
        case ("GET", "/api/v1/house/history"):
            if SampleMode.has("empty") { return json(["events": [Object]()]) }
            return json(SampleData.object(SampleData.historyJSON))
        case ("GET", "/api/v1/house/problem"):
            let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
            let kind = items.first(where: { $0.name == "kind" })?.value ?? ""
            let name = items.first(where: { $0.name == "name" })?.value ?? ""
            return problemAnswer(kind: kind, name: name)
        case ("POST", "/api/v1/house/ask"):
            try await pause(0.9)
            let q = (body["question"] as? String ?? "").lowercased()
            if q.contains("busy") {
                return json(["error": "Another question is already being answered."], code: 429)
            }
            if q.contains("error") || q.contains("fail") {
                return json(["error": "The assistant could not answer right now."], code: 502)
            }
            let now = Date.iso8601Plain.string(from: Date())
            if q.contains("backup") {
                return json([
                    "answer": "Yes. The daily backup finished to both NAS and offsite. The weekly backup missed B2 earlier this week.",
                    "about": [["kind": "backup", "name": "weekly", "title": "Weekly backup is incomplete"]],
                    "checked": ["Backups"],
                    "at": now,
                    "by": "Gemini",
                ])
            }
            return json([
                "answer": "scraper timed out on its health probe on port 8080, and the weekly backup missed B2 earlier this week. Everything else is healthy.",
                "about": [
                    ["kind": "service", "name": "scraper", "title": "scraper"],
                    ["kind": "backup", "name": "weekly", "title": "Weekly backup is incomplete"],
                ],
                "checked": ["Services", "Backups"],
                "at": now,
                "by": "Gemini",
            ])
        default:
            return text(404, "not here")
        }
    }

    private func problemAnswer(kind: String, name: String) -> (Data, Int) {
        let twoHoursAgo = Date.iso8601Plain.string(from: Date().addingTimeInterval(-7200))
        let yesterday = Date.iso8601Plain.string(from: Date().addingTimeInterval(-86_400))
        switch (kind, name) {
        case ("service", "scraper"):
            if broken.contains("scraper") {
                return json([
                    "kind": "service",
                    "name": "scraper",
                    "state": "broken",
                    "title": "scraper is unhealthy",
                    "cause": "The health check timed out after the worker stopped answering on port 8080.",
                    "confidence": "sure",
                    "since": twoHoursAgo,
                    "times_this_week": 3,
                    "checked": [
                        ["label": "Container", "value": "Running for 3 hours"],
                        ["label": "Health probe", "value": "Timed out after 5s"],
                        ["label": "Memory", "value": "212 MB of 16.6 GB"],
                    ],
                    "log": [
                        "12:38:01 WARN worker queue stalled (depth 42)",
                        "12:38:31 ERROR health probe timeout after 5000ms",
                        "12:39:01 ERROR health probe timeout after 5000ms",
                    ],
                    "fixes": [
                        ["service": "scraper", "label": "Restart scraper", "detail": "Stops scraper briefly and starts a fresh container.", "recommended": true, "confirm": true],
                        ["action": "index-refresh", "label": "Refresh index", "detail": "Rebuilds the search index if the queue is stuck.", "recommended": false, "confirm": false],
                    ],
                    "advice": "If it keeps stalling this week, check whether a large feed was added.",
                ])
            }
            if let until = scraperStartingUntil, Date() < until {
                return json([
                    "kind": "service",
                    "name": "scraper",
                    "state": "warning",
                    "title": "scraper is starting",
                    "cause": "The container restarted and is still starting up.",
                    "confidence": "sure",
                    "since": twoHoursAgo,
                    "times_this_week": 3,
                    "checked": [["label": "Container", "value": "Starting"]],
                    "log": [],
                    "fixes": [],
                ])
            }
            return json([
                "kind": "service",
                "name": "scraper",
                "state": "fine",
                "title": "scraper is healthy",
                "cause": "scraper is running and passing its health check.",
                "confidence": "sure",
                "since": twoHoursAgo,
                "times_this_week": 3,
                "checked": [
                    ["label": "Container", "value": "Running"],
                    ["label": "Health probe", "value": "Passing"],
                ],
                "log": [],
                "fixes": [],
            ])
        case ("backup", "weekly"):
            if SampleMode.has("healthy") {
                return json([
                    "kind": "backup",
                    "name": "weekly",
                    "state": "fine",
                    "title": "Weekly backup is fine",
                    "cause": "Both destinations finished cleanly.",
                    "confidence": "sure",
                    "checked": [["label": "NAS copy", "value": "Succeeded"], ["label": "B2 copy", "value": "Succeeded"]],
                    "log": [],
                    "fixes": [],
                ])
            }
            return json([
                "kind": "backup",
                "name": "weekly",
                "state": "broken",
                "title": "Weekly backup is incomplete",
                "cause": "The offsite B2 upload stopped partway through without reporting a specific error.",
                "confidence": "unknown",
                "since": yesterday,
                "times_this_week": 2,
                "checked": [
                    ["label": "NAS copy", "value": "Succeeded"],
                    ["label": "B2 copy", "value": "Failed"],
                    ["label": "Snapshot", "value": "7f21ac90"],
                ],
                "log": [
                    "03:18:10 nas: snapshot 7f21ac90 saved",
                    "03:19:42 b2: upload interrupted before closing",
                ],
                "fixes": [
                    ["action": "backup-weekly-retry", "label": "Retry weekly backup", "detail": "Runs the weekly backup job again.", "recommended": true, "confirm": true],
                ],
                "advice": "Wait a few minutes and retry the job once offsite storage is reachable.",
            ])
        default:
            if name == "missing" { return json(["error": "No such problem."], code: 404) }
            return json([
                "kind": kind,
                "name": name,
                "state": "fine",
                "title": "\(name) is fine",
                "cause": "No trouble found.",
                "confidence": "sure",
                "checked": [["label": "Status", "value": "Normal"]],
                "log": [],
                "fixes": [],
            ])
        }
    }

    private func checkup(_ method: String, _ parts: [String], _ body: Object) async throws -> (Data, Int) {
        if SampleMode.has("older") { return text(404, "404 page not found") }
        guard method == "POST" else {
            guard parts.count > 3 else { return json(checkup) }
            guard let detail = SampleData.object(SampleData.checkupDetails)[parts[3]] else { return json(["error": "this finding is no longer there"], code: 410) }
            return json(detail)
        }
        try await pause(0.5)
        if let mode = body["mode"] as? String {
            checkup["mode"] = mode
            (checkup["state"], checkup["line"]) = mode == "off" ? ("off", "Your apps are not being looked at") : ("asleep", "Waits for tomorrow")
            checkup["nextAt"] = mode == "off" ? nil : Date.iso8601Plain.string(from: Date().addingTimeInterval(6 * 3600))
        }
        if let notify = body["notify"] { checkup["notify"] = notify }
        if let id = body["finding"] as? String, let want = body["want"] as? String {
            // this one it can't change
            if id == "f3" { return json(["error": "the list could not be saved"], code: 502) }
            checkup["findings"] = (checkup["findings"] as? [Object] ?? []).map { finding -> Object in
                guard finding["id"] as? String == id else { return finding }
                return finding.merging(["state": ["yes": "wanted", "no": "notWanted"][want] ?? "new"]) { $1 }
            }
        }
        return json(checkup)
    }

    // MARK: State

    /// The first account that is on answers.
    private func markAnswering() {
        var found = false
        ai["order"] = (ai["order"] as? [Object] ?? []).map { account in
            let answers = !found && account["on"] as? Bool == true
            found = found || answers
            return account.merging(["inUse": answers]) { $1 }
        }
    }

    private func changeBackground(_ change: Object) {
        if let mode = change["mode"] as? String {
            background["modeBefore"] = mode == "wild" ? background["mode"] : nil
            background["until"] = change["for"] as? String == "1h" ? Date.iso8601Plain.string(from: Date().addingTimeInterval(3600)) : nil
            background["mode"] = mode
            let now = ["off": ("off", "Nothing is written ahead"), "easy": ("waiting", "Waiting: the limits are in use"),
                       "wild": ("writing", "Writing 14 at a time · 140 done in the last hour")]
            (background["state"], background["line"]) = now[mode] ?? ("writing", "Writing 2 at a time · 140 done in the last hour")
        }
        background["work"] = (background["work"] as? [Object] ?? []).map { kind -> Object in
            var kind = kind
            let id = kind["id"] as? String
            if change["work"] as? String == id { kind["on"] = change["on"] }
            if let first = change["first"] as? String { kind["first"] = first == id }
            return kind
        }
    }

    private func status() -> Object {
        var out = SampleData.object(SampleData.json)
        out["generated_at"] = Date.iso8601Plain.string(from: Date())
        var services = out["services"] as? Object ?? [:]
        services["degraded"] = self.services().filter { $0["health"] as? String == "unhealthy" }
        services["running"] = 42 - broken.count
        out["services"] = services
        var uptime = out["uptime"] as? Object ?? [:]
        uptime["up"] = 18 - broken.count
        uptime["monitors"] = (uptime["monitors"] as? [Object] ?? []).map { monitor -> Object in
            let up = !broken.contains(monitor["name"] as? String ?? "")
            return monitor.merging(["up": up, "state": up ? "up" : "down"]) { $1 }
        }
        out["uptime"] = uptime
        if SampleMode.has("healthy"), var backup = out["backup"] as? Object {
            backup["jobs"] = (backup["jobs"] as? [Object] ?? []).map {
                $0.merging(["result": "ok", "destinations": ["nas": "ok", "offsite": "ok"]]) { $1 }
            }
            out["backup"] = backup
        }
        return out
    }

    private func actions() -> [Object] {
        (SampleData.object(SampleData.actionsJSON)["actions"] as? [Object] ?? []).map { action in
            let id = action["id"] as? String ?? ""
            guard id.hasPrefix("filter-") else { return action }
            return action.merging(["available": id == "filter-resume" ? filterPaused : !filterPaused]) { $1 }
        }
    }

    private func services() -> [Object] {
        (SampleData.object(SampleData.servicesJSON)["services"] as? [Object] ?? []).map { service in
            guard service["name"] as? String == "scraper", !broken.contains("scraper") else { return service }
            return service.merging(["health": "healthy", "status": "Up 4 seconds (healthy)"]) { $1 }
        }
    }

    private func run(_ id: String) async throws -> (Data, Int) {
        try await pause(0.4)
        if id == "index-refresh" { return text(502, "host agent unreachable: connection refused") }
        made += 1
        let job: Object = ["id": "n\(made)", "action": id, "state": "running",
                           "started_at": Date.iso8601Plain.string(from: Date()), "tail": ["starting \(id)"] + (id == "backup-now" ? (1...40).map { "copied part \($0) of 40 to nas and offsite" } : [])]
        jobs.insert(job, at: 0)
        ends["n\(made)"] = (Date().addingTimeInterval(id == "backup-now" ? 10 : 4), id != "backup-weekly-retry")
        return json(job)
    }

    /// Brings every run up to now: more output while it goes, then its end.
    private func settle() {
        for i in jobs.indices {
            guard let id = jobs[i]["id"] as? String, let end = ends[id], jobs[i]["state"] as? String == "running" else { continue }
            var tail = jobs[i]["tail"] as? [String] ?? []
            if Date() < end.at {
                tail.append("step \(tail.filter { $0.hasPrefix("step") }.count + 1) done")
            } else {
                tail.append(end.ok ? "all done" : "offsite: connection refused")
                jobs[i]["state"] = end.ok ? "succeeded" : "failed"
                if !end.ok { jobs[i]["error"] = "exit status 1: the offsite copy stopped after 3 tries because the connection was refused, so only the nas has this week's data; run it again once offsite answers" }
                jobs[i]["exit_code"] = end.ok ? 0 : 1
                if let action = jobs[i]["action"] as? String, action.hasPrefix("filter-") { filterPaused = action != "filter-resume" }
                jobs[i]["ended_at"] = Date.iso8601Plain.string(from: end.at)
            }
            jobs[i]["tail"] = tail
        }
    }

    // MARK: Answers

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func json(_ value: Any, code: Int = 200) -> (Data, Int) {
        ((try? JSONSerialization.data(withJSONObject: value)) ?? Data(), code)
    }

    private func text(_ code: Int, _ words: String) -> (Data, Int) { (Data((words + "\n").utf8), code) }
}
