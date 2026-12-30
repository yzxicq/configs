#!/usr/bin/env bash
# SSH Key Security Setup v3.0 | Debian 12/13, Ubuntu (standard systemd OpenSSH)
# No package installs, Python, firewall edits, or Fail2ban changes.
# Run as root or sudo. Keep a working SSH session and provider console available.
set -Eeuo pipefail
umask 077
export LC_ALL=C
VERSION=3.0
BEGIN='# BEGIN setup-ssh-key managed settings'
END='# END setup-ssh-key managed settings'
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
val() { awk -v k="$1" '$1==k {sub(/^[^[:space:]]+[[:space:]]+/, ""); print; exit}'; }
# Conservative recursive configuration scan. Unusual Include syntax is rejected,
# not silently interpreted; OpenSSH remains the authority for syntax validation.
scan_config() {
    local file="$1" depth="${2:-0}" line keyword rest pattern child
    local -a patterns=()
    (( depth < 16 )) || { warn 'Include nesting too deep or cyclic'; return 1; }
    [[ -f $file && -r $file ]] || { warn "Cannot inspect: $file"; return 1; }
    while IFS= read -r line || [[ -n $line ]]; do
        line="${line#"${line%%[![:space:]]*}"}"
        [[ -z $line || $line == \#* ]] && continue
        if ! [[ $line =~ ^([A-Za-z][A-Za-z0-9]*)([[:space:]=]|$) ]]; then
            warn "Unsupported directive syntax in $file"; return 1
        fi
        keyword=${BASH_REMATCH[1],,}
        case "$keyword" in
          match) warn "Match directive found in $file; manual review required"; return 1 ;;
          include)
            rest=${line#"${BASH_REMATCH[1]}"}
            rest="${rest#"${rest%%[![:space:]]*}"}"
            rest=${rest#=}
            # An inline comment is safe only after whitespace; otherwise refuse.
            if [[ $rest == *#* ]]; then
                local prefix=${rest%%#*}
                [[ $prefix == *[[:space:]] ]] || { warn "Ambiguous Include comment in $file"; return 1; }
                rest=$prefix
            fi
            # Support standard Debian/Ubuntu wildcard Includes only.
            read -r -a patterns <<< "$rest"
            (( ${#patterns[@]} )) || { warn "Empty Include in $file"; return 1; }
            for pattern in "${patterns[@]}"; do
                if ! [[ $pattern =~ ^[a-zA-Z0-9_./*?-]+$ ]]; then
                    warn "Nonstandard Include pattern in $file: $pattern"; return 1
                fi
                [[ $pattern == /* ]] || pattern="/etc/ssh/$pattern"
                while IFS= read -r child; do
                    [[ -n $child ]] || continue
                    scan_config "$child" "$((depth+1))" || return 1
                done < <(compgen -G "$pattern" | sort || true)
            done ;;
        esac
    done < "$file"
    return 0
}
# Preserve unmanaged lines and migrate the v2.x delimited block.
# Reject duplicate/unbalanced markers or unexpected custom managed directives.
split_config() {
    local src=$1 body=$2 oldpath=$3
    awk -v b="$BEGIN" -v e="$END" -v out="$oldpath" '
      $0==b {if(inside || seen++) bad=1; inside=1; next}
      $0==e {if(!inside) bad=1; inside=0; next}
      index($0,b) || index($0,e) {bad=1; next}
      inside {
        if ($0 ~ /^[[:space:]]*(#|$)/) next
        k=tolower($1)
        if(k=="authorizedkeysfile") {
          if(pathseen++) bad=1
          print $0 > out
        } else if(k !~ /^(pubkeyauthentication|authenticationmethods|permitrootlogin|passwordauthentication|kbdinteractiveauthentication|permitemptypasswords|strictmodes|maxauthtries|maxsessions|logingracetime|maxstartups|loglevel)$/) bad=1
        next
      }
      {print}
      END {if(inside || bad) exit 1}
    ' "$src" > "$body"
}
# Keep stricter existing numeric limits (zero LoginGraceTime means unlimited).
cap() { local actual=$1 limit=$2; [[ $actual =~ ^[0-9]+$ ]] || return 1; if ((10#$actual < limit)); then printf '%s' "$actual"; else printf '%s' "$limit"; fi; }
write_candidate() {
    local src=$1 output=$2 work=$3 current=$4 tries sessions grace starts rate full old
    : > "$work/oldpath"
    split_config "$src" "$work/body" "$work/oldpath" || return 1
    tries=$(cap "$(val maxauthtries <<< "$current")" 3) || return 1
    sessions=$(cap "$(val maxsessions <<< "$current")" 5) || return 1
    old=$(val logingracetime <<< "$current")
    [[ $old == 0 ]] && old=60
    grace=$(cap "$old" 60) || return 1
    old=$(val maxstartups <<< "$current")
    [[ $old =~ ^([0-9]+):([0-9]+):([0-9]+)$ ]] || return 1
    starts=${BASH_REMATCH[1]}; rate=${BASH_REMATCH[2]}; full=${BASH_REMATCH[3]}
    starts=$(cap "$starts" 10); full=$(cap "$full" 30)
    (( rate >= 30 )) || rate=30
    {
        printf '%s\n' "$BEGIN"
        cat <<EOF
PubkeyAuthentication yes
AuthenticationMethods publickey
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
StrictModes yes
MaxAuthTries $tries
MaxSessions $sessions
LoginGraceTime $grace
MaxStartups $starts:$rate:$full
LogLevel VERBOSE
EOF
        cat "$work/oldpath"
        printf '%s\n' "$END"
        cat "$work/body"
    } > "$output"
}
has_standard_path() {
    local paths="$1" home="$2" path
    local -a entries
    read -r -a entries <<< "$paths"
    for path in "${entries[@]}"; do
        [[ $path == .ssh/authorized_keys || $path == %h/.ssh/authorized_keys || $path == "$home/.ssh/authorized_keys" ]] && return 0
    done
    return 1
}
verify_policy() {
    local output=$1
    [[ $(val pubkeyauthentication <<< "$output") == yes &&
       $(val authenticationmethods <<< "$output") == publickey &&
       $(val passwordauthentication <<< "$output") == no &&
       $(val kbdinteractiveauthentication <<< "$output") == no &&
       $(val permitemptypasswords <<< "$output") == no &&
       $(val strictmodes <<< "$output") == yes ]] || return 1
    case "$(val permitrootlogin <<< "$output")" in without-password|prohibit-password) ;; *) return 1;; esac
}
# Key algorithm must be acceptable by the candidate without enabling legacy SHA-1 RSA.
algorithm_allowed() {
    local alg=$1 accepted=",$2,"
    case "$alg" in
      ssh-rsa) [[ $accepted == *,rsa-sha2-256,* || $accepted == *,rsa-sha2-512,* || $accepted == *,ssh-rsa,* ]] ;;
      *) [[ $accepted == *,"$alg",* ]] ;;
    esac
}
# Root only touches config; key-file operations run with the target user's rights.
install_key() {
    runuser -u "$target" -- bash -s -- "$home" "$key" "$kind" "$blob" <<'KEY_SCRIPT'
set -Eeuo pipefail
umask 077
export LC_ALL=C
home=$1; key=$2; kind=$3; blob=$4
cd -- "$home"
mode=$(stat -c %a .)
owner=$(stat -c %u .)
[[ $owner == "$(id -u)" || $owner == 0 ]] || { echo 'Unexpected home owner' >&2; exit 1; }
(( (8#$mode & 022) == 0 )) || { echo 'Home directory is group/world writable; repair it manually' >&2; exit 1; }
[[ ! -L .ssh ]] || { echo 'Symlink .ssh; manual review required' >&2; exit 1; }
mkdir -p -- .ssh
[[ -d .ssh && -O .ssh ]] || { echo 'Unexpected .ssh owner/type' >&2; exit 1; }
chmod 700 -- .ssh
f=.ssh/authorized_keys
[[ ! -L $f && ( ! -e $f || -f $f ) ]] || { echo 'Unsafe authorized_keys path' >&2; exit 1; }
if [[ -e $f ]]; then
    [[ -O $f && $(stat -c %h "$f") == 1 ]] || { echo 'Unexpected authorized_keys owner or hardlinks' >&2; exit 1; }
    chmod 600 -- "$f"
    # Parse first two/three tokens respecting quoted options. Do not mistake a
    # commented or restricted key for a normal unrestricted authorized key.
    presence=$(awk -v k="$kind" -v b="$blob" '
      /^[[:space:]]*($|#)/ {next}
      {
        n=0; tok=""; quoted=0; escaped=0
        for(i=1;i<=length($0);i++){
          c=substr($0,i,1)
          if(escaped){tok=tok c;escaped=0;continue}
          if(c=="\\"){tok=tok c;escaped=1;continue}
          if(c=="\""){quoted=!quoted;tok=tok c;continue}
          if(!quoted && c ~ /[[:space:]]/){
            if(tok!=""){a[++n]=tok;tok="";if(n==3)break}
          } else tok=tok c
        }
        if(tok!="" && n<3)a[++n]=tok
        if(n>=2 && a[1]==k && a[2]==b) plain=1
        if(n>=3 && a[2]==k && a[3]==b) restricted=1
      }
      END {if(restricted)print "restricted";else if(plain)print "plain";else print "new"}
    ' "$f")
    case "$presence" in
      plain) echo 'Public key already present; no duplicate added.'; exit 0 ;;
      restricted) echo 'Same key exists with authorization options. Refusing to bypass those restrictions.' >&2; exit 1 ;;
    esac
fi
backup=''
t=$(mktemp .ssh/.authorized_keys.XXXXXXXX)
trap 'rm -f -- "$t"' EXIT
if [[ -e $f ]]; then
    backup=$(mktemp .ssh/authorized_keys.bak.XXXXXXXX)
    cp -p -- "$f" "$backup"
    cp -p -- "$backup" "$t"
    printf '\n' >> "$t"
    printf 'Existing authorized_keys backed up: %s\n' "$home/$backup"
fi
printf '%s\n' "$key" >> "$t"
chmod 600 -- "$t"
if [[ -n ${backup:-} ]]; then
    [[ ! -L $f && -O $f && -f $f && $(stat -c %h "$f") == 1 ]] &&
        cmp -s -- "$backup" "$f" || { echo 'authorized_keys changed during setup; refusing to overwrite' >&2; exit 1; }
else
    [[ ! -e $f && ! -L $f ]] || { echo 'authorized_keys appeared during setup; refusing to overwrite' >&2; exit 1; }
fi
mv -fT -- "$t" "$f"
echo 'Public key installed.'
KEY_SCRIPT
}
cleanup() {
    local rc=$? restore
    trap - EXIT HUP INT TERM
    set +e
    if [[ ${pending:-0} == 1 ]]; then
        warn 'SSH change failed or was interrupted; restoring original configuration.'
        restore=$(mktemp "${cfg%/*}/.sshd-restore.XXXXXXXX")
        if [[ -n $restore ]] && cp -a -- "$backup" "$restore" &&
           mv -fT -- "$restore" "$cfg" && sshd -t && systemctl reload "$service"; then
            warn "SSH configuration restored from $backup; added public key retained."
        else
            warn "Automatic rollback failed; use provider console. Backup: $backup"
        fi
        [[ -z $restore ]] || rm -f -- "$restore"
        (( rc != 0 )) || rc=1
    fi
    [[ -z ${candidate:-} ]] || rm -f -- "$candidate"
    [[ -z ${work:-} ]] || rm -rf -- "$work"
    exit "$rc"
}
main() {
    local cmd entry login_shell uid gid default_user client_ip server_ip server_port context rootcontext
    local current after rootout actual fingerprint service_exec envfiles envopts preflight
    [[ ${1:-} != --help && ${1:-} != -h ]] || {
        printf 'SSH Key Security Setup v%s\nUsage: sudo bash %s [--status]\n' "$VERSION" "$0"; return 0;
    }
    [[ $# == 0 || ( $# == 1 && $1 == --status ) ]] || die 'Unknown arguments; use --help.'
    [[ $EUID == 0 ]] || die 'Run as root or with sudo.'
    for cmd in sshd ssh-keygen getent runuser systemctl awk flock stat cmp mktemp cp mv sort id; do
        command -v "$cmd" >/dev/null || die "Missing system command: $cmd (no packages installed automatically)."
    done
    cfg=/etc/ssh/sshd_config
    [[ -f $cfg && ! -L $cfg && $(stat -c %u "$cfg") == 0 && $(stat -c %h "$cfg") == 1 ]] || die 'Nonstandard sshd_config ownership or file type.'
    sshd -t || die 'Existing SSH configuration invalid; no changes made.'
    if [[ ${1:-} == --status ]]; then
        sshd -T | grep -E '^(port|permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|authorizedkeysfile|strictmodes|maxauthtries|maxsessions|logingracetime|maxstartups|loglevel) '
        systemctl is-active ssh.service || true
        return
    fi
    exec 9>/run/lock/setup-ssh-key.lock
    flock -n 9 || die 'Another setup instance is running.'
    service=''
    for cmd in ssh.service sshd.service; do
        if systemctl is-active --quiet "$cmd"; then service=$cmd; break; fi
    done
    [[ -n $service ]] || die 'No active standard SSH service. Socket-only/custom units require manual review.'
    service_exec=$(systemctl show "$service" -p ExecStart --value)
    case "$service_exec" in
      *'argv[]=/usr/sbin/sshd -D ;'*|*'argv[]=/usr/sbin/sshd -D $SSHD_OPTS ;'*) ;;
      *) die 'Custom SSH service command line detected; review manually.' ;;
    esac
    envfiles=$(systemctl show "$service" -p EnvironmentFiles --value)
    case "$envfiles" in ''|'/etc/default/ssh (ignore_errors=yes)'|'/etc/default/ssh (ignore_errors=no)') ;; *) die 'Custom SSH service environment files; review manually.';; esac
    envopts=$(systemctl show "$service" -p Environment --value)
    [[ $envopts != *SSHD_OPTS=* ]] || die 'SSH service environment overrides SSHD_OPTS; review manually.'
    if [[ -r /etc/default/ssh ]]; then
        # Do not source shell configuration as root just to inspect it.
        awk '/^[[:space:]]*(#|$)/{next} /^[[:space:]]*SSHD_OPTS[[:space:]]*=/ {
          x=$0; sub(/^[^=]*=[[:space:]]*/, "", x); sub(/[[:space:]]*#.*/, "", x); sub(/[[:space:]]+$/, "", x);
          if(x!="" && x!="\"\"" && x!="\047\047") bad=1; next
        } {bad=1} END{exit bad}' /etc/default/ssh || die 'Nonstandard /etc/default/ssh options; review manually.'
    fi
    scan_config "$cfg" || die 'Special SSH policy detected; no changes made.'
    echo "SSH Key Security Setup v$VERSION (no package installations)"
    warn 'This enforces key-only SSH for ALL users and allows root key authentication.'
    warn 'Keep this session OPEN; ensure your private key and provider console are available.'
    default_user=${SUDO_USER:-$(id -un)}
    read -r -p "SSH login user [$default_user]: " target || die 'No user supplied.'
    target=${target:-$default_user}
    [[ $target =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*\$?$ ]] || die 'Unsupported user name.'
    entry=$(getent passwd "$target") || die 'User does not exist.'
    IFS=: read -r target _ uid gid _ home login_shell <<< "$entry"
    [[ $home == /* && -d $home && $home != / && -x $login_shell ]] || die 'Invalid home directory or login shell.'
    case "$login_shell" in */nologin|*/false) die 'Account has a non-login shell.';; esac
    read -r -p 'Paste the full SSH PUBLIC key (one line): ' key || die 'No public key supplied.'
    key=${key%$'\r'}
    read -r kind blob _ <<< "$key"
    case "$kind" in ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com) ;; *) die 'Unsupported public key format.';; esac
    [[ ${blob:-} =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || die 'Invalid public key encoding.'
    work=$(mktemp -d); candidate=''; backup=''; pending=0
    trap cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    printf '%s %s\n' "$kind" "$blob" > "$work/key.pub"
    fingerprint=$(ssh-keygen -lf "$work/key.pub") || die 'Invalid public key.'
    echo "$fingerprint"
    read -r client_ip _ server_ip server_port <<< "${SSH_CONNECTION:-127.0.0.1 0 127.0.0.1 22}"
    context="user=$target,host=$client_ip,addr=$client_ip,laddr=$server_ip,lport=$server_port"
    rootcontext="user=root,host=$client_ip,addr=$client_ip,laddr=$server_ip,lport=$server_port"
    current=$(sshd -T -C "$context") || die 'Cannot inspect effective policy.'
    has_standard_path "$(val authorizedkeysfile <<< "$current")" "$home" || die 'Nonstandard AuthorizedKeysFile; no changes made.'
    # Preserve original exactly and build a single candidate on the same filesystem.
    cp -a -- "$cfg" "$work/original"
    candidate=$(mktemp /etc/ssh/.sshd_config.XXXXXXXX)
    cp -a -- "$cfg" "$candidate"
    write_candidate "$work/original" "$candidate" "$work" "$current" || die 'Malformed managed block or unsupported configuration.'
    sshd -t -f "$candidate" || die 'Candidate SSH configuration invalid.'
    after=$(sshd -T -f "$candidate" -C "$context") || die 'Candidate effective policy failed.'
    rootout=$(sshd -T -f "$candidate" -C "$rootcontext") || die 'Candidate root policy failed.'
    verify_policy "$after" && verify_policy "$rootout" || die 'Candidate does not enforce the required SSH authentication policy.'
    has_standard_path "$(val authorizedkeysfile <<< "$after")" "$home" || die 'Standard key path not effective.'
    algorithm_allowed "$kind" "$(val pubkeyacceptedalgorithms <<< "$after")" || die 'Key algorithm not accepted by current SSH policy.'
    # Ensure existing service listeners/ports have not been altered.
    [[ $(grep -E '^(port|listenaddress|addressfamily) ' <<< "$current") == "$(grep -E '^(port|listenaddress|addressfamily) ' <<< "$after")" ]] || die 'Unexpected SSH listener change.'
    if awk '$1 ~ /^(allowusers|denyusers|allowgroups|denygroups)$/ || ($1 ~ /^(revokedkeys|forcecommand|chrootdirectory)$/ && $2!="none") {found=1} END {exit !found}' <<< "$after"; then
        warn 'Existing account restrictions, revocation, or forced commands may apply; they are not changed.'
    fi
    cmp -s "$cfg" "$work/original" || die 'SSH configuration changed during preflight; run again.'
    install_key || die 'Public key installation failed; SSH config unchanged.'
    if cmp -s "$cfg" "$candidate"; then
        echo 'Configuration already up to date; no SSH config backup or reload needed.'
    else
        cmp -s "$cfg" "$work/original" || die 'SSH configuration changed externally; added key retained, no config overwritten.'
        backup=$(mktemp /etc/ssh/sshd_config.backup.XXXXXXXX)
        cp -a -- "$cfg" "$backup"
        pending=1
        mv -fT -- "$candidate" "$cfg"
        sshd -t || die 'Installed configuration validation failed.'
        systemctl reload "$service" || die 'SSH reload failed.'
        systemctl is-active --quiet "$service" || die 'SSH service not active after reload.'
        actual=$(sshd -T -C "$context") || die 'Post-reload policy check failed.'
        verify_policy "$actual" || die 'Post-reload authentication policy mismatch.'
        [[ $actual == "$after" ]] || die 'Effective SSH configuration changed unexpectedly after reload.'
        pending=0
        echo "SSH configuration reloaded. Backup: $backup"
        printf 'Emergency console restore: cp -a -- %q %q && sshd -t && systemctl reload %q\n' "$backup" "$cfg" "$service"
    fi
    echo 'Effective SSH policy (configuration, not a client login test):'
    sshd -T -C "$context" | grep -E '^(port|permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authenticationmethods|authorizedkeysfile|strictmodes|maxauthtries|maxsessions|logingracetime|maxstartups|loglevel) '
    printf 'Target user: %s\nKey file: %s/.ssh/authorized_keys\n' "$target" "$home"
    echo 'No packages, firewall or Fail2ban settings modified.'
    warn 'Open a SECOND SSH session using the matching private key before closing this one.'
    warn 'MaxAuthTries may reject clients offering multiple unrelated agent keys; choose the correct key.'
    printf 'Test: ssh -p %s -o PreferredAuthentications=publickey -o PasswordAuthentication=no %s@YOUR_VPS_IP\n' "$server_port" "$target"
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
