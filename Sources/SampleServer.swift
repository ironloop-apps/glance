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
    private var watch = SampleData.object(SampleData.watchNextJSON)
    private var picksDone: Date?
    private var filterPaused = false
    private var signing: [String: Date] = [:]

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
        case ("POST", "/api/v1/ai/provider"):
            try await pause(3)
            guard body["provider"] as? String != "claude" else {
                return json(["error": "the test question timed out"], code: 409)
            }
            ai["provider"] = body["provider"]
            return json(ai)
        case ("POST", "/api/v1/ai/account"):
            try await pause(0.8)
            // this one it can't switch
            if body["account"] as? String == "pro" { return json(["error": "Couldn't save the switch. Nothing was changed."], code: 500) }
            ai["choices"] = (ai["choices"] as? [Object] ?? []).map { choice in
                var choice = choice
                choice["accounts"] = (choice["accounts"] as? [Object])?.map { account in
                    account["id"] as? String == body["account"] as? String ? account.merging(["on": body["on"] ?? true]) { $1 } : account
                }
                return choice
            }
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
        case (_, _) where path.hasPrefix("/api/v1/checkup"): return try await checkup(request.httpMethod ?? "GET", parts, body)
        default:
            return try await more(request.httpMethod ?? "GET", path, parts, body)
        }
    }

    private func look(_ body: Object) -> [Object] {
        let link = body["url"] as? String ?? ""
        if link.contains("royalroad") {
            return [["id": "novel", "label": "Add to your library", "title": "The Lamp at the End of the Very Long Harbour Road", "detail": "Royal Road", "icon": "books.vertical"]]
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
            (checkup["state"], checkup["line"]) = mode == "off" ? ("off", "Your apps are not being looked at") : ("asleep", "Waits for the night")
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
