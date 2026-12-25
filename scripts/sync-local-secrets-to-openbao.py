#!/usr/bin/env python3
"""Copy the gateway's local secrets into OpenBao, so the public-mirror guard knows them.

Most of this repo's secrets never pass through OpenBao: they live in the gitignored `.env`, in
~/.config/gateway/, in ~/.config/omoikane-sudo/ and in the MCP server settings of ~/.claude.json.
The guard in github-sync/ can only redact and block a value it knows, so this job copies them to
OpenBao `secret/claude-gateway/...`, which the mirror job reads (role `github-mirror-gateway`).

  claude-gateway/env              every line of .env
  claude-gateway/files/<name>     one secret per file (KEY=VALUE lines, or the whole file as one value)
  claude-gateway/mcp/<server>     env values, `-e KEY=VALUE` arguments and auth headers of each MCP server
  claude-gateway/claude-settings  the env block of ~/.claude/settings.json

Writes only what changed. Never prints a value. Token: ~/.config/gateway/openbao-local-sync.token
(periodic, policy claude-gateway-local-sync, renewed on every run). Runs hourly from Cronicle.

  sync-local-secrets-to-openbao.py            copy
  sync-local-secrets-to-openbao.py --check    only report what would change (exit 1 if anything)
"""
import json
import os
import re
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

HOME = os.path.expanduser('~')
# The deployed checkout holds .env (gitignored); a worktree has none.
ENV_FILE = os.environ.get('GATEWAY_ENV_FILE', os.path.join(HOME, 'gitlab/n8n/claude-gateway/.env'))
BAO_ADDR = os.environ.get('BAO_ADDR', 'https://openbao.example.net:8200').rstrip('/')
TOKEN_FILE = os.path.join(HOME, '.config/gateway/openbao-local-sync.token')
FILE_DIRS = [os.path.join(HOME, '.config/gateway'), os.path.join(HOME, '.config/omoikane-sudo')]
SKIP_DIRS = {'private-notes'}                   # notes about secrets, no values
SKIP_FILES = re.compile(r'\.keytab$|\.bak|^settings\.json|openbao-local-sync\.token$')
LINE = re.compile(r'^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_.\-]*)\s*[=:]\s*(.*?)\s*$')


def unquote(v):
    return v[1:-1] if len(v) >= 2 and v[0] == v[-1] and v[0] in '"\'' else v


def parse_text(text, name):
    """KEY=VALUE lines become fields; anything else is one value named after the file."""
    fields = {}
    lines = [l for l in text.splitlines() if l.strip() and not l.lstrip().startswith('#')]
    for l in lines:
        m = LINE.match(l)
        if m and unquote(m[2]):
            fields[m[1]] = unquote(m[2])
    if not fields and text.strip():
        fields[re.sub(r'\W', '_', name)] = text.strip()
    return fields


def collect():
    out = {}
    if not os.path.isfile(ENV_FILE):
        sys.exit(f'{ENV_FILE} not found: refusing to run without the main secret file')
    out['env'] = parse_text(open(ENV_FILE, encoding='utf-8', errors='replace').read(), '.env')
    for d in FILE_DIRS:
        for root, dirs, files in os.walk(d):
            dirs[:] = [x for x in dirs if x not in SKIP_DIRS]
            for f in files:
                p = os.path.join(root, f)
                if SKIP_FILES.search(f) or os.path.getsize(p) > 256 * 1024:
                    continue
                data = open(p, 'rb').read()
                if b'\0' in data:
                    continue
                key = os.path.relpath(p, os.path.dirname(d)).replace('/', '_')
                fields = parse_text(data.decode('utf-8', 'replace'), f)
                if fields:
                    out['files/' + key] = fields
    try:
        cj = json.load(open(os.path.join(HOME, '.claude.json')))
    except (OSError, ValueError):
        cj = {}
    servers = dict(cj.get('mcpServers') or {})
    for proj in (cj.get('projects') or {}).values():
        servers.update(proj.get('mcpServers') or {})
    for name, s in servers.items():
        fields = {k: str(v) for k, v in (s.get('env') or {}).items() if v}
        args = [str(a) for a in s.get('args') or []]
        for flag, val in zip(args, args[1:]):           # docker run ... -e KEY=VALUE
            m = LINE.match(val) if flag in ('-e', '--env') else None
            if m and unquote(m[2]):
                fields[m[1]] = unquote(m[2])
        for k, v in (s.get('headers') or {}).items():
            fields['header_' + k] = re.sub(r'(?i)^(bearer|basic|token)\s+', '', str(v))
        if fields:
            out['mcp/' + re.sub(r'[^\w.\-]', '_', name)] = fields
    try:
        st = json.load(open(os.path.join(HOME, '.claude/settings.json')))
        fields = {k: str(v) for k, v in (st.get('env') or {}).items() if v}
        if fields:
            out['claude-settings'] = fields
    except (OSError, ValueError):
        pass
    return out


class Bao:
    def __init__(self, token):
        self.token, self.ctx = token, ssl.create_default_context()

    def call(self, path, method='GET', body=None):
        req = urllib.request.Request(f'{BAO_ADDR}/v1/{path}', method=method,
                                     data=json.dumps(body).encode() if body is not None else None,
                                     headers={'X-Vault-Token': self.token, 'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=30, context=self.ctx) as r:
            raw = r.read()
        return json.loads(raw) if raw else {}

    def get(self, path):
        try:
            return self.call('secret/data/claude-gateway/' + urllib.parse.quote(path))['data']['data'] or {}
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            raise


def main():
    check = '--check' in sys.argv
    token = open(TOKEN_FILE).read().strip()
    bao = Bao(token)
    if not check:
        bao.call('auth/token/renew-self', 'POST', {})
    wanted = collect()
    changed = 0
    for path, fields in sorted(wanted.items()):
        have = bao.get(path)
        if have == fields:
            continue
        changed += 1
        state = 'new' if have is None else f'{sum(have.get(k) != v for k, v in fields.items()) + len(set(have) - set(fields))} field(s) changed'
        print(f'{"would update" if check else "updated"} claude-gateway/{path}: {len(fields)} field(s), {state}')
        if not check:
            bao.call('secret/data/claude-gateway/' + urllib.parse.quote(path), 'POST', {'data': fields})
    total = sum(len(f) for f in wanted.values())
    print(f'{len(wanted)} secrets, {total} fields; {changed} {"to update" if check else "updated"}')
    sys.exit(1 if check and changed else 0)


if __name__ == '__main__':
    main()
