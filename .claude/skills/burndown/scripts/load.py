#!/usr/bin/env python3
# Adapted from the burndown scripts in Compass (https://github.com/spacedock-dev/compass),
# Copyright 2026 Recce, Apache License 2.0. Changed: one file, Cortado's jobs and test runner.
"""Keep a burndown inside what the machine can carry.

  start | unwatch           start or stop the watcher (one per run directory)
  check                     say whether a job may start now (exit 75 and the reasons when not)
  run -- <command>          admit a job, run it under capped.sh, exit with its status
  hold | release            take or free a slot for work that is not a process of ours (a subagent)
  stop                      end a job and everything it started
  suite -- <command>        run one full test suite at a time, with a worker count that fits
  events                    block until the watcher reports something, print it and exit
  status                    print the live jobs and the last machine reading

Every command takes --dir <run directory>, or reads $BURNDOWN_RUN_DIR.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

REFUSED = 75
CAPPED = Path(__file__).resolve().parent / "capped.sh"

SLOTS = 3
MIN_FREE_PCT = 30  # below this nothing starts, and paused jobs stay paused
PAUSE_FREE_PCT = 20  # below this the newest job is paused
SWAP_GROWTH_MB = 256
SOFT_LOAD_PER_CORE = 1.5  # refuses only while memory is short or swap grows
HARD_LOAD_PER_CORE = 3
SAMPLE_MAX_AGE_S = 300
IDLE_CPU = 0.05
IDLE_EXIT_S = 2 * 3600
# Events that need the orchestrator. The rest stay in events.jsonl for the sidecar.
WAKING = {"paused", "resumed", "hang", "overrun", "lost", "watch_stopped", "watch_error"}


def text_of(argv):
    env = {**os.environ, "LC_ALL": "C"}
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=10, env=env).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


# --- the machine -------------------------------------------------------------


def reading():
    """Free memory %, swap used in MB, load and cores. An unreadable value is None."""
    fake = os.environ.get("BURNDOWN_FAKE_SYSTEM")
    if fake:
        return json.loads(Path(fake).read_text())
    now = {"free_pct": None, "swap_used_mb": None, "load1": None, "cores": os.cpu_count() or 1}
    with contextlib.suppress(OSError):
        now["load1"] = os.getloadavg()[0]
    meminfo = Path("/proc/meminfo")
    if meminfo.is_file():
        mb = {k: int(v) / 1024 for k, v in re.findall(r"(\w+):\s+(\d+) kB", meminfo.read_text())}
        if mb.get("MemTotal") and "MemAvailable" in mb:
            now["free_pct"] = 100 * mb["MemAvailable"] / mb["MemTotal"]
        if "SwapTotal" in mb and "SwapFree" in mb:
            now["swap_used_mb"] = mb["SwapTotal"] - mb["SwapFree"]
        return now
    free = re.search(r"free percentage:\s*(\d+)%", text_of(["memory_pressure"]))
    swap = re.search(r"used = ([\d.]+)([KMGT])", text_of(["sysctl", "-n", "vm.swapusage"]))
    if free:
        now["free_pct"] = float(free.group(1))
    if swap:
        scale = {"K": 1 / 1024, "M": 1, "G": 1024, "T": 1024**2}[swap.group(2)]
        now["swap_used_mb"] = float(swap.group(1)) * scale
    return now


def pressure(now, last):
    """Reasons nothing heavy may start, from this reading and the watcher's last sample."""
    reasons = []
    free, swap, load, cores = now["free_pct"], now["swap_used_mb"], now["load1"], now["cores"]
    if free is None:
        reasons.append("free memory unreadable")
    elif free < MIN_FREE_PCT:
        reasons.append(f"free memory {free:.0f}% < {MIN_FREE_PCT}%")
    if swap is None:
        reasons.append("swap unreadable")
    elif last and last["swap_used_mb"] is not None and swap - last["swap_used_mb"] > SWAP_GROWTH_MB:
        reasons.append(f"swap grew {swap - last['swap_used_mb']:.0f} MB since the last sample")
    # Load alone refuses only at the hard ceiling: an indexer or a browser can push it past the
    # soft limit while memory is free.
    if load is None:
        reasons.append("load unreadable")
    elif load > HARD_LOAD_PER_CORE * cores:
        reasons.append(f"load {load:.1f} > hard ceiling {HARD_LOAD_PER_CORE * cores:.1f}")
    elif reasons and load > SOFT_LOAD_PER_CORE * cores:
        reasons.append(f"load {load:.1f} > {SOFT_LOAD_PER_CORE * cores:.1f} under memory pressure")
    return reasons


