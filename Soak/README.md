# The soak

Plays random but realistic orders of events against the app's own logic, for as long as it is given, and
reports the shortest orders after which a rule is broken. It runs on Linux, without a network, and is never part
of the iOS app: `project.yml` doesn't know it, and `Package.swift` adds it on Linux only.

## Running it

    Soak/build.sh                                             # prints the path of the program
    GlanceSoak run --seconds 600 --seed 1 --cores 4 --out DIR [--commit ID]
    GlanceSoak replay --id ID --out DIR                       # a finding of DIR/result.json, step by step
    GlanceSoak replay --seed S --out DIR                      # any situation, by its own seed

`run` ends with 0 also when it found something, with 1 when it couldn't run or write, and with 2 for wrong
options. It writes only in DIR: `result.json`, and `work/` while it runs. Shortening what was found last may
take up to 20 seconds longer than `--seconds`. Give `--commit` where there is no git; otherwise it asks git.

A seed says everything: the same `replay` gives the same story. A `run` with the same seed plays the same
situations in the same order, and how many it gets through depends on the machine. Use another seed every
night. A seed belongs to a build: after a change here or in the app, it can be another story.

`result.json`:

    app, commit, seconds, seed      "glance", and the seed of the run
    areas                           what was played
    situations                      how many, and situationsByArea for each
    findings                        at most 20
      id                            the same for the same rule broken by the same kinds of events
      area, rule                    what should always hold, in plain English
      steps                         the shortest order that breaks it, one line each, with the time
      expected, got
      seed                          the situation it was found in

## What it plays

- **Actions**: running, following output, finishing, failing, refused, two at once, started elsewhere,
  connection cut and resumed, stale list refreshes, and pinned actions on Home (`ActionsStore`).
- **Problems**: opening a problem, fixing it, "Working again" only after 15 seconds without trouble, trouble
  coming back, another problem opened meanwhile, refused fixes, and older servers (`ProblemStore`, `FixFollowUp`).
- **Ask**: questions, answers for an older or cancelled question, clear while waiting, error and retry,
  suggestions, and older servers (`AskStore`).
- **AI and background work**: switches turned on and off quickly, refused switches, stale reloads, lost answers,
  and older servers (`AIStore`, `BackgroundStore`, `BookPoolStore`).
- **Check-up**: decisions made quickly one after another, refused decisions, the list changing underneath,
  unseen tracking, and older servers (`CheckupStore`).
- **Services and Home**: restarts, stale lists, findings that come and go, SSE stream lines, routes, and
  changing the server address while answers are on the way (`ServicesStore`, `HistoryStore`, `Findings`,
  `StreamParser`, `Route`, `AppSettings`).

An order that breaks a rule is shortened to the fewest and plainest events before it is reported. A crash or
hang is a finding too.

## What the server models assume and what the soak can't see

Because the soak runs without a network, an in-memory `Net` harness replaces `APIClient.stand` and holds
in-flight requests so responses can arrive late, out of order, broken, or not at all:

- **Simulated time**: stores with injectable delays (`ActionsStore`, `ProblemStore`, `AIStore`) are driven with
  zero-duration task sleeps, while `FixFollowUp` and `ServicesStore.recentlyRestarted(_:now:)` are also driven
  directly with the soak's simulated clock.
- **What the soak can't see**: SwiftUI screens (`HomeView`, `RootView`, `ConnectedRoot`), `StatusStore` and
  `EventStream` (which use Darwin-only file protection and `URLSession.bytes` and are not in the Linux
  `Glance` target), `ServicesStore`'s hardcoded 1-second retry sleep on initial load failure, real HTTP/SSE
  sockets, iOS background refresh budgets, Keychain locks, or anything the rules don't say.
