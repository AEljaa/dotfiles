#!/usr/bin/env python3
# Claude Code status line (set in ~/.claude/settings.json -> "statusLine").
#
# Claude Code pipes a JSON description of the session into this script and shows what it
# prints at the bottom of Claude. It also includes your plan usage ("rate_limits": the
# 5-hour and weekly windows, as a % used and a reset time) once the session has had a
# reply. This script:
#   1. saves those numbers to ~/.cache/ai-usage/claude.json, for the tmux status bar
#      (tmux/scripts/ai-usage.py shows them under the time and date)
#   2. prints "<model> · 5h N% · week N%" for Claude's own bottom line
# It never fails loudly: a status line must always print something.
import json
import os
import sys
import tempfile
import time

CACHE = os.path.expanduser('~/.cache/ai-usage/claude.json')


def windows(data):
    rl = data.get('rate_limits') or {}
    out = {}
    for name in ('five_hour', 'seven_day'):
        w = rl.get(name)
        if isinstance(w, dict) and w.get('used_percentage') is not None:
            out[name] = {'used': float(w['used_percentage']), 'resets_at': w.get('resets_at')}
    return out


def save(found):
    try:
        old = json.load(open(CACHE))
    except Exception:
        old = {}
    old.update(found)                       # a window Claude left out keeps its last value
    old['saved_at'] = time.time()
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(CACHE))
    with os.fdopen(fd, 'w') as f:
        json.dump(old, f)
    os.replace(tmp, CACHE)                  # atomic: tmux never reads half a file


def main():
    try:
        data = json.loads(sys.stdin.read() or '{}')
    except Exception:
        data = {}
    found = windows(data)
    if found:
        try:
            save(found)
        except Exception:
            pass
    parts = [((data.get('model') or {}).get('display_name')) or 'Claude']
    if 'five_hour' in found:
        parts.append('5h %d%%' % round(found['five_hour']['used']))
    if 'seven_day' in found:
        parts.append('week %d%%' % round(found['seven_day']['used']))
    print(' · '.join(parts))


if __name__ == '__main__':
    main()
