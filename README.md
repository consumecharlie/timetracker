# TimeTracker

Automatic ClickUp time tracking for Consume Media. It notices what you're working on across all
your Macs and posts the time entries for you, so you never have to start or stop a timer.

## The app (`app/`)

TimeTracker is a menu bar app. Install the same app on every Mac.

- **Menu bar panel:** shows today's tracked time and what you're on right now. Entries it wasn't
  sure about get a ✓ / ✗ and a searchable task picker. Today's entries are labelled *auto* or *you*.
  Pause for 30 min, 1 hour or until tomorrow, and Sync now.
- **Settings:**
  - **General:** this Mac's name, open at login, permissions.
  - **Matching:** which Mac posts, the Claude model, the confidence slider, how often it runs,
    what counts as working, and undo for a whole day.
  - **Test a Day:** drafts any past day with any model and scores it against what you logged by hand.
  - **Accounts:** ClickUp token and Claude Code.
  - **Privacy:** apps and sites that are never recorded.
  - **Rules:** the plain-English rules Claude follows.

Build and install (needs Apple's Command Line Tools, not Xcode):

```bash
cd app && ./build.sh
```

The `recorder/` and `matcher/` folders below are the earlier command-line version. The app replaces them.

your Macs and posts the time entries for you, so you never have to start or stop a timer.

## How it works

```
 every Mac                           iCloud Drive/TimeTracker            office Mac, every 30 min
┌──────────────┐  app, window title, ┌────────────────────┐            ┌──────────────────────────┐
│ tt-recorder  │  tab URL, idle time │ events/<mac>/<day> │ ─────────> │ tt run                   │
│ (background) │ ──────────────────> │ rules.md           │            │  merge Macs into 1 day   │
└──────────────┘   every 5 seconds   │ log/ drafts/       │            │  ask Claude: which task? │
                                     └────────────────────┘            │  post confident entries  │
                                                                       └──────────────────────────┘
```

1. **Recorder** (`recorder/`, one per Mac). A tiny background program. Every 5 seconds it notes the app
   in front, its window title, the browser tab's URL and how long since you touched the
   keyboard or mouse. No screenshots, no keystrokes. Each Mac writes only its own folder in
   iCloud Drive.
2. **Matcher** (`matcher/`, the office Mac only). Every 30 minutes it:
   - merges every Mac into one timeline of **your** attention. Time only counts while you're
     using a Mac: 3 minutes without input and it stops, or 30 minutes in a call or while
     watching a cut in Frame.io or Premiere. AI working in the background doesn't count. If two
     Macs are active at once, the one you touched last wins.
   - skips any time already in ClickUp, so it never double-logs a timer you ran by hand.
   - sends the new activity, your ClickUp task list and your `rules.md` to Claude, by running
     Claude Code signed in to your Claude account (so it uses your plan, not API billing).
     Claude groups the activity into blocks and picks a task for each.
   - posts blocks Claude is confident about (≥ 0.8) to ClickUp, tagged `auto`, with a short
     description and the billable flag from your past entries on that task. Everything else
     waits for `tt review`, and a notification tells you when there's something to look at.
     Personal browsing is never logged.

The task list Claude chooses from is built from your own last 30 days of entries plus every open task assigned to you,
so standing tasks like Morning Catch Up and each project's own tasks are always on it.

## Setup

On **every Mac**:

```bash
git clone https://github.com/consumecharlie/timetracker.git ~/timetracker
```

```bash
~/timetracker/recorder/install.sh
```

Then grant Accessibility permission when prompted (the script opens the right settings page), and
click OK when macOS asks whether tt-recorder may control your browser.

On **the office Mac only** (it should be on during the day):

```bash
~/timetracker/matcher/install.sh
```

It needs Claude Code installed and signed in on that Mac. It asks for a ClickUp API token and
a Claude sign-in token for the background job (from `claude setup-token`), and saves both in the macOS Keychain.

## Trying it before it posts anything

Auto-posting stays off until you turn it on. Keep tracking time by hand for a day or two, then:

```bash
tt run --dry-run --date 2026-12-03
```

This writes `iCloud Drive/TimeTracker/drafts/2026-12-03-opus.md`. It lists every entry it would have posted,
puts ✅/❌ next to the entry you logged by hand for the same time, and shows a match percentage.
If something's consistently wrong, add a line to `rules.md` and run the dry run again.

To see whether the lighter model is good enough, run the same day with Sonnet. It writes
`2026-12-03-sonnet.md` next to the Opus draft, so you can compare the match percentages:

```bash
tt run --dry-run --date 2026-12-03 --model sonnet
```

`--model` applies to that run only. To switch for good, set `claude_code_model` in the config.

When you're happy, turn on automatic posting (the exact command is printed by the installer):

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.consumemedia.timetracker.matcher.plist
```

## Day to day

| Command | What it does |
|---|---|
| `tt status` | Which Macs are reporting, attended time today, Claude usage today and this week, items waiting for review |
| `tt review` | Go through the entries it wasn't sure about: Enter accepts, a task ID picks another, `s` skips. Corrections are added to `rules.md` so it learns. |
| `tt undo --date YYYY-MM-DD` | Delete every entry it posted that day (only its own entries) |
| `tt run --refresh-tasks` | Run now and reload the task list (it reloads once a day on its own) |

Settings live in `~/.timetracker/config.json` (created on first run): confidence threshold, idle
allowances, apps and sites that should never be sent to Claude (`private_bundles`,
`private_url_hosts`), the backend (`claude-code` or `api`) and the model.

## Cost

By default it runs on your **Claude plan** through Claude Code, so there's no API bill. Each run
is one short, tool-free request (a few thousand tokens), about 20 runs a workday. That's small next to
normal Claude Code use, but it does count toward your plan's usage limits. `tt status` shows the tokens used.

To use the Claude API instead (pay per token, roughly $1.50–2.50 per workday on Claude Opus 5.5), set
`"backend": "api"` in `~/.timetracker/config.json` and save an API key with
`security add-generic-password -U -a "$USER" -s timetracker-anthropic -w`. In API mode, requests use
Anthropic's server-side refusal fallback (`use_fallbacks`), so a rare declined request is retried on
another model instead of failing.

To make runs lighter on your plan, set `"claude_code_model": "sonnet"`.

## Limits worth knowing

- **Phone time isn't seen.** It can't watch your phone screen.
- **Window titles are the main evidence.** Apps whose titles say little (some Electron apps) give
  Claude less to go on, and those blocks land in review more often.
- **Laptops that sync late.** If a laptop was offline and syncs hours later, its time is still
  picked up on the next run, but only where nothing has been logged yet.

## Development

```bash
cd matcher && uv run --with anthropic --with pytest pytest -q tests
```
