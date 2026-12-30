#!/usr/bin/env bash
# Version 2.2.3 - Debian / Ubuntu OpenSSH server. Run as root or with sudo.
set -Eeuo pipefail
umask 077
[[ $EUID -eq 0 ]] || { echo 'Run: sudo bash setup-ssh-key-v2.2.3.sh'; exit 1; }
for cmd in sshd ssh-keygen getent runuser systemctl awk python3 flock; do
  command -v "$cmd" >/dev/null || { echo "Missing command: $cmd"; exit 1; }
done
exec 9>/run/lock/setup-ssh-key.lock
flock -n 9 || { echo "Another instance is running."; exit 1; }
cfg=/etc/ssh/sshd_config
[[ -f $cfg && ! -L $cfg ]] || { echo 'Unsupported sshd_config path'; exit 1; }
sshd -t
service=''
for unit in ssh.service sshd.service; do
  if systemctl is-active --quiet "$unit"; then service=$unit; break; fi
done
[[ -n $service ]] || { echo 'No active SSH service found; socket-only/custom service is not supported.'; exit 1; }
default_user=${SUDO_USER:-$(id -un)}
read -r -p "SSH login user [$default_user]: " target
target=${target:-$default_user}
entry=$(getent passwd "$target") || { echo 'User does not exist'; exit 1; }
IFS=: read -r target _ uid gid _ home shell <<< "$entry"
[[ $home == /* && -d $home ]] || { echo 'Home directory not found'; exit 1; }
case "$shell" in */nologin|*/false) echo 'User has a non-login shell'; exit 1;; esac
read -r -p 'Paste the full SSH PUBLIC key (one line): ' key
key=${key%$'\r'}
read -r kind blob comment <<< "$key"
case "$kind" in ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ;; *) echo 'Unsupported or invalid public key type'; exit 1;; esac
[[ ${blob:-} =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || { echo 'Invalid key encoding'; exit 1; }
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
printf '%s\n' "$key" > "$tmp"
fingerprint=$(ssh-keygen -lf "$tmp") || { echo 'Invalid public key'; exit 1; }
echo "$fingerprint"
read -r client_ip _ server_ip server_port <<< "${SSH_CONNECTION:-127.0.0.1 0 127.0.0.1 22}"
context="user=$target,host=$client_ip,addr=$client_ip,laddr=$server_ip,lport=$server_port"
effective() { sshd -T -C "$context"; }
current=$(effective)
getoptval() { awk -v k="$1" '$1==k {$1=""; sub(/^ /, ""); print; exit}' ; }
oldpaths=$(getoptval authorizedkeysfile <<< "$current")
# Preserve nonstandard authorized key paths; don't overwrite customized security policy.
case " $oldpaths " in *' .ssh/authorized_keys '*|*' %h/.ssh/authorized_keys '*|*" $home/.ssh/authorized_keys "*) paths='' ;; *)
  echo "Custom AuthorizedKeysFile: $oldpaths"
  read -r -p 'Add the standard path to the GLOBAL configuration? [y/N]: ' answer
  [[ $answer =~ ^[Yy]$ ]] || exit 1
  if [[ $oldpaths == none ]]; then paths='.ssh/authorized_keys'; else paths=".ssh/authorized_keys $oldpaths"; fi
;; esac
rootmode=''
if [[ $uid == 0 ]]; then
  oldroot=$(getoptval permitrootlogin <<< "$current")
  case "$oldroot" in yes|prohibit-password|without-password) ;; *)
    read -r -p "Root login policy is $oldroot. Enable root key login (prohibit-password)? [y/N]: " answer
    [[ $answer =~ ^[Yy]$ ]] || exit 1
    rootmode=prohibit-password
  ;; esac
fi
# Run home-directory writes as the target user, not as privileged root.
runuser -u "$target" -- bash -s -- "$home" "$key" "$blob" <<'USER_SCRIPT'
set -Eeuo pipefail
umask 077
home=$1; key=$2; blob=$3
cd -- "$home"
[[ ! -L .ssh ]] || { echo '.ssh is a symlink; refusing to modify'; exit 1; }
mkdir -p -- .ssh
[[ -O .ssh ]] || { echo "Wrong .ssh owner; repair manually"; exit 1; }
chmod 700 -- .ssh
f=.ssh/authorized_keys
[[ ! -L $f && ( ! -e $f || -f $f ) ]] || { echo 'Unsafe authorized_keys path'; exit 1; }
[[ ! -e $f || -O $f ]] || { echo "Wrong authorized_keys owner; repair manually"; exit 1; }
touch -- "$f"
chmod 600 -- "$f"
if awk -v b="$blob" '{for(i=2;i<=NF;i++) if($i==b && $(i-1) ~ /^(ssh-|ecdsa-|sk-)/) found=1} END{exit !found}' "$f"; then
  echo 'Key already present. Existing key options, if any, are preserved.'
