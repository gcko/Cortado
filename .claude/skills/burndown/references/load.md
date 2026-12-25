# Load control

Read this once the plan is approved, before the first dispatch, under `--delegate` or not.
`scripts/load.py` keeps the run inside what the machine can carry: it admits jobs, watches memory,
swap and load, pauses and resumes jobs, and runs one test suite at a time. Below, `$L` is
`python3 <repo>/.claude/skills/burndown/scripts/load.py`, and `BURNDOWN_RUN_DIR` is
`<scratchpad>/load`, exported in every shell call that uses it.

## Start and follow

```bash
$L start     # the watcher; one per run
$L events    # in the background: exits when something needs you
```

Each time `events` exits, act on what it printed and start it again in the same turn. If it says the
watcher is not running, `start` it first. The watcher stops itself after two hours without a job.

| Event | What to do |
|---|---|
| `paused`, `resumed` | Nothing. Memory fell under 20%, so the newest job is paused, not lost, and another every two minutes while it stays there; all resume at 30%. Paused time counts toward its cap |
| `hang` | 20 minutes of silence on an idle CPU. Read its log and probe directory before stopping it: a lens may write only at the end |
| `overrun` | Past half its cap, the usual time. Look at the log; let it run if it is progressing |
| `lost` | The job ended without its wrapper. Read its log, then treat it as failed |
| `watch_stopped`, `watch_error` | `start` it again if work remains |

## Start a job

Every build, fix round, lens and arbiter takes a slot; there are three. An AGY lens takes half while
load is low. Nothing starts while free memory is under 30%, swap is growing, load is over three per
core, or another job is live in the same worktree. High load alone does not refuse, because an
indexer or a browser can cause it while memory is free.

A command (Codex, AGY) runs through `run`, as a background task so its exit wakes you. `--minutes` is
the cap: twice the stage's usual time. At the cap, everything the job started is ended and it exits
124. `--wait` queues it until a slot and the machine are free; without it, a refusal exits 75 with
the reasons. The queue has no order: whichever waiting job checks first after a slot frees takes it.

```bash
$L run --wait --name bd-28-build --kind build --minutes 80 --cwd <worktree> --log <log> -- <command>
```

`--kind` is `build`, `fix`, `lens`, `lens-agy` or `arbiter`. A subagent of this session is not a
process the script can see, so take its slot before you dispatch it and free it when it hands back:

```bash
$L hold --wait --name bd-28-lens1 --kind lens --minutes 30
$L release --name bd-28-lens1
```

**Finish before starting.** Queue fix rounds and reviews ahead of new builds: hold back a build while
a review or fix round is ready to go. The three slots need no owner's yes; going past them means
changing `SLOTS`, which is the owner's call.

## Run a suite

Every full suite, by the orchestrator or a delegate, goes through the lock. It takes no slot. It
waits for other suites and for memory, and sets `CORTADO_TEST_JOBS` to 80% of the cores when nothing
else is live and 40% otherwise. While iterating, run only the touched test files, directly.

```bash
$L suite -- /bin/bash tests/run-suites.sh
```

This replaces step 1 of the Pre-PR Checks as written; the other steps run directly. Waiting on the
lock is normal. Put the command in every builder's prompt with the paths filled in; it works inside
the Codex sandbox when the run directory is under `/private/tmp`.

## Stop

`$L stop --name <job>` ends a job and everything it started, paused or not. Commit or save the diff of
a stopped build before resetting its worktree. At closeout, `$L stop --all`, then `$L unwatch`. `$L
status` lists what is live or held, not what is waiting; a waiting job is ended by stopping its
background task.
