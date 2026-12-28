<img src="docs/icon.png" width="80" alt="Script Status icon">

# Script Status

A Mac menu bar app for managing your scripts, in any language: run and schedule them, browse their results
and get notified when something is new or fails.

## Overview

Every script at a glance: status, schedule, latest results and recent runs.

<img src="docs/overview.jpg" width="600" alt="Overview with one card per script, one of them failing">

## A script

Edit the command, press Run and read the response underneath. New results are marked.

<img src="docs/script.jpg" width="800" alt="A script's command and its results, with one marked new">

*Screenshots use made-up demo scripts.*

## Install

```sh
./build.sh install
open "/Applications/Script Status.app"
```

Run `./test.sh` to check scheduling, parsing and command running.

## Adding a script

Press **New Script**, type a name and command (`python3 check.py`, `node check.js`, `./check.sh`) and press
**Run** (⌘↩) to see the response underneath. Set the schedule, folder and notifications below the command,
then **Save** (⌘S). Scheduled runs only use saved settings; **Run** saves first.

- Results are read from standard output, in any of these shapes:
  - plain text, one result per line;
  - a JSON object per line;
  - one JSON array (or an object holding `results`, `items` or `data`), pretty printed or not.
- In JSON objects, `title` (or `name`, `message`), `body` (or `description`) and `url` (or `link`) are shown.
  Without them, the other fields are listed. Give an `id` so a changing field does not make a result count as new.
  Without an `id`, avoid timestamps in results, or every run looks new.
- Send debug messages to standard error; they appear under **Errors**. Up to 500 results are kept per run.
- **Results** is a sortable, searchable table that marks what is new or gone since the run before.
  **Raw** and **Errors** show the output as printed, and the date menu opens any of the last 20 runs.
- **Only notify about new results** (on by default) skips lines the previous successful run also printed.
  Turn it off for a script that prints only when something happens, such as a repeating warning.
- A script that fails notifies you once until it succeeds again. At most five banners show per run.
- Commands run in `zsh -lc`, which reads `.zprofile` but not `.zshrc`. If a tool is not found, use its full path.
- Commands are stopped after 120 seconds.

## Trying it on other data

Start the app with `SCRIPT_STATUS_DATA` set to an empty folder to leave your real scripts and schedules alone:

```sh
open -n --env SCRIPT_STATUS_DATA=/tmp/demo "/Applications/Script Status.app"
```

## Sync with GitHub

New scripts start in the app's own scripts folder, `~/Library/Application Support/ScriptStatus/scripts`, and that
is what syncs. Connecting a repository pulls its files into it. You can choose another folder instead.

Press **GitHub** in the sidebar, then either create a new private
repository (needs the [GitHub CLI](https://cli.github.com), signed in with `gh auth login`) or connect an existing one.

- **Sync** commits your changes, pulls, then pushes. **Pull** only gets changes.
- Only the chosen folder is synced. `.env`, key and log files are left out, but check the file list for secrets written into scripts.
- Public GitHub repositories are refused. If the same file changed on both sides, nothing is overwritten.
- Names, commands and schedules of scripts in the folder are saved there too, in `script-status.json`.
  On another Mac they arrive paused, as does any script whose command changed. Keep passwords and tokens out of commands.
- If both Macs changed the same entry, the one syncing keeps its version. Removing a script on one Mac pauses it on the others.
- The last 20 runs of each script, with their output and results, are saved in `script-history.json` and combined
  across Macs. Anything a script prints is uploaded, so don't print secrets.
- Whether a script is paused stays on each Mac. New scripts start in the synced folder.

## Schedules

Each scheduled script has a launchd agent in `~/Library/LaunchAgents` (`com.mpbunce.scriptstatus.job.*`), so it
runs with the app closed. Pausing, deleting or making a script manual removes its agent. They are only set up
when the app is in `/Applications`.

- A daily run missed while the Mac was asleep happens on wake. An interval missed while asleep is skipped.
- After the Mac has been off, opening the app catches up on anything overdue.
- Background runs are logged in `~/Library/Application Support/ScriptStatus/scheduler.log`.
- Before deleting the app, pause every script (or make it manual) so no agents are left behind.

Scripts and history are stored unencrypted in `~/Library/Application Support/ScriptStatus/data.json`.

## Your scripts

Put your own scripts in `scripts/`. Git ignores everything in it, so they stay on your Mac.