else
  if [[ -s $f ]]; then cp -p -- "$f" "$f.bak.$(date +%Y%m%d-%H%M%S).$$"; fi
  printf '\n%s\n' "$key" >> "$f"
  echo 'Public key installed.'
fi
USER_SCRIPT
# Manage exactly one delimited block. Preserve all other configuration.
# Refuse global hardening if any Match directive or ambiguous Include exists.
check_global_policy() {
  python3 - "$cfg" <<'PY_CHECK'
import glob, os, shlex, sys
seen=set()
def scan(path, stack=()):
    path=os.path.realpath(path)
    if path in stack: raise ValueError('Recursive Include: '+path)
    if path in seen: return
    seen.add(path)
    with open(path) as f:
        for n,line in enumerate(f,1):
            parts=shlex.split(line,comments=True)
            if not parts: continue
            # OpenSSH also accepts keyword=value and keyword = value.
            first=parts.pop(0)
            key,sep,val=first.partition('=')
            if sep and val: parts.insert(0,val)
            if parts and parts[0]=='=': parts.pop(0)
            elif parts and parts[0].startswith('='): parts[0]=parts[0][1:]
            key=key.lower()
            if key=='match': raise ValueError(f'Match policy at {path}:{n}; manual review required')
            if key=='include':
                for pattern in parts:
                    if any(c in pattern for c in '%~$\\') or not pattern:
                        raise ValueError('Unsupported Include pattern: '+pattern)
                    if not os.path.isabs(pattern): pattern=os.path.join('/etc/ssh',pattern)
                    for child in sorted(glob.glob(pattern)): scan(child,stack+(path,))
try: scan(sys.argv[1])
except (OSError,ValueError) as e:
    print(e,file=sys.stderr); sys.exit(1)
PY_CHECK
}
apply_config() {
  local stage=$1 backup candidate output rootout
  if [[ $stage == harden ]]; then
    check_global_policy || { echo 'Global hardening skipped; existing key remains installed.'; return 1; }
  fi
  candidate=$(mktemp /etc/ssh/.sshd_config.XXXXXXXX)
  cp -p -- "$cfg" "$candidate"
  if ! python3 - "$cfg" "$candidate" "$stage" "$paths" "$rootmode" <<'PY_EDIT'
import sys,re
src,dst,stage,paths,rootmode=sys.argv[1:]
start='# BEGIN setup-ssh-key managed settings'
end='# END setup-ssh-key managed settings'
s=open(src).read()
pat=re.compile(r'^'+re.escape(start)+r'\n(.*?)^'+re.escape(end)+r'\n?',re.M|re.S)
m=list(pat.finditer(s))
if s.count(start)!=len(m) or s.count(end)!=len(m) or len(m)>1:
    sys.exit('Malformed managed block; refusing to edit')
settings={}
if m:
    for line in m[0].group(1).splitlines():
        if line.strip():
            k,v=line.split(None,1); settings[k]=v
settings['PubkeyAuthentication']='yes'
if paths: settings['AuthorizedKeysFile']=paths
if rootmode: settings['PermitRootLogin']=rootmode
if stage=='harden':
    settings.update(PermitRootLogin='prohibit-password',PasswordAuthentication='no',KbdInteractiveAuthentication='no',AuthenticationMethods='publickey',PermitEmptyPasswords='no')
body=pat.sub('',s)
with open(dst,'w') as f:
    f.write(start+'\n'+''.join(k+' '+v+'\n' for k,v in settings.items())+end+'\n'+body)
PY_EDIT
  then rm -f -- "$candidate"; return 1; fi
  if ! sshd -t -f "$candidate" || ! output=$(sshd -T -f "$candidate" -C "$context"); then
    rm -f -- "$candidate"; echo 'Config validation failed; original unchanged.'; return 1
  fi
  if [[ $(getoptval pubkeyauthentication <<< "$output") != yes ]]; then
    rm -f -- "$candidate"; echo 'Public key authentication overridden by custom policy.'; return 1
  fi
  case " $(getoptval authorizedkeysfile <<< "$output") " in *' .ssh/authorized_keys '*|*' %h/.ssh/authorized_keys '*|*" $home/.ssh/authorized_keys "*) ;; *) rm -f -- "$candidate"; echo 'AuthorizedKeysFile overridden by Match policy.'; return 1;; esac
  if [[ $uid == 0 ]]; then
    case "$(getoptval permitrootlogin <<< "$output")" in yes|prohibit-password|without-password) ;; *) rm -f -- "$candidate"; echo 'Root login still restricted by policy.'; return 1;; esac
  fi
  if [[ $stage == harden ]]; then
    if ! rootout=$(sshd -T -f "$candidate" -C "user=root,host=$client_ip,addr=$client_ip,laddr=$server_ip,lport=$server_port"); then rm -f -- "$candidate"; return 1; fi
    for out in "$output" "$rootout"; do
      if [[ $(getoptval passwordauthentication <<< "$out") != no || $(getoptval kbdinteractiveauthentication <<< "$out") != no || $(getoptval authenticationmethods <<< "$out") != publickey || $(getoptval pubkeyauthentication <<< "$out") != yes ]]; then
        rm -f -- "$candidate"; echo 'Key-only policy validation failed.'; return 1
      fi
    done
    case "$(getoptval permitrootlogin <<< "$rootout")" in prohibit-password|without-password) ;; *) rm -f -- "$candidate"; echo 'Root policy validation failed.'; return 1;; esac
  fi
  if cmp -s "$cfg" "$candidate"; then rm -f -- "$candidate"; echo 'Configuration already up to date; no backup or reload needed.'; return 0; fi
  backup=$(mktemp /etc/ssh/sshd_config.backup.XXXXXXXX)
  cp -p -- "$cfg" "$backup"
  mv -f -- "$candidate" "$cfg"
  if ! sshd -t || ! systemctl reload "$service"; then
    cp -p -- "$backup" "$cfg"
    if ! systemctl reload "$service"; then echo 'WARNING: rollback reload failed; use console.'; fi
    echo "Reload failed; configuration restored from $backup"; return 1
  fi
  echo "SSH configuration reloaded. Backup: $backup"
}
if [[ $(getoptval pubkeyauthentication <<< "$current") != yes || -n $paths || -n $rootmode ]]; then
  apply_config initial
