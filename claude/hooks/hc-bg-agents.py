#!/usr/bin/env python3
"""Count a Claude session's running subagents on its herdr-app terminal as the label
bg_agents=<n>. Claude reports idle while it waits for background agents; the agents-folded
mod shows such a terminal as working. SubagentStart adds the agent, SubagentStop removes
it, SessionStart starts over. Only for terminals started by herdr-app (HC_TERMINAL_ID)."""
import fcntl, json, os, shutil, subprocess, sys, time

term = os.environ.get("HC_TERMINAL_ID")
try:
    hook = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
event = hook.get("hook_event_name")
if not term or event not in ("SubagentStart", "SubagentStop", "SessionStart"):
    sys.exit(0)

path = os.path.join(os.path.expanduser("~/.local/state/claude-hc-bg-agents"), term)
os.makedirs(os.path.dirname(path), exist_ok=True)
lock = open(path + ".lock", "w")
fcntl.flock(lock, fcntl.LOCK_EX)  # parallel agents start in the same instant
try:
    running = {} if event == "SessionStart" else json.load(open(path))
except (OSError, ValueError):
    running = {}
agent = hook.get("agent_id")
if agent and event == "SubagentStart":
    running[agent] = time.time()
elif agent:
    running.pop(agent, None)
# shortcut: an agent that dies without SubagentStop (Esc on a foreground one) is dropped
# after 3 h; if longer background agents become normal, clear it on its task notification.
running = {a: t for a, t in running.items() if time.time() - t < 3 * 3600}

with open(path, "w") as f:
    json.dump(running, f)
subprocess.run([shutil.which("hc") or os.path.expanduser("~/.local/bin/hc"), "label", term, f"bg_agents={len(running) or ''}"],
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3, check=False)