# --- processes ---------------------------------------------------------------


def cpu_seconds(text):
    days, _, clock = text.rpartition("-")
    total = 0.0
    for part in clock.split(":"):
        total = total * 60 + float(part)
    return total + int(days or 0) * 86400


def processes():
    """pid -> {ppid, cpu, start, command}. A pid is only trusted together with its start time."""
    table = {}
    for line in text_of(["ps", "-A", "-o", "pid=,ppid=,time=,lstart=,command="]).splitlines():
        part = line.split(None, 8)
        if len(part) < 8:
            continue
        with contextlib.suppress(ValueError):
            start = time.mktime(time.strptime(" ".join(part[3:8]), "%a %b %d %H:%M:%S %Y"))
            command = part[8] if len(part) > 8 else ""
            table[int(part[0])] = {
                "ppid": int(part[1]), "cpu": cpu_seconds(part[2]), "start": start, "command": command
            }
    return table


def alive(job, table):
    proc = table.get(job.get("pid"))
    return bool(proc) and abs(proc["start"] - job["start"]) <= 2


def tree(job, table):
    """The job's process and all its descendants, or nothing when it is not the same process."""
    if not alive(job, table):
        return []
    children = {}
    for pid, proc in table.items():
        children.setdefault(proc["ppid"], []).append(pid)
    found, stack = [], [job["pid"]]
    while stack:
        pid = stack.pop()
        if pid not in found:
            found.append(pid)
            stack.extend(children.get(pid, []))
    return found


def send(pids, sig):
    for pid in pids:
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.kill(pid, sig)


# --- the run directory -------------------------------------------------------


class Run:
    def __init__(self, path):
        self.path = Path(path)
        self.path.mkdir(parents=True, exist_ok=True)
        self.state_file = self.path / "jobs.json"
        self.sample_file = self.path / "sample.json"
        self.events_file = self.path / "events.jsonl"

    def jobs(self):
        """Read without the lock: a sandboxed delegate can call this, and writes are atomic."""
        try:
            return json.loads(self.state_file.read_text())
        except FileNotFoundError:
            return {}

    def write(self, path, value):
        scratch = path.with_suffix(f".{os.getpid()}.tmp")
        scratch.write_text(json.dumps(value, indent=1))
        scratch.replace(path)

    @contextlib.contextmanager
    def update(self):
        with (self.path / "jobs.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            jobs = self.jobs()
            yield jobs
            self.write(self.state_file, jobs)

    def sample(self):
        """The watcher's last reading, or None when it is missing or older than five minutes."""
        try:
            last = json.loads(self.sample_file.read_text())
        except FileNotFoundError:
            return None
        return last if time.time() - last["t"] <= SAMPLE_MAX_AGE_S else None

    def event(self, name, **fields):
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        with self.events_file.open("a") as out:
            out.write(json.dumps({"t": stamp, "event": name, **fields}) + "\n")


def weight(kind, now):
    """A slot per job. An AGY lens mostly waits on its model, so it is half unless load is up."""
    if kind == "lens-agy" and now["load1"] is not None:
        return 0.5 if now["load1"] < SOFT_LOAD_PER_CORE * now["cores"] else 1
    return 1


def refusals(run, jobs, kind, cwd):
    """(weight, reasons, may waiting help). Unreadable or unwatched means refused."""
    now, last = reading(), run.sample()
    if last is None:
        return 1, ["no machine sample in the last 5 minutes; start the watcher (load.py start)"], False
    need, reasons = weight(kind, now), pressure(now, last)
    used = sum(job["weight"] for job in jobs.values())
    if used + need > SLOTS:
        reasons.append(f"slots {used:g} in use + {need:g} > {SLOTS}")
    for name, job in jobs.items():
        if cwd and job.get("cwd") == cwd:
            reasons.append(f"{name} is already working in {cwd}")
    return need, reasons, True


def admit(run, args, start):
    """Reserve a slot and call start(weight) for the job record, in one locked step."""
    told = None
    while True:
        with run.update() as jobs:
            if args.name in jobs:
                print(f"load: {args.name} is already live", file=sys.stderr)
                return None
            need, reasons, waitable = refusals(run, jobs, args.kind, args.cwd)
            if not reasons:
                jobs[args.name] = {
                    "kind": args.kind, "weight": need, "cwd": args.cwd, "state": "running",
                    "minutes": args.minutes, "started": time.time(), **start()
                }
                print(f"load: {args.name} has its slot", file=sys.stderr, flush=True)
                return jobs[args.name]
        queued = args.wait and waitable
        if reasons != told:
            verb = "waiting" if queued else "refused"
            print(f"load: {args.name} {verb}: {'; '.join(reasons)}", file=sys.stderr, flush=True)
            told = reasons
        if not queued:
            return None
        time.sleep(args.poll)


# --- commands ----------------------------------------------------------------


def cmd_check(run, args):
    _, reasons, _ = refusals(run, run.jobs(), args.kind, args.cwd)
    print("ok" if not reasons else "refused: " + "; ".join(reasons))
    return REFUSED if reasons else 0


def cmd_run(run, args):
    children = []

    def start():
        env = {
            **os.environ, "BURNDOWN_RUN_DIR": str(run.path), "BURNDOWN_JOB": args.name,
            "CAPPED_EXIT_FILE": str(run.path / f"{args.name}.exit"),
        }
        Path(args.log).parent.mkdir(parents=True, exist_ok=True)
        # Its own session, so a signal to this wrapper's group cannot end the job unrecorded.
        with open(args.log, "w") as log, open(args.stdin) as stdin:
            child = subprocess.Popen(
                ["/bin/bash", str(CAPPED), str(int(args.minutes * 60)), *args.command],
                cwd=args.cwd, env=env, stdin=stdin, stdout=log, stderr=log, start_new_session=True,
            )
        children.append(child)
        proc = processes().get(child.pid)
        return {"pid": child.pid, "start": proc["start"] if proc else time.time(), "log": args.log}

    if admit(run, args, start) is None:
        return REFUSED
    child = children[0]
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: child.terminate())
    status = child.wait()
    with run.update() as jobs:
        jobs.pop(args.name, None)
    run.event("ended", job=args.name, status=status)
    return status if status >= 0 else 128 - status


