#!/bin/bash
# Read-only: never starts a Sidecar session or requests a login.
set -euo pipefail
root="$HOME/Library/Application Support/Suihang"
label=local.suihang.ipad
agent="$HOME/Library/LaunchAgents/$label.plist"
cd "$(dirname "$0")/.."
[[ -x "$root/Suihang" && -f "$root/target" && -f "$root/paired_key" ]]
/usr/bin/codesign --verify --strict "$root/Suihang"
/usr/bin/plutil -lint "$agent" >/dev/null
/bin/launchctl print "gui/$(id -u)/$label" | grep -F 'state = running' >/dev/null
/usr/bin/python3 - "$root" <<'PY'
from pathlib import Path
from subprocess import check_output
import sys, os, ipaddress
root=Path(sys.argv[1])
for item in [root,root/'target',root/'host_ed25519',root/'paired_key',root/'sshd_config',root/'Suihang']:
    if item.is_symlink() or item.stat().st_uid!=os.getuid() or item.stat().st_mode & 0o077:
        raise SystemExit('权限异常 '+item.name)
settings=check_output(['/usr/sbin/sshd','-T','-f',str(root/'sshd_config')],text=True)
lines=settings.lower().splitlines()
for row in ['authenticationmethods publickey','pubkeyacceptedalgorithms ssh-ed25519','passwordauthentication no','permittty no','disableforwarding yes','permituserenvironment no','permituserrc no','permitrootlogin no','kbdinteractiveauthentication no','port 49272',f"ForceCommand exec '{root}/Suihang' request",f'AuthorizedKeysFile {root}/paired_key']:
    if row.lower() not in lines: raise SystemExit('不符合预期 '+row)
ips=[s.split()[1].split(':')[0] for s in lines if s.startswith('listenaddress ')]
if not ips or any(not ipaddress.ip_address(ip).is_private or ip=='0.0.0.0' for ip in ips):
    raise SystemExit('地址范围异常')
key=(root/'paired_key').read_text().splitlines()
if len(key)!=1 or not key[0].startswith('restrict ssh-ed25519 '): raise SystemExit('配对公钥数量或类型异常')
if Path('local/ipad.pub').exists() and key[0].split()[1:3]!=Path('local/ipad.pub').read_text().split()[:2]:
    raise SystemExit('配对公钥不一致')
live=check_output(['/usr/sbin/lsof','-nP','-a','-u',str(os.getuid()),'-c','sshd','-iTCP:49272','-sTCP:LISTEN','-Fn'],text=True)
if {i[1:] for i in live.splitlines() if i.startswith('n')}!=set(ip+':49272' for ip in ips):
    raise SystemExit('监听地址与配置不一致')
print('签名、登录项、密钥范围、受限指令和局域网监听均通过')
PY
"$root/Suihang" probe
