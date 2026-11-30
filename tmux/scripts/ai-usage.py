#!/usr/bin/env python3
# tmux status bar, between the song and the time: how much of your plan limits you've
# used, like Claude's Settings -> Usage page, kept short to fit on the one line.
#
#   Claude 5h 5% wk 56% │ Codex 5h 16% wk 67%
#
#   Claude: saved by Claude Code's status line (claude-statusline.py) whenever a Claude
#           session answers.
#   Codex:  read from Codex's own session logs (~/.codex/sessions), written on every reply.
#   Antigravity: not shown; it keeps its quota to itself (no file or command has it).
#
# The 5-hour window always shows when it resets ("5h 41% (resets 02:00)"). Colours:
# normal under 70%, orange from 70%, red from 90%; then the week's reset time shows too
# ("wk 92% (resets Fri 07:00)"). A window whose reset time has passed shows 0%. "(3h)": the
# numbers are from your last reply in that tool 3 hours ago, so use elsewhere since (the
# app, another machine) isn't counted yet.
import glob
import json
import os
import time

NOW = time.time()
NORMAL, WARN, HIGH, DIM = '#[fg=#5eacd3]', '#[fg=colour214]', '#[fg=colour196]', '#[fg=colour244]'
LABEL = '#[fg=white]'   # "Claude" / "Codex" and "(resets ...)"


def epoch(v):
    """resets_at as seconds since 1970, whether given as a number or an ISO string."""
    if v is None:
        return None
    if isinstance(v, (int, float)):
        return v / 1000 if v > 1e11 else v
    try:
        from datetime import datetime
        return datetime.fromisoformat(str(v).replace('Z', '+00:00')).timestamp()
    except Exception:
        return None


def when(t):
    lt = time.localtime(t)
    return time.strftime('%H:%M', lt) if t - NOW < 20 * 3600 else time.strftime('%a %H:%M', lt)


def window(label, used, resets_at):
    # the 5-hour window always shows when it resets; the week only once it's 70%+ used
    reset = epoch(resets_at)
    if reset is not None and reset <= NOW:
        used, reset = 0.0, None             # that window has reset since the numbers were saved
    colour = HIGH if used >= 90 else WARN if used >= 70 else NORMAL
    s = '%s%s %d%%' % (colour, label, round(used))
    if reset is not None and (label == '5h' or used >= 70):
        s += ' %s(resets %s)' % (LABEL, when(reset))
    return s


def age(saved):
    mins = (NOW - saved) / 60
    if mins < 30:
        return ''
    return '%s(%s)' % (DIM, ('%dm' % mins) if mins < 90 else ('%dh' % (mins / 60)) if mins < 48 * 60 else ('%dd' % (mins / 1440)))


def claude():
    try:
        d = json.load(open(os.path.expanduser('~/.cache/ai-usage/claude.json')))
    except Exception:
        return None
    parts = []
    for key, label in (('five_hour', '5h'), ('seven_day', 'wk')):
        w = d.get(key)
        if isinstance(w, dict) and w.get('used') is not None:
            parts.append(window(label, float(w['used']), w.get('resets_at')))
    if not parts:
        return None
    return '%sClaude%s %s' % (LABEL, age(d.get('saved_at', NOW)), ' '.join(parts))


def last_rate_limits(path):
    """The last rate_limits record in a Codex session log (read from the end), and when it
    was written."""
    with open(path, 'rb') as f:
        f.seek(0, 2)
        size = f.tell()
        f.seek(max(0, size - 512 * 1024))
        tail = f.read().decode('utf-8', 'replace').splitlines()
    for line in reversed(tail):
        if '"rate_limits"' not in line:
            continue
        try:
            e = json.loads(line)
        except Exception:
            continue
        p = e.get('payload') or {}
        rl = p.get('rate_limits') or (p.get('info') or {}).get('rate_limits')
        if isinstance(rl, dict):
            return rl, epoch(e.get('timestamp')) or os.path.getmtime(path)
    return None, None


def codex():
    home = os.environ.get('CODEX_HOME') or os.path.expanduser('~/.codex')
    files = sorted(glob.glob(os.path.join(home, 'sessions', '*', '*', '*', 'rollout-*.jsonl')),
                   key=os.path.getmtime, reverse=True)
    # The newest record by its own time, not the newest file: reopening an old chat
    # touches its file without adding fresh numbers (an old June chat reopened on a
    # Sunday showed its June numbers, long expired, so "wk 0%").
    best, best_t = None, 0
    for path in files[:8]:
        try:
            rl, t = last_rate_limits(path)
        except Exception:
            rl, t = None, None
        if rl and t and t > best_t:
            best, best_t = rl, t
    if not best:
        return None
    parts = []
    for key in ('primary', 'secondary'):
        w = best.get(key)
        if isinstance(w, dict) and w.get('used_percent') is not None:
            mins = w.get('window_minutes') or 0
            label = '5h' if mins and mins <= 600 else 'wk' if mins >= 7 * 1440 - 60 else '%dh' % (mins / 60)
            parts.append(window(label, float(w['used_percent']), w.get('resets_at')))
    if not parts:
        return None
    return '%sCodex%s %s' % (LABEL, age(best_t), ' '.join(parts))


def main():
    shown = [s for s in (claude(), codex()) if s]
    if shown:
        # #[default]: back to the status bar's own colour, or the time and date after this
        # took the last colour used here (orange / red when a limit was high)
        print((' %s│ ' % DIM).join(shown) + '#[default]  ')


if __name__ == '__main__':
    try:
        main()
    except Exception:
        pass                                 # the status bar just stays empty
