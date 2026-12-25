#!/usr/bin/env python3
"""Run claude-astra with the gateway dispatch hooks as well as its private profile."""
import json
import os
import sys
from pathlib import Path

home = Path.home()
profile = json.loads((home / '.config/claude-astra/settings.json').read_text())
dispatch = json.loads((Path(__file__).resolve().parents[1] / 'config/dispatched-session-settings.json').read_text())
# Repeated --settings is last-wins. Refuse conflicting settings rather than
# silently dropping a guard or putting a remediation session on Max.
for key, value in dispatch.items():
    if key.startswith('_'):
        continue
    if key in profile:
        sys.exit('Conflicting Astra and gateway dispatch setting: ' + key)
    profile[key] = value
if not profile.get('env', {}).get('ANTHROPIC_BASE_URL') or not dispatch.get('hooks'):
    sys.exit('Missing Astra endpoint or gateway dispatch hooks')
# Do not write the private token to disk or pass it in argv. /proc/self/fd
# remains available across the launcher exec on nl-claude01 (Linux).
fd = os.memfd_create('gateway-dispatch-settings', flags=0)
with os.fdopen(os.dup(fd), 'w') as out:
    json.dump(profile, out)
os.lseek(fd, 0, os.SEEK_SET)
launcher = str(home / '.local/bin/claude-astra')
os.execv(launcher, [launcher, '--settings', f'/proc/self/fd/{fd}', *sys.argv[1:]])
