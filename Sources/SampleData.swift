import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the made-up server knows. Names here are deliberately generic: the
/// screenshots of these screens are public.
enum SampleData {
    /// The samples were written around this moment; dates are moved so that it is now.
    private static let written = "2026-10-03T12:39:57Z"

    static func object(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(current(json).utf8))) as? [String: Any] ?? [:]
    }

    static func list(_ json: String) -> [[String: Any]] {
        (try? JSONSerialization.jsonObject(with: Data(current(json).utf8))) as? [[String: Any]] ?? []
    }

    private static func current(_ json: String) -> String {
        let shift = Date().timeIntervalSince(Date.iso8601Plain.date(from: written) ?? Date())
        var out = "", rest = json[...]
        while let hit = rest.range(of: #"20\d\d-\d\d-\d\dT[0-9:.]+Z"#, options: .regularExpression) {
            let text = String(rest[hit])
            let date = Date.iso8601WithFraction.date(from: text) ?? Date.iso8601Plain.date(from: text) ?? Date()
            out += rest[..<hit.lowerBound] + Date.iso8601Plain.string(from: date.addingTimeInterval(shift))
            rest = rest[hit.upperBound...]
        }
        return out + rest
    }

    static let actionsJSON = """
    {
      "actions": [
        {"id":"host-uptime","group":"Checks","label":"Check host agent","description":"Runs uptime on the host; proves the agent path works","kind":"command","confirm":false},
        {"id":"ai-use-gemini","group":"AI","label":"AI: use Gemini","kind":"http","confirm":false},
        {"id":"backup-now","group":"Backups","label":"Run backup now","description":"Full backup to both destinations","kind":"command","confirm":true},
        {"id":"backup-weekly-retry","group":"Backups","label":"Retry weekly backup","description":"Re-runs the weekly job","kind":"command","confirm":true},
        {"id":"filter-pause-5","group":"DNS filter","label":"Pause filtering 5 min","description":"Disables filtering, then it re-enables itself","kind":"http","confirm":false,"quick":true},
        {"id":"filter-pause-30","group":"DNS filter","label":"Pause filtering 30 min","kind":"http","confirm":true},
        {"id":"filter-resume","group":"DNS filter","label":"Resume filtering","kind":"http","confirm":false,"quick":true},
        {"id":"index-refresh","group":"Maintenance","label":"Refresh index","description":"Rebuild the search index","kind":"http","confirm":false},
        {"id":"restart-player","group":"Maintenance","label":"Restart player","kind":"command","confirm":true,"destructive":true}
      ]
    }
    """

    static let jobsJSON = """
    {
      "jobs": [
        {"id":"j3","action":"backup-now","state":"running","started_at":"2026-10-03T12:37:43Z","tail":["start backup on [/data]","scan finished in 4.1s: 81234 files","12.4% done, 2.1 GiB of 17.0 GiB","38.0% done, 6.5 GiB of 17.0 GiB","61.7% done, 10.5 GiB of 17.0 GiB"]},
        {"id":"j2","action":"index-refresh","state":"succeeded","started_at":"2026-10-03T12:21:02Z","ended_at":"2026-10-03T12:25:50Z","exit_code":0,"tail":["index rebuilt, 5120 entries"]},
        {"id":"j1","action":"backup-weekly-retry","state":"failed","started_at":"2026-10-02T19:02:00Z","ended_at":"2026-10-02T19:04:10Z","exit_code":1,"tail":["offsite: connection refused"]}
      ]
    }
    """

    static let appIcon = "iVBORw0KGgoAAAANSUhEUgAAAHgAAAB4CAMAAAAOusbgAAAAIGNIUk0AAHomAACAhAAA+gAAAIDoAAB1MAAA6mAAADqYAAAXcJy6UTwAAAA8UExURf6JPPyEPvl/P/BvQ/////Smk/KxrvfFvPCIcPfT0uRYSuuRkOZyb9tVZtxITtxhd80tVeBxge+3wMQbWnBBHScAAAABYktHRASPaNlRAAAAB3RJTUUH6gwfEggX4ilAXQAAACV0RVh0ZGF0ZTpjcmVhdGUAMjAyNi0xMi0zMVQxODowODoyMyswMDowMDVapN8AAAAldEVYdGRhdGU6bW9kaWZ5ADIwMjYtMTItMzFUMTg6MDg6MjMrMDA6MDBEBxxjAAAAKHRFWHRkYXRlOnRpbWVzdGFtcAAyMDI2LTEyLTMxVDE4OjA4OjIzKzAwOjAwExI9vAAAA5VJREFUaN7tleGyoyAMhRGirXhLvev7v+uOAhIQNCC2OzvmhwRyzMdRBxm7447/MpqmafB1Hs1ysL5Umir65kvBgpEqOq3/uuOGc85d7q4N92ZNRM+MoiHqlxrjXC9xbjOXozVvrKFn/k42OZI6RErvt97XMyGEWHbUNFwIbvN5ImapqaIxrtfrRL12PFf0kpa7vNENub1/HkO9fy9JzzVY2NDrNjc75W5mNxXX89UxRS8E0zu1YW7Gc2HrZhS+dpOH+kR/JoRArZzXdW5nsRoXm3yrj/dnghicKiTqyeDacYNv8L8Jhi+BW2i/AwY4YfkEuAU4YfkEGOCM5XJwt4C7z4MBTlkuBj8M+PFh8BNsPD8L7ldw/1GwM1xquRDcI3CZ5TIwNlxomUkp5ZykRpubVbEk4IfRaMFWH+1rwTIoSAeWNta8DcCDdPfF9JH+M1hP7aa3c+/GpQoQsSyiG5ep/ggsA7CU/nUd2w24lVJ4jrA+3p/J4Plv5uiRmytsQwQbRfpEf+bvK9wnIq83dRFwZ4URfbw/k34IuQnhr/1ALH6S+kR/JnPjEQU/cttkg+OGPcvXgPsEuL8YnDKcbTkX3CfBmZYzwU9Ix/NKMOzFheBhFzxcBwaoZjkL3B6A26vAcBQXgbtDcEdvlgF+HXIBXleAHwQw/V/BlPLmyg7B+t5hiSM4ODd9ltm8xpRypd28J4H7wz4m1WCFCkpvK1ynGdaW9/rYkelBLynl8nCdZhigP+ijVrBKgP11quHF8k6fNZgixfHZ4YLWkQgeMsBDRXCOYQBJaUkD5xgmWiaBKYcljlct8PHfwY+uEjjXMMkyBZxrmGSZAH5ncwHeNcDUwxJHXwFMPyxx/JwHlxgmWF7B42hGVJzz3yIuwG+klwfWwHF0o8n0TBVyl3+F7eUT9JWZBcQbRzOdx7zDEsdgMb4py8NgDfXK5YZXyyMmIDB6u6N7GXaX5YYBBoTEr1rPmPck0DtYxvzD0rNsn6J7u/qJmq/aJ6OZGvMPSxydCt6u+8zMx2WB4XjOMMAr/KyWZ+2Bw9DVPyfB3ZgOtlM7a1hbLgCXHZY4+iJwye8wjHcJ+LzhPctpcOnfwY/ffHAVLkDJx3Vp3OAbfINv8A2+wQTw5BanKaKsVdfjxGbZtIinyd6gMzutXJ8r42TAky1orVvxZzXqdhPM7dNJcX5FfQXjnSSjUt2q2PSluME3+Abf4OL4CxSU77TyuaRTAAAAAElFTkSuQmCC"

    static let appsJSON = """
    [
      {"id":"reader","name":"Reader","bundle_id":"com.example.reader","published":true,"install_url":"https://example.com/install/reader","state":{"tag":"v2.4.0","signed_at":"2026-10-02T09:10:00Z","size":48000000,"pinned":false}},
      {"id":"notes","name":"Notes","bundle_id":"com.example.notes","published":true,"state":null}
    ]
    """

    static let buildsJSON = """
    [
      {"selector":"tag:v2.4.0","label":"v2.4.0","kind":"release","date":"2026-10-02T09:00:00Z"},
      {"selector":"tag:v2.3.0","label":"v2.3.0","kind":"release","date":"2026-09-20T09:00:00Z"},
      {"selector":"run:991","label":"main 4f2a1c0","kind":"run","date":"2026-10-03T08:00:00Z"}
    ]
    """

    // No poster addresses: the placeholder is drawn from the title.
    static let watchNextJSON = """
    {
      "generatedAt": "2026-10-03T03:10:00Z",
      "model": "small-model",
      "refreshing": false,
      "library": [
        {"embyId":"1","title":"The Long Harbour","year":2021,"type":"Movie","poster":"","reason":"Slow-burn mystery like the two you finished this month, with the same patient camera and a lead who says very little until the last half hour.","overview":"A ferry pilot starts to doubt the story behind a wreck.","url":"https://example.com/1"},
        {"embyId":"2","title":"Northern Line","year":2019,"type":"Movie","poster":"","reason":"Short and tense."},
        {"embyId":"3","title":"Paper Gardens","year":2023,"type":"Series","poster":"","reason":"Gentle, one season."},
        {"embyId":"4","title":"Second Shift","year":2017,"type":"Movie","poster":"","reason":"Night-time drama."}
      ],
      "discover": [
        {"tmdbId":11,"mediaType":"tv","title":"Glasshouse","year":2024,"poster":"","overview":"A botanist returns to a failing nursery.","reason":"Small cast, one location, same writer as Paper Gardens."},
        {"tmdbId":12,"mediaType":"movie","title":"Afterimage","year":2022,"poster":"","overview":"A photographer loses a day.","reason":"Quiet science fiction."},
        {"tmdbId":13,"mediaType":"movie","title":"Dust Country","year":2018,"poster":"","overview":"Two brothers move a herd.","reason":"Slow western."}
      ]
    }
    """

    static let aiJSON = """
    {
      "provider": "gemini",
      "choices": [
        {"id":"gemini","label":"Gemini","available":true,"model":"fast-model","detail":"","today":271,"quota":[{"label":"5 hours","usedPercent":4,"resetsAt":"2026-10-03T15:18:07Z","background":{"percent":71,"answers":240,"others":31}},{"label":"Week","usedPercent":18,"resetsAt":"2026-10-06T09:00:00Z","background":{"percent":88,"answers":3120,"others":402}}]},
        {"id":"claude","label":"Claude","available":true,"model":"strong-model","detail":"","today":1,"quota":[{"label":"5 hours","usedPercent":62,"resetsAt":"2026-10-03T14:40:00Z"},{"label":"Week","usedPercent":91,"resetsAt":"2026-10-08T09:00:00Z"}]}
      ],
      "order": [
        {"key":"gemini/pro","label":"Gemini Pro","signedIn":true,"on":true,"inUse":true,"today":271,"quota":[{"label":"5 hours","usedPercent":4,"resetsAt":"2026-10-03T15:18:07Z"},{"label":"Week","usedPercent":18,"resetsAt":"2026-10-06T09:00:00Z"}]},
        {"key":"gemini/trial","label":"Gemini trial","signedIn":true,"on":false,"inUse":false,"today":0,"quota":[{"label":"5 hours","usedPercent":0,"resetsAt":null},{"label":"Week","usedPercent":37,"resetsAt":"2026-10-05T09:00:00Z"}]},
        {"key":"claude/plan","label":"Your Claude plan","signedIn":true,"on":true,"inUse":false,"today":1,"quota":[{"label":"5 hours","usedPercent":62,"resetsAt":"2026-10-03T14:40:00Z"},{"label":"Week","usedPercent":91,"resetsAt":"2026-10-08T09:00:00Z"}]},
        {"key":"gemini/pro-claude","label":"Claude in Gemini Pro","signedIn":true,"on":true,"inUse":false,"today":0,"quota":[{"label":"5 hours","usedPercent":2,"resetsAt":null},{"label":"Week","usedPercent":1,"resetsAt":null}]}
      ]
    }
    """

    static let backgroundJSON = """
    {
      "mode": "even",
      "state": "writing",
      "line": "Writing 2 at a time · 140 done in the last hour",
      "modes": [
        {"id":"off","name":"Off","detail":"Nothing is written ahead."},
        {"id":"easy","name":"Easy","detail":"Only while hardly anything else uses the limits."},
        {"id":"even","name":"Even","detail":"Spread out, so the limits last."},
        {"id":"wild","name":"Wild","detail":"Full speed until the limit is used up, and again after it resets."}
      ],
      "wildFor": [
        {"id":"1h","name":"1 hour"},
        {"id":"reset","name":"Until the 5-hour limit resets"},
        {"id":"stop","name":"Until I stop it"}
      ],
      "work": [
        {"id":"recaps","name":"Chapter recaps","detail":"What happened in each chapter, ready before you get there.","on":true,"canLead":true,"total":3120,"done":3120,"finished":true},
        {"id":"second","name":"Second reading","detail":"Reads the notes against the book again and corrects them.","on":true,"canLead":true,"total":3120,"done":1204,"failed":3,"finished":false},
        {"id":"spoilers","name":"Spoiler check","detail":"Takes out whatever the book has not told yet at that point.","on":true,"canLead":true,"total":3191,"done":88,"finished":false},
        {"id":"timeline","name":"Timeline","detail":"Puts events in order, for books that jump in time.","on":false,"canLead":true,"total":71,"done":12,"finished":false},
        {"id":"moods","name":"Moods and themes","detail":"For picking a book by mood.","on":false,"locked":true,"total":71,"done":40,"finished":false,"note":"Off in the settings of the books app"},
        {"id":"next","name":"What to read next","detail":"Ranks the unread books you have, once a day.","on":true,"total":0,"done":41,"finished":true}
      ]
    }
    """

    static let checkupJSON = """
    {
      "mode": "even",
      "modes": [
        {"id":"off","name":"Off","detail":"Nothing is looked at, asked or run."},
        {"id":"easy","name":"Easy","detail":"A few parts a day, only while the limits are hardly used."},
        {"id":"even","name":"Even","detail":"All day, from what everything else leaves over."},
        {"id":"wild","name":"Wild","detail":"As much as fits into the day. It stops when a limit is nearly used up."}
      ],
      "state": "asleep",
      "line": "Waits for tomorrow",
      "nextAt": "2026-10-04T01:00:00Z",
      "looked": 143,
      "total": 210,
      "notify": true,
      "night": {
        "startedAt": "2026-10-03T12:00:00Z",
        "running": false,
        "lines": ["9 parts looked at, 6 suspicions dropped on a second look", "1.2 million made-up situations of Tasks in 5 hours, 1 thing broke", "2 fixes tested", "3 new findings"],
        "parts": [{"app":"Tasks","area":"Reminders","found":1},{"app":"Reader","area":"Library","found":1},{"app":"Tasks","area":"Lists","found":0}],
        "troubles": []
      },
      "findings": [
        {"id":"s1","app":"Tasks","area":"Reminders","title":"Undoing one tick removes the one before it too","kind":"Lost data","serious":true,"state":"new","foundAt":"2026-10-03T12:20:00Z","hasFix":true},
        {"id":"f2","app":"Reader","area":"Library","title":"Sorting by author ignores books without one","kind":"Wrong result","serious":false,"state":"new","foundAt":"2026-10-03T12:10:00Z","hasFix":true},
        {"id":"f3","app":"Reader","area":"Search","title":"An empty search keeps spinning","kind":"Stuck screen","serious":false,"state":"new","foundAt":"2026-10-03T12:05:00Z","hasFix":false},
        {"id":"f4","app":"Tasks","area":"Lists","title":"A list named twice opens the first one","kind":"Wrong result","serious":false,"state":"done","foundAt":"2026-09-30T12:05:00Z","hasFix":true}
      ]
    }
    """

    static let checkupDetails = """
    {
      "s1": {
        "id":"s1",
        "what":"Ticking a reminder twice and undoing once leaves none ticked, so the list says it was never done.",
        "see":["Tick the same reminder twice","Undo the last tick","The first tick is gone as well"],
        "sure":"It happened: made-up events were played through the app's own logic, and this came out.",
        "fix":"Undo takes away the last tick only.",
        "tests":"Tests passed: a new test fails without this change and passes with it, and every test from before still passes.",
        "good":true,
        "patch":"diff --git a/Core/TickLog.swift b/Core/TickLog.swift\\n--- a/Core/TickLog.swift\\n+++ b/Core/TickLog.swift\\n@@ -12,5 +12,5 @@\\n     mutating func undo(_ name: String) {\\n-        ticks[name] = nil\\n+        ticks[name]?.removeLast()\\n     }\\n"
      },
      "f2": {
        "id":"f2",
        "what":"Books without an author are left out when the library is sorted by author, so they seem to be gone.",
        "see":["Open the library","Sort by author"],
        "sure":"Probably: a second look could not disprove it, but not every step could be checked.",
        "fix":"Books without an author go to the end.",
        "tests":"The tests fail with this change, so it needs another look before it is used.",
        "good":false,
        "patch":"diff --git a/Library/Sort.swift b/Library/Sort.swift\\n--- a/Library/Sort.swift\\n+++ b/Library/Sort.swift\\n@@ -3,2 +3,2 @@\\n-        books.filter { $0.author != nil }\\n+        books\\n         .sorted(by: author)\\n"
      },
      "f3": {"id":"f3","what":"Searching for nothing shows the turning wheel for ever.","see":["Open the search","Press search without typing"],"sure":"Quite sure: a second look went through every step and could not disprove it.","fix":"No small change was found that repairs this.","tests":"","good":false,"patch":""},
      "f4": {"id":"f4","what":"Two lists of one name both open the first.","see":[],"fix":"Lists are told apart by their number.","tests":"","good":false,"patch":""}
    }
    """

    static let buyAnswerJSON = """
    {"product":"Harbour Portable 4 TB hard disk","verdict":"wait","headline":"A decent disk for copies, but it costs about a third more than it did in autumn.",
     "price":{"now":"₹19,990, as shown","usual":"₹14,500 to ₹15,500","lowest":"₹11,999, Oct 2026","level":"high","note":"Two other shops have it for about ₹16,900. It fell below ₹13,000 in both of the last sales."},
     "good":["Needs no plug of its own","Quiet, and stays cool on a desk"],
     "complaints":["Gets slow after about 100 GB in one go. Many owners say so.","The cable socket comes loose after a year or two. A few reports.","The software that comes with it is not for Linux. It isn't needed."],
     "fit":"It works with your PC as it is. Your tablet can read it too, but needs a powered hub.",
     "others":[{"name":"Pier Desktop 8 TB","price":"₹21,500","why":"Twice the room for a little more, if it may stay on the desk."},{"name":"The same disk with 2 TB","price":"₹8,200","why":"Enough for copies of photos."}],
     "unknown":"The exact model number was not on the page, so the complaints may be about the older one.",
     "sources":[{"title":"Harbour Portable 4 TB, price over two years","url":"https://prices.example.com/harbour-4tb"},{"title":"One year with the Harbour Portable","url":"https://www.example.org/forum/harbour"}]}
    """

    static let buyJSON = """
    {"checks":[
      {"id":"b1","at":"2026-10-03T09:10:00Z","state":"done","title":"Lantern Desk Lamp","link":"https://shop.example.com/lamp","answer":
        {"product":"Lantern Desk Lamp","verdict":"buy","headline":"Well made, and as cheap as it has ever been.","price":{"now":"₹2,499","usual":"₹3,200","lowest":"₹2,449, Jul 2026","level":"low","note":""},
         "good":["Warm light that doesn't flicker"],"complaints":["The touch switch reacts to a cat."],"fit":"","others":[],"unknown":"","sources":[{"title":"Lantern lamp review","url":"https://www.example.org/lamp"}]}},
      {"id":"b2","at":"2026-10-01T18:00:00Z","state":"failed","title":"Something from shop.example.com","error":"No product could be made out. Share its page, or type its name."},
      {"id":"b3","at":"2026-09-20T12:00:00Z","state":"done","title":"Tern Wireless Headphones, second edition, midnight blue","answer":
        {"product":"Tern Wireless Headphones","verdict":"skip","headline":"The battery can't be replaced and lasts about two years.","price":{"now":"₹8,999","usual":"₹8,999","level":"normal"},"sources":[]}}
    ],"things":""}
    """

    static let historyJSON = """
    {
      "events": [
        {"at":"2026-10-03T10:35:00Z","kind":"service","name":"scraper","from":"fine","to":"broken"},
        {"at":"2026-10-02T21:14:00Z","kind":"service","name":"Emby","from":"broken","to":"fine"},
        {"at":"2026-10-02T21:08:00Z","kind":"service","name":"Emby","from":"fine","to":"broken"},
        {"at":"2026-10-01T03:20:00Z","kind":"backup","name":"weekly","from":"ok","to":"partial"},
        {"at":"2026-09-30T14:42:00Z","kind":"monitor","name":"dns","from":"down","to":"up"},
        {"at":"2026-09-30T14:38:00Z","kind":"monitor","name":"dns","from":"up","to":"down"},
        {"at":"2026-09-29T09:15:00Z","kind":"disk","name":"storage","from":"warning","to":"fine"},
        {"at":"2026-09-29T08:50:00Z","kind":"disk","name":"storage","from":"fine","to":"warning"},
        {"at":"2026-09-28T16:10:00Z","kind":"service","name":"notify","from":"broken","to":"fine"},
        {"at":"2026-09-28T16:04:00Z","kind":"service","name":"notify","from":"fine","to":"broken"}
      ]
    }
    """

    static let servicesJSON = """
    {
      "services": [
        {"name":"scraper","state":"running","health":"unhealthy","status":"Up 3 hours (unhealthy)","image":"scraper:latest","project":"scraper","created_at":"2026-10-03T08:00:00Z","cpu_percent":0.4,"mem_usage":212000000,"mem_limit":16600000000},
        {"name":"dns","state":"running","status":"Up 6 hours","image":"dns:latest","project":"dns","created_at":"2026-10-03T05:30:00Z","cpu_percent":1.2,"mem_usage":96000000,"mem_limit":16600000000},
        {"name":"auth-server-1","state":"running","health":"healthy","status":"Up 6 hours (healthy)","image":"auth:1.2","project":"auth","created_at":"2026-10-03T05:30:00Z","cpu_percent":0.7,"mem_usage":821000000,"mem_limit":16600000000},
        {"name":"photos-server","state":"running","health":"healthy","status":"Up 6 hours (healthy)","image":"photos-server:1.0","project":"photos","created_at":"2026-10-03T05:30:00Z","cpu_percent":0.1,"mem_usage":853000000,"mem_limit":16600000000},
        {"name":"library","state":"running","health":"healthy","status":"Up 6 hours (healthy)","image":"library:latest","project":"library","created_at":"2026-10-03T05:30:00Z","cpu_percent":0.7,"mem_usage":473000000,"mem_limit":16600000000},
        {"name":"photos-machine-learning-worker-with-a-long-name-1","state":"running","status":"Up 6 hours","image":"registry.example.com/photos/machine-learning:release-v2.7.5-openvino","project":"photos","created_at":"2026-10-03T05:30:00Z","cpu_percent":0.0,"mem_usage":412000000,"mem_limit":16600000000},
        {"name":"notify","state":"running","status":"Up 6 hours","image":"notify:latest","project":"notify","created_at":"2026-10-03T05:30:00Z","cpu_percent":0.0,"mem_usage":18000000,"mem_limit":16600000000},
        {"name":"monitor","state":"running","health":"healthy","status":"Up 6 hours (healthy)","image":"monitor:1","project":"monitor","created_at":"2026-10-03T05:30:00Z","cpu_percent":0.3,"mem_usage":158000000,"mem_limit":16600000000},
        {"name":"api","state":"running","status":"Up 2 minutes","image":"api:local","project":"api","created_at":"2026-10-03T17:35:00Z","cpu_percent":0.2,"mem_usage":64000000,"mem_limit":16600000000}
      ]
    }
    """

    static let json = """
    {
      "generated_at": "2026-10-03T12:39:57.123Z",
      "backup": {
        "last": {
          "job": "daily",
          "started_at": "2026-10-02T22:00:01Z",
          "duration_s": 315,
          "result": "ok",
          "snapshot_id": "c676dd4b",
          "destinations": {"nas": "ok", "offsite": "ok"},
          "added_primary": "236.719 MiB",
          "added_b2": "237.222 MiB"
        },
        "jobs": [
          {"job":"daily","started_at":"2026-10-02T22:00:01Z","duration_s":315,"result":"ok","snapshot_id":"c676dd4b","destinations":{"nas":"ok","offsite":"ok"}},
          {"job":"weekly","started_at":"2026-10-01T03:00:02Z","duration_s":1180,"result":"partial","snapshot_id":"7f21ac90","destinations":{"proton":"ok","b2":"failed"}}
        ],
        "history": [
          {"job":"weekly","started_at":"2026-09-24T03:00:02Z","duration_s":1102,"result":"ok","snapshot_id":"51b0e2aa","destinations":{"nas":"ok","offsite":"ok"}},
          {"job":"daily","started_at":"2026-09-30T22:00:01Z","duration_s":419,"result":"ok","snapshot_id":"d9e6a09f","destinations":{"nas":"ok","offsite":"ok"}},
          {"job":"weekly","started_at":"2026-10-01T03:00:02Z","duration_s":1180,"result":"partial","snapshot_id":"7f21ac90","destinations":{"proton":"ok","b2":"failed"}},
          {"job":"daily","started_at":"2026-10-02T22:00:01Z","duration_s":315,"result":"ok","snapshot_id":"c676dd4b","destinations":{"nas":"ok","offsite":"ok"}}
        ],
        "next_run": "2026-10-03T22:00:00Z"
      },
      "services": {
        "total": 42,
        "running": 41,
        "degraded": [
          {"name": "scraper", "state": "running", "health": "unhealthy", "status": "Up 3 hours (unhealthy)"}
        ]
      },
      "uptime": {
        "total": 18,
        "up": 17,
        "monitors": [
          {"name":"gateway","up":true,"state":"up"},
          {"name":"scraper","up":false,"state":"down"}
        ]
      },
      "renewals": {
        "items": [
          {"id":1,"name":"Storage plan","price":"749","currency":"EUR","symbol":"€","due":"2026-10-18T00:00:00Z","link":"https://example.com/?subscription=1"},
          {"id":2,"name":"Video service","price":"4.99","currency":"USD","symbol":"$","due":"2026-10-15T00:00:00Z","link":"https://example.com/?subscription=2"}
        ]
      },
      "hosts": [
        {"name":"host","status":"up","cpu_percent":23.6,"mem_percent":52.3,"disk_percent":34.9,"uptime_s":186400,"load1":0.39,"temp_c":47}
      ],
      "system": {
        "uptime_s": 186400,
        "load1": 0.39,
        "load5": 1.10,
        "mem_total": 16600000000,
        "mem_used": 7300000000,
        "disks": [
          {"mount": "root", "size": 211000000000, "free": 138000000000},
          {"mount": "storage", "size": 528000000000, "free": 328000000000}
        ]
      }
    }
    """
}
