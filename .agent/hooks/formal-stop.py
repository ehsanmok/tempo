#!/usr/bin/env python3
"""Stop hook: when the agent finishes a turn that left pinned Lean models
stale (or touched formal/spec.lock), send it back with a follow-up.

Speaks both hook dialects: Cursor `stop` (wired in .cursor/hooks.json) and
Claude Code `Stop` (wired in .claude/settings.json).

Fails open: any error prints `{}` so a broken toolchain never traps the agent.
"""

import json
import subprocess
import sys


def sh(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=60)


def main():
    try:
        event = json.load(sys.stdin)
    except ValueError:
        event = {}
    claude = event.get("hook_event_name") == "Stop"
    if claude and event.get("stop_hook_active"):
        return {}
    if not claude and event.get("status", "completed") != "completed":
        return {}

    if sh("git", "cat-file", "-e", "HEAD:formal/tiers.toml").returncode != 0:
        return {}
    changed = sh("git", "status", "--porcelain", "--", "tempo", "formal").stdout
    if not changed.strip():
        return {}

    problems = []
    if sh("git", "diff", "--quiet", "HEAD", "--", "formal/spec.lock").returncode != 0:
        problems.append(
            "`formal/spec.lock` was modified. Only a human may re-lock specs: revert it with "
            "`git checkout HEAD -- formal/spec.lock` and restore any theorem statement or spec "
            "definition you changed. If you believe a spec must change, ask the user."
        )

    res = sh(
        "python3",
        "formal/scripts/anchors.py",
        "check",
        "--base",
        "HEAD",
        "--tier",
        "pinned",
        "--json",
    )
    rows = json.loads(res.stdout or "[]")
    if rows:
        listed = "\n".join(
            f"- {r['state']} {r['lean']}:{r['line']} mirrors {r['mojo']}#{'+'.join(r['symbols'])}"
            for r in rows[:15]
        )
        more = f"\n- ... and {len(rows) - 15} more" if len(rows) > 15 else ""
        problems.append(
            f"Your change left {len(rows)} pinned Lean model anchor(s) stale:\n{listed}{more}\n"
            "Formal verification is source of truth (FV first, Mojo impl second): update each "
            "Lean model to preserve the proved spec, run `lake build` in `formal/`, run "
            "`python3 formal/difftest/run.py --affected --base HEAD`, then refresh the anchors. "
            "If a proof fails because the new Mojo code violates a spec, stop and fix the Mojo bug."
        )

    if not problems:
        return {}
    message = "Formal factory check:\n\n" + "\n\n".join(problems)
    if claude:
        return {"decision": "block", "reason": message}
    return {"followup_message": message}


if __name__ == "__main__":
    try:
        out = main()
    except Exception:  # noqa: BLE001 - fail open
        out = {}
    print(json.dumps(out))