else
  echo 'Existing SSH configuration already enables the standard public key path; no config change needed.'
fi
echo "Target user: $target | Key file: $home/.ssh/authorized_keys"
echo "Fingerprint: $fingerprint"
effective | grep -E '^(pubkeyauthentication|authorizedkeysfile|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|strictmodes) '
echo 'Enforcing public-key-only SSH globally; root key login will be permitted.'
echo 'WARNING: All SSH users need working keys. Keep this session OPEN and ensure console access is available.'
apply_config harden
echo 'Effective SSH settings after hardening:'
effective | grep -E '^(pubkeyauthentication|authorizedkeysfile|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|strictmodes) '
echo "Test a SECOND SSH session: ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no $target@YOUR_VPS_IP"
# Install Fail2ban only after the SSH configuration stage has succeeded.
configure_fail2ban() (
  set -Eeuo pipefail
  echo 'Configuring Fail2ban for SSH...'
  ports=$(sshd -T | awk '$1=="port" {print $2}' | sort -nu | paste -sd, -)
  [[ $ports =~ ^[0-9]+(,[0-9]+)*$ ]] || { echo 'Cannot determine SSH ports'; exit 1; }
  # Include the port of the existing connection (e.g. a service-level override).
  if [[ -n ${SSH_CONNECTION:-} && $server_port =~ ^[0-9]+$ ]]; then
    ports=$(printf '%s\n' "$ports" "$server_port" | tr ',' '\n' | sort -nu | paste -sd, -)
  fi
  if ! dpkg -s fail2ban python3-systemd >/dev/null 2>&1 || ! command -v fail2ban-client >/dev/null; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y fail2ban python3-systemd
  fi
  jail=/etc/fail2ban/jail.d/zz-setup-ssh-key.local
  [[ ! -L $jail && ( ! -e $jail || -f $jail ) ]] || { echo 'Unsafe jail path'; exit 1; }
  candidate=$(mktemp /etc/fail2ban/jail.d/.setup-ssh-key.XXXXXXXX)
  backup=''; changed=0; committed=0
  was_active=0
  if systemctl is-active --quiet fail2ban; then was_active=1; fi
  # systemd may report active before the daemon has created its socket.
  wait_f2b() {
    local i
    for ((i=0; i<30; i++)); do
      if fail2ban-client ping >/dev/null 2>&1; then return 0; fi
      sleep 1
    done
    return 1
  }
  wait_jail() {
    local i
    for ((i=0; i<30; i++)); do
      if fail2ban-client status sshd >/dev/null 2>&1; then return 0; fi
      sleep 1
    done
    return 1
  }
  diagnostics() {
    systemctl status fail2ban --no-pager -l >&2 || true
    journalctl -u fail2ban -n 50 --no-pager >&2 || true
  }
  cleanup() {
    rc=$?
    trap - EXIT
    if [[ $committed == 0 && $rc != 0 ]]; then diagnostics; fi
    if [[ $committed == 0 && $changed == 1 ]]; then
      if [[ -n $backup ]]; then cp -p -- "$backup" "$jail"; else rm -f -- "$jail"; fi
      if [[ $was_active == 1 ]]; then
        if ! wait_f2b || ! fail2ban-client reload; then
          echo 'WARNING: Fail2ban rollback reload failed; restarting with restored configuration.' >&2
          systemctl restart fail2ban && wait_f2b || echo 'WARNING: Fail2ban rollback restart failed.' >&2
        fi
      else
        systemctl stop fail2ban || true
      fi
      echo 'Fail2ban jail configuration rolled back.' >&2
    fi
    rm -f -- "$candidate"
    exit "$rc"
  }
  trap cleanup EXIT
  cat > "$candidate" <<EOF
# Managed by setup-ssh-key V2.2.3
[sshd]
enabled = true
port = $ports
protocol = tcp
backend = systemd
filter = sshd[mode=aggressive]
maxretry = 3
findtime = 1800
bantime = 172800
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 2592000
usedns = no
EOF
  # Retain the distribution's ban action and any existing ignoreip settings.
  if ! cmp -s "$candidate" "$jail"; then
    if [[ -e $jail ]]; then
      backup=$(mktemp /etc/fail2ban/jail.d/.setup-ssh-key.backup.XXXXXXXX)
      cp -p -- "$jail" "$backup"
    fi
    changed=1
    mv -f -- "$candidate" "$jail"
  fi
  fail2ban-client -t
  # Detect later overrides before applying. Inspect the parsed configuration.
  dump=$(fail2ban-client -d)
  python3 - "$ports" "$dump" <<'PY_F2B'
import ast,sys,re
def seconds(value):
    m=re.fullmatch(r"(\d+)\s*([smhdw]?)", str(value).strip(), re.I)
    if not m: raise ValueError("Unsupported time value: "+str(value))
    return int(m[1])*{"":1,"s":1,"m":60,"h":3600,"d":86400,"w":604800}[m[2].lower()]
ports,dump=sys.argv[1:]
commands=[]
for line in dump.splitlines():
    try: v=ast.literal_eval(line)
    except (ValueError,SyntaxError): continue
    if isinstance(v,list): commands.append(v)
for key,val in [('maxretry',3),('findtime',1800),('bantime',172800)]:
    matches=[c[3] for c in commands if len(c)>=4 and c[:3]==['set','sshd',key]]
    if not matches or (int(matches[-1]) if key=="maxretry" else seconds(matches[-1]))!=val: sys.exit('Unexpected effective sshd '+key)
if not any(len(c)>=3 and c[:2]==['add','sshd'] and str(c[2]).startswith('systemd') for c in commands):
    sys.exit('Unexpected sshd backend or jail not enabled')
PY_F2B
  if systemctl is-active --quiet fail2ban; then
    # An active service may not yet have a listening socket.
    if wait_f2b; then
      fail2ban-client reload
    else
      echo 'Fail2ban socket not ready; attempting one controlled restart.'
      systemctl restart fail2ban
    fi
  else
    systemctl start fail2ban
  fi
  if ! wait_f2b || ! wait_jail; then
    echo 'Fail2ban daemon or sshd jail did not become ready.' >&2
    exit 1
  fi
  # Check live settings even when the on-disk configuration has not changed.
  for pair in maxretry:3 findtime:1800 bantime:172800; do
    k=${pair%:*}; v=${pair#*:}
    actual=$(fail2ban-client get sshd "$k")
    if [[ $actual != "$v" ]]; then
      fail2ban-client reload
      wait_f2b && wait_jail || exit 1
      [[ $(fail2ban-client get sshd "$k") == "$v" ]] || exit 1
    fi
  done
  fail2ban-client status sshd
  systemctl enable fail2ban
  committed=1
  echo "Fail2ban enabled for SSH TCP port(s): $ports"
  echo 'Policy: 3 failures / 30 minutes; initial ban 48 hours; incremental ban up to 30 days.'
  echo "Jail: $jail"
  echo 'WARNING: No dynamic client IP is automatically whitelisted. Keep console access available.'
  echo 'Unban from console: fail2ban-client set sshd unbanip YOUR_IP'
)
# Do not disable errexit inside the subshell by calling it in an if-condition.
set +e
configure_fail2ban
f2b_rc=$?
set -e
if [[ $f2b_rc != 0 ]]; then
  echo 'WARNING: Fail2ban setup failed. SSH key changes remain applied. Review the errors above.' >&2
  exit "$f2b_rc"
fi
echo 'Done. Keep the original session open until a new login has been verified.' 
