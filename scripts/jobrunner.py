#!/usr/bin/python3
"""Run a project's background jobs from one launchd agent, so Login Items shows one named entry per project.

Usage: jobrunner.py <jobs.json>          run forever (launchd KeepAlive)
       jobrunner.py <jobs.json> --list   print each job and when it runs
       jobrunner.py --self-check

jobs.json: {"jobs": [ {launchd plist keys}, ... ]}. Each job takes the launchd keys it used to have in its own plist:
Label, ProgramArguments, WorkingDirectory, EnvironmentVariables, StandardOutPath, StandardErrorPath, Nice,
RunAtLoad, StartInterval (seconds of awake time), StartCalendarInterval (dict or list; missing keys match all, a slot
missed in sleep runs once on wake), KeepAlive (restart when it exits, ThrottleInterval apart, default 10 s), plus
"Until": "YYYY-MM-DD", the last day it is started, and "Disabled": true. Like launchd, a job never runs twice at once.
Paths may start with ~ and environment values may use $HOME. After editing jobs.json, restart the agent:
launchctl kickstart -k gui/$UID/<runner label>.
"""
import datetime as dt
import json
import os
import signal
import subprocess
import sys
import time

TICK = 2


def log(msg):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, file=sys.stderr, flush=True)


def slots(job):
    c = job.get("StartCalendarInterval")
    return [] if c is None else c if isinstance(c, list) else [c]


def matches(slot, t):
    wd = (t.weekday() + 1) % 7  # launchd: 0 and 7 are Sunday
    want = {"Minute": t.minute, "Hour": t.hour, "Day": t.day, "Month": t.month}
    return all(slot[k] == v for k, v in want.items() if k in slot) and ("Weekday" not in slot or slot["Weekday"] % 7 == wd)


def calendar_due(job, since, now):
    """True if a calendar slot fell in the minutes (since, now]; capped at a day back, like one coalesced launchd run."""
    t = max(since, now - dt.timedelta(days=1)).replace(second=0, microsecond=0) + dt.timedelta(minutes=1)
    while t <= now:
        if any(matches(s, t) for s in slots(job)):
            return True
        t += dt.timedelta(minutes=1)
    return False


class Job:
    def __init__(self, spec, mono):
        self.spec, self.proc, self.ended = spec, None, False
        self.name = spec["Label"]
        self.last_start = mono  # StartInterval counts from load, like launchd
        self.pending = bool(spec.get("RunAtLoad") or spec.get("KeepAlive"))

    def start(self, mono):
        s, home = self.spec, os.path.expanduser
        env = dict(os.environ, **{k: os.path.expandvars(v) for k, v in s.get("EnvironmentVariables", {}).items()})
        out = home(s.get("StandardOutPath", "/dev/null"))
        err = home(s.get("StandardErrorPath", out))
        try:
            fo = open(out, "a")
            fe = fo if err == out else open(err, "a")
            nice = s.get("Nice")
            self.proc = subprocess.Popen([home(a) for a in s["ProgramArguments"]], cwd=home(s.get("WorkingDirectory", "~")),
                                         env=env, stdin=subprocess.DEVNULL, stdout=fo, stderr=fe,
                                         preexec_fn=(lambda: os.nice(nice)) if nice else None)
            fo.close()
            if fe is not fo:
                fe.close()
        except OSError as e:
            log(f"{self.name}: could not start: {e}")
        self.last_start, self.pending = mono, False

    def poll(self):
        if self.proc and self.proc.poll() is not None:
            if self.proc.returncode:
                log(f"{self.name}: exited {self.proc.returncode}")
            self.proc = None


def tick(jobs, since, now, mono):
    for j in jobs:
        j.poll()
        s = j.spec
        if s.get("Disabled") or j.ended:
            continue
        if "Until" in s and now.date() > dt.date.fromisoformat(s["Until"]):
            j.ended = True
            log(f"{j.name}: past Until {s['Until']}, no longer started")
            continue
        if s.get("KeepAlive") and not j.proc and mono - j.last_start >= s.get("ThrottleInterval", 10):
            j.pending = True
        if "StartInterval" in s and mono - j.last_start >= s["StartInterval"]:
            j.pending = True
        if slots(j.spec) and calendar_due(s, since, now):
            j.pending = True
        if j.pending and j.proc:
            j.pending, j.last_start = False, mono  # launchd drops a firing while the job still runs
        elif j.pending:
            j.start(mono)


def run(path):
    specs = json.load(open(path))["jobs"]
    names = [s["Label"] for s in specs]
    assert len(names) == len(set(names)), "duplicate Label"
    jobs = [Job(s, time.monotonic()) for s in specs]

    def stop(*_):
        for j in jobs:
            if j.proc:
                j.proc.terminate()
        sys.exit(0)
    signal.signal(signal.SIGTERM, stop)
    log(f"started with {sum(not s.get('Disabled') for s in specs)} jobs from {path}")
    since = dt.datetime.now()
    while True:
        now = dt.datetime.now()
        tick(jobs, since, now, time.monotonic())
        since = now
        time.sleep(TICK)


def listing(path):
    for s in json.load(open(path))["jobs"]:
        when = ("off" if s.get("Disabled") else "always on" if s.get("KeepAlive") else
                f"every {s['StartInterval']} s" if "StartInterval" in s else
                f"at {slots(s)}" if slots(s) else "at load")
        print(f"{s['Label']:28} {when}{'  until ' + s['Until'] if 'Until' in s else ''}")


def self_check():
    tue = dt.datetime(2026, 12, 8, 22, 20)  # a Tuesday
    assert matches({"Weekday": 2, "Hour": 22, "Minute": 20}, tue)
    assert not matches({"Weekday": 3, "Hour": 22, "Minute": 20}, tue)
    assert matches({"Weekday": 0}, dt.datetime(2026, 12, 6, 1, 1)) and matches({"Weekday": 7}, dt.datetime(2026, 12, 6, 1, 1))
    hourly = {"StartCalendarInterval": {"Minute": 0}}
    assert calendar_due(hourly, dt.datetime(2026, 12, 8, 9, 59, 58), dt.datetime(2026, 12, 8, 10, 0, 1))
    assert not calendar_due(hourly, dt.datetime(2026, 12, 8, 10, 0, 1), dt.datetime(2026, 12, 8, 10, 0, 3))
    assert calendar_due(hourly, dt.datetime(2026, 12, 8, 1, 30), dt.datetime(2026, 12, 8, 7, 45))  # slept through
    j = Job({"Label": "t", "ProgramArguments": ["/usr/bin/true"], "StartInterval": 60}, 0)
    tick([j], tue, tue, 30)
    assert j.proc is None
    tick([j], tue, tue, 61)
    assert j.proc is not None
    j.proc.wait()
    r = Job({"Label": "r", "ProgramArguments": ["/bin/sleep", "5"], "StartInterval": 10}, 0)
    tick([r], tue, tue, 10)
    p = r.proc
    tick([r], tue, tue, 21)  # still running: the firing is dropped, not queued
    assert r.proc is p and r.last_start == 21 and not r.pending
    p.kill()
    p.wait()
    k =Job({"Label": "u", "ProgramArguments": ["/usr/bin/true"], "RunAtLoad": True, "Until": "2026-12-07"}, 0)
    tick([k], tue, tue, 1)
    assert k.proc is None and k.ended
    print("ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-check"]:
        self_check()
    elif sys.argv[2:] == ["--list"]:
        listing(sys.argv[1])
    else:
        run(sys.argv[1])
