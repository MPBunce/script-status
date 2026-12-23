# Script Status

A Mac menu bar app for managing your scripts, in any language: run and schedule them, browse their results
and get notified when something is new or fails.

```sh
./build.sh install
open "/Applications/Script Status.app"
```

Run `./test.sh` to check scheduling, parsing and command running.

## Adding a script

Press **Add Script**, then fill in a name, the command (`python3 check.py`, `node check.js`, `./check.sh`),
the folder to run it in and how often it runs. **Test** runs it once without saving.

- Each line printed to standard output is one result.
- A line can be JSON to set a title and link: `{"title": "Build done", "body": "All passed", "url": "https://example.com"}`.
- **Results** shows what the last successful run printed, with what is new or gone since the one before.
- **History** keeps the last 20 runs, including error output.
- **Only notify about new results** (on by default) skips lines the previous successful run also printed.
  Turn it off for a script that prints only when something happens, such as a repeating warning.
- A script that fails notifies you once until it succeeds again. At most five banners show per run.
- Commands run in `zsh -lc`, which reads `.zprofile` but not `.zshrc`. If a tool is not found, use its full path.
- Commands are stopped after 120 seconds.

Scripts and history are stored unencrypted in `~/Library/Application Support/ScriptStatus/data.json`.
