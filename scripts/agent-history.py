#!/usr/bin/env python3
"""agentlab-history - OpenCode chat history for the AgentLab app. Installed on the agent VM as
/usr/local/bin/agentlab-history; runs as the "agent" user (ssh agent-sandbox agentlab-history ...).

  agentlab-history list      JSON array of all sessions (every project directory), newest first, with a preview
  agentlab-history show ID   that session's export JSON (opencode session export)
  agentlab-history dirs [PATH]       JSON: sub-folders of PATH (inside ~ only), recent workspaces, ~/work projects
  agentlab-history sizes     JSON: number of chats, OpenCode log files/bytes, export-cache bytes
  agentlab-history delete ID         delete one chat and its subagent sessions (opencode session delete)
  agentlab-history delete-all        delete every chat
  agentlab-history clear-logs        delete OpenCode's log files and this tool's export cache

Data comes from OpenCode's own CLI (session list / session export). The only direct read of OpenCode's database is
a read-only `SELECT DISTINCT directory FROM session_v2`, to find which directories have sessions; if that internal
table changes, it falls back to ~, ~/work/* and ~/scratch/*. Exports are cached in ~/.cache/agentlab-history,
keyed by the session's last-updated time.
"""
import glob, json, os, re, sqlite3, subprocess, sys

HOME = os.path.expanduser('~')
CACHE = os.path.join(HOME, '.cache', 'agentlab-history')
DB = os.path.join(HOME, '.local', 'share', 'opencode', 'opencode.db')
SID = re.compile(r'^ses_[A-Za-z0-9]{8,64}$')
LOGDIR = os.path.join(HOME, '.local', 'share', 'opencode', 'log')


def oc(args, cwd=HOME):
    r = subprocess.run(['opencode'] + args, cwd=cwd, stdin=subprocess.DEVNULL,
                       capture_output=True, text=True, timeout=180)
    if r.returncode != 0:
        raise RuntimeError('opencode %s failed (%d): %s' % (' '.join(args[:2]), r.returncode, r.stderr.strip()[:300]))
    return r.stdout


def directories():
    ds = set()
    try:
        c = sqlite3.connect('file:%s?mode=ro' % DB, uri=True, timeout=5)
        ds |= {row[0] for row in c.execute('SELECT DISTINCT directory FROM session_v2') if row[0]}
        c.close()
    except Exception as e:
        print('note: directory discovery via db failed (%s); using defaults' % e, file=sys.stderr)
    ds |= {HOME} | set(glob.glob(os.path.join(HOME, 'work', '*'))) | set(glob.glob(os.path.join(HOME, 'scratch', '*')))
    return sorted(d for d in ds if os.path.isdir(d))


def export(sid, updated=None):
    os.makedirs(CACHE, exist_ok=True)
    f = os.path.join(CACHE, sid + '.json')
    if os.path.exists(f):
        try:
            with open(f) as fh:
                d = json.load(fh)
            if updated is None or d.get('info', {}).get('time', {}).get('updated') == updated:
                return d
        except Exception:
            pass
    d = json.loads(oc(['session', 'export', sid]))
    with open(f + '.tmp', 'w') as fh:
        json.dump(d, fh)
    os.replace(f + '.tmp', f)
    return d


def preview(d):
    for m in d.get('messages', []):
        if m.get('type') == 'user' and m.get('text'):
            return ' '.join(m['text'].split())[:200]
    return ''


def all_sessions():
    seen = {}
    for d in directories():
        try:
            for s in json.loads(oc(['session', 'list', '--format', 'json', '--max-count', '500'], cwd=d) or '[]'):
                seen.setdefault(s['id'], s)
        except Exception as e:
            print('note: %s: %s' % (d, e), file=sys.stderr)
    return seen


def files_in(d):
    try:
        return [os.path.join(d, f) for f in os.listdir(d)
                if os.path.isfile(os.path.join(d, f)) and not os.path.islink(os.path.join(d, f))]
    except FileNotFoundError:
        return []


def cmd_sizes():
    logs = files_in(LOGDIR)
    json.dump({'chats': len(all_sessions()), 'logFiles': len(logs),
               'logBytes': sum(os.path.getsize(f) for f in logs),
               'cacheBytes': sum(os.path.getsize(f) for f in files_in(CACHE))}, sys.stdout)


