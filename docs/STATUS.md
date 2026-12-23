# Status

## Screens

Four tabs; the reasons are in [redesign.md](redesign.md).

- **Home**: the title is the verdict ("All good", "2 problems", "Can't reach home"). Problems
  with their fix, notes, quick actions, then Services, Backups, Server and Renewals, each with
  its own screen. Live over SSE while the app is in front; the last status is saved, so a
  launch offline shows it, dimmed and dated. The rules are in `Findings.swift`.
- **Actions**: allowlisted actions by group, search, recent runs, and app installs under
  "Apps". Swiping one right, or touching and holding it, puts it on Home.
- **Watch**: one pick for tonight, then the library and what could be requested.
- **AI**: which provider answers for every app at home, quota per provider, switching.
  Uses `GET /api/v1/ai` and `POST /api/v1/ai/provider`.
- **Settings**: from the gear on Home.

A running action, or the result it just had, is in the bar above the tabs on every tab
(iOS 26.1 and later). Links `glance://action/<id>` only ask; they never run anything.

## Share extension

Accepts links, text, images, movies, PDFs and files. Offers only targets that accept what
was shared, and copies the link to the clipboard after a file upload.

## Not done

- No widget.
- No push notifications.
