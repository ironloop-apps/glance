# Homelab Glance (iOS)

An iOS client for self-hosted services: what is broken, the actions to fix or run things,
what to watch tonight, and which AI answers at home.

## Build

No `.xcodeproj` is committed: `project.yml` is the source of truth and XcodeGen generates
the project.

- `swift test` runs the logic tests on any desktop.
- A push to `test/<name>` builds the app and presses every button on an iPhone and an iPad
  simulator; the screenshots are a run artifact.
- A push to `main` does the same, then publishes an unsigned `Glance.ipa` as a release.

`--sample` at launch runs the app against a made-up server inside it (`Sources/SampleServer.swift`),
so nothing real is needed to try it: `--sample --with offline`, `setup`, `healthy`, `empty`, `running`.

Nothing in this repository names a real server, service or person; keep it so.

## Status

See [docs/STATUS.md](docs/STATUS.md).
