# Redesign

The old app followed the shape of the API: one long page, a section per collector. This
one follows the reason the phone is in your hand.

| Why am I looking? | Where | Taps from launch |
|---|---|---|
| Is something broken? | Home, the title is the answer | 0 |
| Fix it | the button on the problem row | 1, plus a confirmation |
| Run a usual action | Home, quick actions | 1 |
| Is the backup or build done? | the bar above the tabs, on every tab | 0 |
| Run a rare action | Actions, group, action; or search | 3 |
| What do I watch tonight? | Watch | 1 |
| How much AI quota is left, switch it | AI | 1 to see, 2 to switch |

## What was wrong

**Home ("Homelab")**, in order: backups, quick actions, renewals, services, monitors, host,
hosts, then links to Actions, Watch next and Apps.

- The three other screens were links at the very bottom of the longest page, about three
  screens of scrolling away. Everything the app does, as opposed to shows, was hidden.
- No answer to "is anything wrong". A failed backup, an unhealthy service and a down monitor
  were in three sections, two of them off screen. "All healthy" was green while a monitor
  was down.
- Healthy things took the most room: uptime, load averages, snapshot ids and four meters
  per host sat above anything you could press.
- The same fact twice: the machine was under Host and again under Hosts; one broken service
  was under Services and again under Monitors.
- Degraded services were listed but could not be tapped; the fix was three taps away.
- Quick actions gave no sign of success, showed every load error of the action list, and
  skipped the confirmation even for an action that asks for one.
- When the connection dropped the old numbers simply stayed, with no hint they were old.
- Renewals due in weeks were above service health.

**Services.** Healthy rows repeated the word "healthy" 40 times. Restart needed a push, a
scroll and a confirmation.

**Actions.** About 40 rows in one list with recent runs under all of them. A wall of red
restart labels. A row that runs something looked the same as a row that opens something.
The result bar only existed on this screen, and a run was forgotten when the app restarted.

**Run output.** State, exit code and times filled the half sheet; the output, the reason to
open it, was below the fold. "Exit code 0" is noise.

**Watch next.** Two shelves of equal weight, so no answer. Reasons cut off at three caption
lines. A filled Request button under every poster, louder than the posters. The success
note appeared at the top, away from the finger.

**Apps.** Building an app was in Actions, installing it was on another screen.

**Settings.** "Test connection" sat under the sideload fields but tests the main server.

## Structure

Four tabs. Each keeps its own navigation stack.

1. **Home**: is it fine, and the few things I press often. Services, Backups, Server and
   Renewals open from here. Settings is the gear, because it is used once.
2. **Actions**: everything I can run, by group, plus app installs and recent runs.
3. **Watch**: tonight's pick, then the shelves.
4. **AI**: who answers, and what is left of each quota.

AI is a tab and not a Home card or a setting: it is looked at on its own ("how much is
left?"), it needs the room for three providers, and switching should be one tap.

A run in progress shows in the tab bar accessory (like the player in Music) on every tab.
When it ends, the bar shows the result for a few seconds; a failure stays until opened.

### Where things went

| Before | Now |
|---|---|
| Home: backups, history, next run | Home row "Backups", own screen; a bad run is a problem on Home |
| Home: renewals | Home row "Renewals", own screen; due within 3 days shows as a note |
| Home: services summary, monitors | one Home row "Services"; monitors are listed on that screen |
| Home: Host and Hosts | one Home row "Server", own screen |
| Home: Quick | Home tiles. Starts with the server's quick actions, then yours: touch and hold any action to add or remove it |
| Home: links | tabs |
| Apps | first in the "Apps" group in Actions, next to the build actions |
| Actions: bottom result bar | tab bar accessory, everywhere |
| Watch next: Request on each card | in the title's sheet, which also replaces the extra confirmation |
| Settings | unchanged, still the gear on Home |

Nothing was removed.

## Home

The large title is the verdict and the subtitle says how fresh it is.

- **Healthy**: "All good", "Checked at 9:41". Quick actions, then four quiet rows.
  No green anywhere: colour is kept for things that need you.
- **Something wrong**: "1 problem" or "3 problems", then one row each, worst first, with what
  it means and the fix. A service and its monitor count as one problem. A service gets a
  Restart button on the row; a backup opens Backups, where the backup actions are.
- **Notes**: worth knowing, not broken. Grey, under the problems, not counted in the title:
  a renewal within 3 days, and the active AI's quota from 85 % (at that point there is still
  time to switch). Quotas of providers not in use never show on Home. A used-up quota or an
  unavailable active provider is a problem, since answers are failing.

What counts as a problem: service not running or unhealthy; monitor down; newest run of a
backup job failed, partial or overdue; a disk above 90 %; a host down; a collector that
reports an error, since then "fine" cannot be known.

## States

| State | Shown |
|---|---|
| Not set up | one screen with one button to Settings |
| First load | spinner titled "Checking" |
| Launch with a saved copy | the last status at once, dimmed, with its age, then live |
| Offline or stale | title "Can't reach home", age of the data, reason, Retry. The rest dimmed. Never "All good" |
| Empty | says what would be here and how to get it |
| Older server without AI | AI tab says the server does not offer it; Home says nothing |

## AI switching

The server tests the new provider for 5 to 60 seconds. "Use" turns into a timer in place, a
line says who keeps answering meanwhile, and the other buttons are off. "In use" moves only
after the server says so. A refusal stays in that card in the server's words until the next
try. If the phone loses the connection midway it asks the server who is active before
calling it a failure. Order never changes, so a card does not jump under the finger.

## Background work

What the server writes on its own with the spare allowance, below the assistants because it
uses what is left of them. One control for how fast, one line for what it is doing or why it
waits. A switch moves at once and goes back, with the reason in its row, when the server
refuses. "Wild" always asks for how long, and the dial goes back when nothing is chosen.
Finished kinds are folded; the order is one menu, not a button in every row.

## Rules

- Colour means state: red broken, orange soon broken, green finished. Tint means pressable.
- One glyph for "this runs something" (play), chevron for "this opens something".
- System parts only: tab bar, accessory, toolbars, inset grouped lists, sheets with detents,
  confirmation dialogs anchored to the button that was pressed.
- Text styles everywhere, no fixed font sizes. Tiles go to one column and trailing values
  move under their label at accessibility sizes. Meters have spoken values.
- Reach: tabs, running bar, sheet buttons and tiles are in the lower two thirds. Only
  Settings and Refresh picks are at the top.
- Links always ask first. `glance://action/<id>` opens Actions and asks. Also `actions`,
  `services`, `watch-next`, and new: `home`, `ai`, `backups`, `server`, `apps`.

## Left for later

- The server can already pick a title for a mood ("something light under two hours"). That
  belongs on Watch, but it is a new feature and not part of this change.
- The share sheet is unchanged.