def delete(sid):
    if not SID.match(sid):
        sys.exit('invalid session id')
    oc(['session', 'delete', sid])
    for f in (os.path.join(CACHE, sid + '.json'), os.path.join(CACHE, sid + '.json.tmp')):
        if os.path.exists(f):
            os.remove(f)
    print('deleted chat %s' % sid)


def cmd_delete_all():
    ids = list(all_sessions())
    for sid in ids:
        delete(sid)
    print('deleted %d chat(s)' % len(ids))


def cmd_clear_logs():
    n = b = 0
    for f in files_in(LOGDIR) + files_in(CACHE):
        b += os.path.getsize(f)
        os.remove(f)
        n += 1
    print('deleted %d file(s), %d KB (OpenCode logs + history cache)' % (n, b // 1024))


SEG = re.compile(r'^[A-Za-z0-9._-]{1,128}$')


def cmd_dirs(path):
    """Folders inside PATH (must resolve inside the agent's home), plus recent workspaces, as JSON."""
    p = os.path.realpath(os.path.expanduser(path or '~'))
    if not (p == HOME or p.startswith(HOME + os.sep)):
        sys.exit('refusing a folder outside %s' % HOME)
    if not os.path.isdir(p):
        sys.exit('not a folder: %s' % p)
    subs = []
    for n in sorted(os.listdir(p), key=str.lower):
        f = os.path.join(p, n)
        if os.path.isdir(f) and not os.path.islink(f) and not n.startswith('.') and SEG.match(n):
            subs.append(n)
    recent = []
    try:
        c = sqlite3.connect('file:%s?mode=ro' % DB, uri=True, timeout=5)
        rows = c.execute('SELECT directory, MAX(time_updated) FROM session_v2 WHERE parent_id IS NULL '
                         'GROUP BY directory ORDER BY 2 DESC LIMIT 20').fetchall()
        c.close()
        recent = [r[0] for r in rows if r[0] and os.path.isdir(r[0])]
    except Exception:
        pass
    json.dump({'path': p, 'home': HOME, 'dirs': subs, 'recent': recent,
               'work': sorted(n for n in os.listdir(os.path.join(HOME, 'work')) if SEG.match(n))
               if os.path.isdir(os.path.join(HOME, 'work')) else []}, sys.stdout)


def cmd_list():
    seen = all_sessions()
    out = []
    for s in seen.values():
        row = {'id': s['id'], 'directory': s.get('directory', ''), 'created': s.get('created'),
               'updated': s.get('updated'), 'preview': '', 'messages': 0, 'outcome': '', 'model': '',
               'tokensIn': 0, 'tokensOut': 0}
        try:
            d = export(s['id'], s.get('updated'))
            info = d.get('info', {})
            row['preview'] = preview(d)
            row['messages'] = sum(1 for m in d.get('messages', []) if m.get('type') in ('user', 'assistant'))
            row['outcome'] = info.get('outcome') or ''
            row['tokensIn'] = info.get('tokens', {}).get('input', 0)
            row['tokensOut'] = info.get('tokens', {}).get('output', 0)
            for m in d.get('messages', []):
                if m.get('type') == 'assistant' and m.get('model'):
                    row['model'] = '%s/%s' % (m['model'].get('providerID', ''), m['model'].get('id', ''))
                    break
        except Exception as e:
            row['preview'] = '(could not export: %s)' % e
        out.append(row)
    out.sort(key=lambda r: r.get('updated') or 0, reverse=True)
    json.dump(out, sys.stdout)


def cmd_show(sid):
    if not SID.match(sid):
        sys.exit('invalid session id')
    json.dump(export(sid), sys.stdout)


if __name__ == '__main__':
    a = sys.argv[1:]
    if a[:1] == ['list']:
        cmd_list()
    elif len(a) == 2 and a[0] == 'show':
        cmd_show(a[1])
    elif len(a) in (1, 2) and a[0] == 'dirs':
        cmd_dirs(a[1] if len(a) == 2 else '~')
    elif a == ['sizes']:
        cmd_sizes()
    elif len(a) == 2 and a[0] == 'delete':
        delete(a[1])
    elif a == ['delete-all']:
        cmd_delete_all()
    elif a == ['clear-logs']:
        cmd_clear_logs()
    else:
        sys.exit(__doc__)
