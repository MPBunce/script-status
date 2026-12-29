<img src="docs/icon.png" width="80" alt="Script Status icon">

# Script Status

A Mac menu bar app for your scripts, in any language. Schedule them, browse their results, get notified when
something is new or fails, and keep them backed up in your own private GitHub repository.

<img src="docs/overview.jpg" width="700" alt="Overview with one card per script, one of them failing">

*Screenshots use made-up demo scripts.*

## Features

- **Any command:** `python3 check.py`, `node check.js`, `./check.sh`.
- **Schedules** that run with the app closed, every few minutes or daily.
- **Results** read from whatever your script prints, with new ones marked.
- **Notifications** for new results and failures.
- **History** of the last 20 runs of each script.
- **GitHub sync** of scripts, schedules and history between Macs.

## Install

With Homebrew:

```sh
brew install MPBunce/tap/script-status
script-status-install
```

The second command copies the app to Applications. Run it again after each upgrade.

### From source

Needs macOS 14 or later and Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/MPBunce/script-status.git
cd script-status
./build.sh install
open "/Applications/Script Status.app"
```

The app is built and signed on your Mac.

## Adding a script

1. Press **GitHub** in the sidebar, then **Show in Finder**, and put your script in that folder.
2. Press **New Script** and type a name and command.
3. Press **Run** (⌘↩) to see the response.
4. Open **Settings** to set the schedule, folder and notifications, then **Save** (⌘S).

New scripts start in the app's own folder, `~/Library/Application Support/ScriptStatus/scripts`. A script can
use any other folder, but then it is not synced.

<img src="docs/script.jpg" width="700" alt="A script's command and its results, with one marked new">

## Printing results

Results are read from standard output, in any of these shapes:

- plain text, one result per line;
- a JSON object per line;
- one JSON array, or an object holding `results`, `items` or `data`.

```json
{"id": "2.4.0", "title": "Release 2.4.0", "body": "my-library · minor", "url": "https://example.com"}
```

`title` (or `name`, `message`), `body` (or `description`) and `url` (or `link`) are shown; without them the other
fields are listed. Give an `id` so a changing field does not make a result count as new. Without one, avoid
timestamps in results, or every run looks new.

Send debug messages to standard error; they appear under **Errors**.

- **Only notify about new results** (on by default) skips what the previous successful run also printed.
  Turn it off for a script that prints only when something happens.
- A failing script notifies you once until it succeeds again. At most five banners show per run.
- Commands run in `zsh -lc`, which reads `.zprofile` but not `.zshrc`. If a tool is not found, use its full path.
- Commands are stopped after 120 seconds, and up to 500 results are kept per run.

## Sync with GitHub

Press **GitHub** in the sidebar, then create a new private repository or connect an existing one. Creating one
needs the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`. Connecting pulls the repository's
files into the scripts folder.

<img src="docs/github.jpg" width="446" alt="The sync panel listing the files to upload">

**Sync** saves your changes, pulls, then pushes. **Pull** only gets changes. Neither happens on its own.

| Synced | Stays on each Mac |
|---|---|
| The files in the scripts folder | Whether a script is paused |
| Names, commands and schedules (`script-status.json`) | Scripts that use another folder |
| Results and the last 20 runs (`script-history.json`) | |

- On a new Mac, scripts arrive paused. So does any script whose command changed, until you resume it.
- If both Macs changed the same script, the one syncing keeps its version. Removing it on one Mac pauses it on the others.
- If the same file changed on both sides, nothing is overwritten.
- `.env`, key and log files are left out, and public repositories are refused.
- Commands and script output are uploaded, so keep passwords and tokens out of both.

## Schedules

Each scheduled script has a launchd agent in `~/Library/LaunchAgents` (`com.mpbunce.scriptstatus.job.*`).
They are only set up when the app is in `/Applications`.

- A daily run missed while the Mac was asleep happens on wake. An interval missed while asleep is skipped.
- After the Mac has been off, opening the app catches up on anything overdue.
- Background runs are logged in `~/Library/Application Support/ScriptStatus/scheduler.log`.
- Before deleting the app, pause every script so no agents are left behind.

Settings and history are stored unencrypted in `~/Library/Application Support/ScriptStatus/data.json`.

## Development

`./test.sh` checks scheduling, parsing, command running and sync.

To release, push a tag such as `v1.0.1`. GitHub Actions runs the tests and creates the release. Then update
`Formula/script-status.rb` in [MPBunce/homebrew-tap](https://github.com/MPBunce/homebrew-tap) with the new
version and checksum, using `packaging/script-status.rb`. The workflow does that step itself if the repository
has a `TAP_TOKEN` secret: a token that can write to the tap.

To try the app on other data without touching your scripts or schedules:

```sh
open -n --env SCRIPT_STATUS_DATA=/tmp/demo "/Applications/Script Status.app"
```

Git ignores everything in the repository's `scripts/` folder.
