#!/usr/bin/env python3
"""Open each /fork in its own herdr-app space. /fork copies the conversation into a
background session; its SessionStart (source "fork", CLAUDE_JOB_DIR=~/.claude/jobs/<id>)
runs this, which asks herdr-app for a new space running `claude attach <id>`.
HC_TERMINAL_ID is no use here: background sessions come from a pool and carry a stale one."""
import json, os, subprocess, sys

job = os.environ.get("CLAUDE_JOB_DIR")
try:
    hook = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
if not (job and os.environ.get("HC_TERMINAL_SOCKET") and hook.get("source") == "fork") or hook.get("agent_id"):
    sys.exit(0)

args = {"folder": hook.get("cwd") or os.getcwd(), "focus": False,
        "argv": [os.path.expanduser("~/.local/bin/claude"), "attach", os.path.basename(job)]}
subprocess.run([os.path.expanduser("~/.local/bin/herdr-app"), "do", "space.new", json.dumps(args)],
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
