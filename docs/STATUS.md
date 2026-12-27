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
  Uses `GET /api/v1/ai` and `POST /api/v1/ai/provider`. Under it the background work, what
  the server writes on its own: Off, Easy, Even or Wild (which asks for how long), what it is
  doing now, a switch for each kind with its progress, which goes first, and its part of the
  limits. `GET` and `POST /api/v1/ai/background`; all names and numbers are the server's, and
  a server without it shows nothing. Between them the way into the **App check-up**: what the
  server finds in our own apps at night. The same four modes, what it does or did last night,
  the findings, and each one with what happens, how to see it and the change, for "Want it" or
  "Not wanted". Those only mark a finding: nothing is built or released by itself. Home shows
  a note while there are new findings you haven’t seen on this device. `GET` and `POST /api/v1/checkup`,
  `GET /api/v1/checkup/<id>`; link `glance://check-up`. Below it the switch of the **Book pool**, the
  novels You Might Like is chosen from, and how many there are: `GET` and `POST /api/v1/bookpool`.
- **Settings**: from the gear on Home.

A running action, or the result it just had, is in the bar above the tabs on every tab. Links `glance://action/<id>` only ask; they never run anything.

## Share extension

Accepts links, text, images, movies, PDFs and files. Offers only targets that accept what
was shared, and copies the link to the clipboard after a file upload.

## Not done

- No widget.
- No push notifications.