def cmd_hold(run, args):
    return 0 if admit(run, args, dict) else REFUSED


def cmd_release(run, args):
    with run.update() as jobs:
        if "pid" in jobs.get(args.name, {}):
            print(f"load: {args.name} is a process; use stop", file=sys.stderr)
            return 2
        found = jobs.pop(args.name, None)
    if found:
        run.event("ended", job=args.name)
    return 0 if found else 1


def cmd_stop(run, args):
    names = list(run.jobs()) if args.all else [args.name]
    code = 0
    for name in names:
        job = run.jobs().get(name)
        if not job:
            print(f"load: no live job {name}", file=sys.stderr)
            code = 1
            continue
        table = processes()
        if alive(job, table):
            # capped.sh turns TERM into the end of the whole tree. A paused one acts once continued.
            send([job["pid"]], signal.SIGTERM)
            send(tree(job, table), signal.SIGCONT)
            deadline = time.time() + 30
            while alive(job, processes()) and time.time() < deadline:
                time.sleep(0.2)
            if alive(job, processes()):
                print(f"load: {name} (pid {job['pid']}) did not stop", file=sys.stderr)
                code = 1
                continue
        with run.update() as jobs:
            jobs.pop(name, None)
        print(f"stopped {name}")
    return code


def cmd_suite(run, args):
    with (run.path / "suite.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        deadline = time.time() + args.wait_minutes * 60
        while True:
            # A delegate's sandbox may refuse the memory tools; the watcher's sample covers it.
            now = reading()
            free = now["free_pct"]
            if free is None:
                free = (run.sample() or {}).get("free_pct")
            if free is not None and free >= MIN_FREE_PCT:
                break
            if time.time() > deadline:
                seen = "unreadable" if free is None else f"{free:.0f}%"
                print(f"load: suite not started: free memory {seen}", file=sys.stderr)
                return REFUSED
            time.sleep(args.poll)
        shared = any(name != os.environ.get("BURNDOWN_JOB") for name in run.jobs())
        workers = max(1, int(now["cores"] * (0.4 if shared else 0.8)))
        print(f"load: suite running with {workers} workers", file=sys.stderr, flush=True)
        env = {**os.environ, "CORTADO_TEST_JOBS": str(workers)}
        env.pop("CAPPED_EXIT_FILE", None)  # the job's record, not the suite's
        limit = str(int(args.minutes * 60))
        return subprocess.call(["/bin/bash", str(CAPPED), limit, *args.command], env=env)


def cmd_status(run, args):
    table = processes()
    for name, job in run.jobs().items():
        state = job["state"] if "pid" in job else "held"
        if "pid" in job and not alive(job, table):
            state = "gone"
        age = (time.time() - job["started"]) / 60
        print(f"{name} {state} {job['kind']} {age:.0f} of {job['minutes']:g} min")
    last = run.sample()
    print("machine: " + (json.dumps(last) if last else "no recent sample; the watcher is not running"))
    return 0


def cmd_events(run, args):
    """Print waking events past the cursor as soon as there are any."""
    cursor = run.path / "events.cursor"
    while True:
        seen = int(cursor.read_text()) if cursor.exists() else 0
        lines = run.events_file.read_text().splitlines() if run.events_file.exists() else []
        fresh = [line for line in lines[seen:] if json.loads(line)["event"] in WAKING]
        if fresh:
            cursor.write_text(str(len(lines)))
            print("\n".join(fresh))
            return 0
        if run.sample() is None:
            print("the watcher is not running", file=sys.stderr)
            return 1
        time.sleep(2)


# --- the watcher -------------------------------------------------------------


def tick(run, args, memory):
    """One look at the machine and every job. `memory` holds what only this watcher needs."""
    now, last, table, wall = reading(), run.sample(), processes(), time.time()
    refusing = pressure(now, last)
    if bool(refusing) != memory.get("refusing", False):
        memory["refusing"] = bool(refusing)
        run.event("machine", refusing=refusing, **now)
    with run.update() as jobs:
        for name, job in list(jobs.items()):
            if wall - job["started"] > job["minutes"] * 30 and not job.get("late"):
                job["late"] = True  # half the cap is the usual time
                run.event("overrun", job=name, minutes=round((wall - job["started"]) / 60))
            if "pid" not in job:
                continue
            if not alive(job, table):
                # `run` removes its own job; this one lost its wrapper, or is ending right now.
                if wall - job.setdefault("gone_at", wall) > 60:
                    del jobs[name]
                    run.event("lost", job=name)
                continue
            if job["state"] == "running":
                watch_for_hang(run, name, job, table, wall, args)
        balance(run, jobs, now["free_pct"], wall, args)
        memory["busy_at"] = wall if jobs else memory.get("busy_at", wall)
    run.write(run.sample_file, {"t": wall, **now})
    return wall - memory["busy_at"] < IDLE_EXIT_S


def watch_for_hang(run, name, job, table, wall, args):
    """Silent log and idle CPU for a while. A job waiting for or running a suite is not hung."""
    pids = tree(job, table)
    cpu = {f"{pid} {table[pid]['start']:.0f}": table[pid]["cpu"] for pid in pids}
    before = job.get("cpu")
    size = Path(job["log"]).stat().st_size if Path(job["log"]).exists() else 0
    # Per process: in a sum, a child that ends takes its time out and hides the next one's.
    spent = sum(max(0, used - (before or {}).get(key, 0)) for key, used in cpu.items())
    span = wall - job.get("looked", wall)
    in_suite = any(re.search(r"load\.py suite|run-suites\.sh", table[p]["command"]) for p in pids)
    busy = before is None or size != job.get("log_size") or in_suite
    if busy or (span > 0 and spent / span >= IDLE_CPU):
        job["active"] = wall
        job.pop("hung", None)
    elif wall - job["active"] >= args.hang_minutes * 60 and not job.get("hung"):
        job["hung"] = True
        run.event("hang", job=name, silent_minutes=round((wall - job["active"]) / 60), log=job["log"])
    job.update(cpu=cpu, looked=wall, log_size=size)


def balance(run, jobs, free, wall, args):
    """Pause the newest job under critical memory; resume all once memory is back."""
    if free is None:
        return
    ours = {name: job for name, job in jobs.items() if "pid" in job}
    if free < PAUSE_FREE_PCT:
        paused_at = max((job.get("paused_at", 0) for job in ours.values()), default=0)
        running = [name for name, job in ours.items() if job["state"] == "running"]
        if running and wall - paused_at >= args.pause_spacing:
            name = max(running, key=lambda n: ours[n]["started"])
            stopped = set()
            for _ in range(3):  # a process can fork between the look and the stop
                new = set(tree(ours[name], processes())) - stopped
                if not new:
                    break
                send(new, signal.SIGSTOP)
                stopped |= new
            if stopped:
                ours[name].update(state="paused", paused_at=wall)
                run.event("paused", job=name, free_pct=free)
    elif free >= MIN_FREE_PCT:
        for name, job in ours.items():
            if job["state"] == "paused":
                resume(run, name, job, wall)


def resume(run, name, job, wall):
    send(tree(job, processes()), signal.SIGCONT)
    job.update(state="running", active=wall, looked=wall)
    run.event("resumed", job=name)


def cmd_watch(run, args):
    with (run.path / "watch.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("load: the watcher is already running", file=sys.stderr)
            return 1
        memory = {}
        if args.once:
            tick(run, args, memory)
            return 0
        stop = []
        for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(sig, lambda *_: stop.append(1))
        (run.path / "watch.pid").write_text(str(os.getpid()))
        reason = "asked to stop"
        try:
            while not stop:
                if not tick(run, args, memory):
                    reason = "no job for two hours"
                    break
                for _ in range(int(args.every * 5)):
                    if stop:
                        break
                    time.sleep(0.2)
        except Exception as error:  # reported, because a silent death would leave jobs unwatched
            run.event("watch_error", error=repr(error))
            raise
        finally:
            if run.path.is_dir():
                # Nobody would be left to resume a paused job.
                with run.update() as jobs:
                    for name, job in jobs.items():
                        if job["state"] == "paused":
                            resume(run, name, job, time.time())
                run.event("watch_stopped", reason=reason)
                for leftover in (run.path / "watch.pid", run.sample_file):
                    leftover.unlink(missing_ok=True)
        return 0


def watching(run):
    """True while a watcher holds its lock."""
    with (run.path / "watch.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def cmd_start(run, args):
    if watching(run):
        print("load: the watcher is already running", file=sys.stderr)
        return 0
    run.sample_file.unlink(missing_ok=True)
    with (run.path / "watch.log").open("a") as log:
        child = subprocess.Popen(
            [sys.executable, __file__, "watch", "--dir", str(run.path)],
            stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True,
        )
    for _ in range(150):
        if run.sample():
            print(f"watching, pid {child.pid}")
            return 0
        if child.poll() is not None:
            break
        time.sleep(0.1)
    print(f"load: the watcher did not start; see {run.path / 'watch.log'}", file=sys.stderr)
    return 1


def cmd_unwatch(run, args):
    if not watching(run):
        return 0
    os.kill(int((run.path / "watch.pid").read_text()), signal.SIGTERM)
    for _ in range(100):
        if not watching(run):
            return 0
        time.sleep(0.1)
    print("load: the watcher did not stop", file=sys.stderr)
    return 1


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    subs = parser.add_subparsers(dest="command_name", required=True)

    def sub(name, *flags, takes_command=False):
        p = subs.add_parser(name)
        p.add_argument("--dir", default=os.environ.get("BURNDOWN_RUN_DIR"))
        for flag, options in flags:
            p.add_argument(flag, **options)
        if takes_command:
            p.add_argument("command", nargs="+", help="after --")

    name = ("--name", {"required": True})
    kind = ("--kind", {"default": "build", "choices": ["build", "fix", "lens", "lens-agy", "arbiter"]})
    cwd = ("--cwd", {})
    minutes = ("--minutes", {"type": float, "required": True, "help": "time cap: twice the usual"})
    wait = ("--wait", {"action": "store_true", "help": "queue until admitted"})
    poll = ("--poll", {"type": float, "default": 10})
    log, stdin = ("--log", {"required": True}), ("--stdin", {"default": os.devnull})
    sub("start"); sub("unwatch"); sub("status"); sub("events")
    sub("check", kind, cwd)
    sub("run", name, kind, cwd, minutes, wait, poll, log, stdin, takes_command=True)
    sub("hold", name, kind, cwd, minutes, wait, poll)
    sub("release", name)
    sub("stop", ("--name", {}), ("--all", {"action": "store_true"}))
    sub("suite", ("--minutes", {"type": float, "default": 20}), poll,
        ("--wait-minutes", {"type": float, "default": 30}), takes_command=True)
    sub("watch", ("--once", {"action": "store_true"}), ("--every", {"type": float, "default": 30}),
        ("--hang-minutes", {"type": float, "default": 20}),
        ("--pause-spacing", {"type": float, "default": 120}))
    args = parser.parse_args()
    if not args.dir:
        parser.error("give --dir or set BURNDOWN_RUN_DIR")
    if args.command_name == "stop" and not (args.name or args.all):
        parser.error("stop needs --name or --all")
    if getattr(args, "cwd", None):
        args.cwd = str(Path(args.cwd).resolve())
    if getattr(args, "log", None):
        args.log = str(Path(args.log).resolve())
    return globals()[f"cmd_{args.command_name}"](Run(Path(args.dir).resolve()), args)


if __name__ == "__main__":
    sys.exit(main())
