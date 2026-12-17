#!/usr/bin/env bash
# Install the Forestnode Linux release and enroll it with a UniProxy panel.
set -Eeuo pipefail
umask 077

usage() {
    cat <<'HELP'
bash install.sh [--version v0.4.2-rc.5] [--non-interactive]
                [--config FILE | --api-host URL --node-id ID --api-key KEY]

Optional monitoring: --enable-ddns --cf-record NAME --cf-token TOKEN
or --enable-block-check [--block-check-url URL] [--block-check-threshold N]
[--change-ip-curl COMMAND]. An active legacy v2node DDNS timer migrates
automatically. Use --migrate-existing for a manual migration.
Root privileges and Linux with systemd/journald are required. First-time setup
prompts at the terminal. Credentials can also come from FORESTNODE_API_HOST,
FORESTNODE_NODE_ID and FORESTNODE_API_KEY. A repeat installation reuses the
installed config. A stock /etc/v2node/config.json is migrated automatically.
To replace an existing enrollment explicitly, pass --config FILE.
FORESTNODE_RELEASE_BASE may point directly to a trusted release directory.
HELP
}
die() { printf 'forestnode: %s\n' "$*" >&2; exit 1; }
say() { printf 'forestnode: %s\n' "$*"; }
require_value() { [[ $# -ge 2 && -n $2 ]] || die "missing value for $1"; }

version=0.4.2-rc.5
source_config=''
panel_host=${FORESTNODE_API_HOST:-}
node_id=${FORESTNODE_NODE_ID:-}
api_key=${FORESTNODE_API_KEY:-}
unset FORESTNODE_API_KEY
monitor_args=()
interactive=true
while (($#)); do
    case "$1" in
        --version) require_value "$@"; version=${2#v}; shift 2 ;;
        --config) require_value "$@"; source_config=$2; shift 2 ;;
        --api-host) require_value "$@"; panel_host=$2; shift 2 ;;
        --node-id) require_value "$@"; node_id=$2; shift 2 ;;
        --api-key) require_value "$@"; api_key=$2; shift 2 ;;
        --enable-ddns|--enable-block-check|--migrate-existing) monitor_args+=("$1"); shift ;;
        --cf-token|--cf-zone-id|--cf-record|--cf-record-type|--cf-ttl|--cf-proxied|--ddns-interval|--block-check-url|--block-check-keyword|--block-check-timeout|--block-check-threshold|--change-ip-curl|--change-ip-wait|--change-ip-cooldown)
            require_value "$@"; monitor_args+=("$1" "$2"); shift 2 ;;
        --non-interactive) interactive=false; shift ;;
        -h|--help) usage; exit 0 ;;
        v[0-9]*|[0-9]*) version=${1#v}; shift ;;
        *) die 'unknown option; see --help' ;;
    esac
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || die 'invalid release version'
[[ $EUID == 0 ]] || die 'run the installer as root'
[[ $(uname -s) == Linux && -d /run/systemd/system ]] || die 'this installer requires booted Linux with systemd'
case "$(uname -m)" in
    x86_64|amd64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) die 'supported architectures are amd64 and arm64' ;;
esac
for cmd in curl tar sha256sum systemctl journalctl flock python3 install cmp cp mktemp timeout; do
    command -v "$cmd" >/dev/null || die "missing command: $cmd"
done
exec 9>/run/forestnode-install.lock
flock -n 9 || die 'another installation is running'

unit=forestnode.service
legacy_unit=v2node.service
binary=/usr/local/bin/forestnode
unit_file=/etc/systemd/system/$unit
config_dir=/etc/forestnode
config=$config_dir/config.json
legacy_dir=/etc/v2node
legacy_config=$legacy_dir/config.json
if [[ -n $source_config ]]; then
    [[ -z $panel_host && -z $node_id && -z $api_key ]] || die 'choose --config or enrollment credentials'
    [[ -f $source_config ]] || die 'specified config is missing'
    source_config=$(realpath -- "$source_config")
elif [[ -f $config ]]; then
    source_config=$config
elif [[ -f $legacy_config ]]; then
    source_config=$legacy_config
fi
migrate=false
if [[ -n $source_config && -f $legacy_config && $source_config -ef $legacy_config ]]; then
    migrate=true
fi
if [[ -z $source_config || -n $panel_host || -n $node_id || -n $api_key ]]; then
    if [[ -z $panel_host || -z $node_id || -z $api_key ]]; then
        $interactive || die 'provide --config or all three panel credentials'
        { exec 3<>/dev/tty; } 2>/dev/null || die 'a terminal or complete enrollment credentials are required'
        [[ -n $panel_host ]] || read -r -p 'Panel API URL: ' panel_host <&3
        [[ -n $node_id ]] || read -r -p 'Node ID: ' node_id <&3
        if [[ -z $api_key ]]; then
            read -rs -p 'Node API key: ' api_key <&3
            printf '\n' >&3
        fi
        exec 3>&-
    fi
    [[ -n $panel_host && -n $node_id && -n $api_key ]] || die 'incomplete enrollment'
fi

scratch=$(mktemp -d /var/tmp/forestnode-install.XXXXXXXX)
mkdir "$scratch/check" "$scratch/backup"
changes=false
keep_backup=false
new_started=false
forest_stopped=false
legacy_stopped=false
forest_enabled_changed=false
legacy_enabled_changed=false
declare -a changed_files=() added_links=()

# Stage on the destination filesystem so a reader never observes a partial file.
put_file() {
    local source=$1 dest=$2 mode=$3 temp
    temp=$(mktemp -- "${dest%/*}/.forestnode-install.XXXXXXXX") || return 1
    if ! install -m "$mode" -- "$source" "$temp" || ! mv -fT -- "$temp" "$dest"; then
        rm -f -- "$temp"
        return 1
    fi
}
install_changed() {
    local source=$1 dest=$2 mode=$3 backup
    if [[ -f $dest ]] && cmp -s -- "$source" "$dest" && [[ $(stat -Lc '%a:%u' -- "$dest") == "${mode#0}:0" ]]; then
        return 0
    fi
    backup=$scratch/backup/${dest##*/}
    if [[ -e $dest || -L $dest ]]; then cp -a -- "$dest" "$backup"; fi
    changed_files+=("$dest")
    put_file "$source" "$dest" "$mode"
}
enable_previous() {
    if [[ $2 == enabled-runtime ]]; then systemctl enable --runtime "$1"; else systemctl enable "$1"; fi
}
rollback() {
    local dest backup i failures=0
    printf 'forestnode: restoring the previous installation\n' >&2
    if $new_started && ! systemctl stop "$unit"; then
        printf 'forestnode: could not stop the new service; inspect systemctl status before restarting another controller\n' >&2
        return 1
    fi
    if $forest_enabled_changed; then systemctl disable "$unit" || failures=1; fi
    for ((i=${#changed_files[@]}-1; i>=0; i--)); do
        dest=${changed_files[i]}
        backup=$scratch/backup/${dest##*/}
        if [[ -e $backup || -L $backup ]]; then
            # Service is stopped. Copy back all metadata, including an original symlink.
            cp -aT --remove-destination -- "$backup" "$dest" || failures=1
        else
            rm -f -- "$dest" || failures=1
        fi
    done
    for dest in "${added_links[@]}"; do rm -f -- "$dest" || failures=1; done
    systemctl daemon-reload || failures=1
    if $forest_enabled_changed && [[ $forest_enabled == enabled-runtime ]]; then
        enable_previous "$unit" "$forest_enabled" || failures=1
    fi
    if $legacy_enabled_changed; then enable_previous "$legacy_unit" "$legacy_enabled" || failures=1; fi
    if ((failures == 0)); then
        if $forest_stopped; then systemctl start "$unit" || failures=1; fi
        if $legacy_stopped; then systemctl start "$legacy_unit" || failures=1; fi
    fi
    return "$failures"
}
finish() {
    local code=$?
    trap - EXIT HUP INT TERM
    set +e
    if $changes && ((code != 0)); then
        rollback || keep_backup=true
    fi
    if $keep_backup; then
        printf 'forestnode: recovery needs attention; root-only backup retained in %s\n' "$scratch" >&2
    else
        rm -rf -- "$scratch"
    fi
    exit "$code"
}
trap finish EXIT
trap 'exit 130' HUP INT TERM

base=${FORESTNODE_RELEASE_BASE:-https://github.com/jiasu9527/forestnode-downloads/releases/download/v$version}
base=${base%/}
if [[ $base == http://* ]]; then
    [[ $base != *'@'* && $base != *'?'* && $base != *'#'* && $base != *'\'* ]] || die 'invalid loopback release URL'
fi
fetch() {
    local name=$1
    case "$base" in
        /*) cp -- "$base/$name" "$scratch/$name" ;;
        file:///*) cp -- "${base#file://}/$name" "$scratch/$name" ;;
        https://*) curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 15 --max-time 300 -o "$scratch/$name" "$base/$name" ;;
        http://127.0.0.1|http://127.0.0.1[:/]*|http://localhost|http://localhost[:/]*|http://\[::1\]|http://\[::1\][:/]*)
            curl -fsS --noproxy '*' --retry 3 --connect-timeout 15 --max-time 300 -o "$scratch/$name" "$base/$name" ;;
        *) die 'release directory must be HTTPS, an absolute local directory, or loopback HTTP' ;;
    esac
}
# The monitor is independent of the proxy release and has its own pinned digest.
monitor_asset=forestnode-monitor-0.4.1-monitor.1.tar.gz
monitor_digest=050cc695e4b987555df35cd6eceae4eef2b763e44ffa5c179ca50fb53b463027
if systemctl is-enabled --quiet v2node-ddns.timer 2>/dev/null || systemctl is-active --quiet v2node-ddns.timer ||
    { command -v crontab >/dev/null && crontab -l 2>/dev/null | grep -Eq '^[^#]* /usr/local/v2node/v2node-ddns run'; }; then
    monitor_args+=(--migrate-existing)
fi
if (( ${#monitor_args[@]} )); then
    proxy_base=$base
    base=${FORESTNODE_MONITOR_RELEASE_BASE:-https://github.com/jiasu9527/forestnode-downloads/releases/download/v0.4.1-monitor.1}
    fetch "$monitor_asset"
    base=$proxy_base
    (cd -- "$scratch" && printf '%s  %s\n' "$monitor_digest" "$monitor_asset" | sha256sum -c -)
    mkdir "$scratch/monitor"
    for member in install-monitor.sh forestnode-monitor.py; do
        tar -xzOf "$scratch/$monitor_asset" "script/$member" >"$scratch/monitor/$member"
    done
    bash "$scratch/monitor/install-monitor.sh" --validate-only "${monitor_args[@]}"
fi
install_monitor() {
    if (( ${#monitor_args[@]} )); then
        bash "$scratch/monitor/install-monitor.sh" "${monitor_args[@]}"
    fi
}
stem=forestnode-$version
asset=$stem-linux-$arch.tar.gz
say "verifying Forestnode $version for Linux $arch"
fetch "$stem-SHA256SUMS"
fetch "$asset"
digest=$(awk -v name="$asset" '($2 == name || $2 == "*" name) && length($1) == 64 && $1 ~ /^[[:xdigit:]]+$/ { print $1 }' "$scratch/$stem-SHA256SUMS")
[[ $digest =~ ^[[:xdigit:]]{64}$ ]] || die 'release manifest has no unique checksum for this archive'
(cd -- "$scratch" && printf '%s  %s\n' "$digest" "$asset" | sha256sum -c -)
for member in forestnode forestnode.service; do
    tar -xzOf "$scratch/$asset" "$stem/$member" >"$scratch/$member"
    [[ -s $scratch/$member ]] || die "empty archive member: $member"
done
chmod 0700 "$scratch/forestnode"
[[ $("$scratch/forestnode" --version) == "forestnode $version" ]] || die 'unexpected binary version'

legacy_wd=/
if $migrate; then
    legacy_wd=$(systemctl show -p WorkingDirectory --value "$legacy_unit" 2>/dev/null || true)
    legacy_wd=${legacy_wd:-/usr/local/v2node}
fi
# The private temporary file keeps the key out of subprocess arguments and logs.
printf '%s' "$api_key" >"$scratch/key"
unset api_key
candidate=$scratch/check/config.json
node_count=$(python3 - "$source_config" "$candidate" "$panel_host" "$node_id" "$scratch/key" "$migrate" "$legacy_wd" <<'PY'
import json
import os
import sys
from pathlib import Path

source, output, host, node_id, key_file, migration, working_dir = sys.argv[1:]
try:
    key = Path(key_file).read_text(encoding="utf-8")
    raw = Path(source).read_bytes() if source else None
    config = json.loads(raw.decode("utf-8-sig")) if raw is not None else {"Nodes": []}
    nodes = config["Nodes"]
    if not isinstance(nodes, list) or not all(isinstance(n, dict) for n in nodes):
        raise ValueError()
    changed = raw is None or raw.startswith(b"\xef\xbb\xbf")
    if host:
        if not node_id.isascii() or not node_id.isdecimal() or not 0 < int(node_id) < 2**64 or not key:
            sys.exit("forestnode: invalid node identity")
        if source:
            if not any(n.get("ApiHost", "").rstrip("/") == host.rstrip("/") and n.get("NodeID") == int(node_id)
                       and n.get("ApiKey") == key for n in nodes):
                sys.exit("forestnode: enrollment differs from existing config; use --config FILE to replace it explicitly")
        else:
            nodes.append({"ApiHost": host, "NodeID": int(node_id), "ApiKey": key, "Timeout": 15})
    if migration == "true":
        for node in nodes:
            if node.get("ObservationToken") and node["ObservationToken"] != node.get("ApiKey"):
                sys.exit("forestnode: a separate legacy ObservationToken requires a compatible panel config")
            state_key = next((k for k in ("StateDir", "RustStateDir") if node.get(k)), None)
            if state_key and not os.path.isabs(node[state_key]):
                node[state_key] = os.path.normpath(os.path.join(working_dir, node[state_key]))
                changed = True
            if not state_key and (node.get("RustCore") or "RustStateDir" in node):
                node.pop("RustStateDir", None)
                node["StateDir"] = "/var/lib/v2node/forest"
                changed = True
    if not nodes:
        raise ValueError()
    Path(output).write_bytes((json.dumps(config, ensure_ascii=False, indent=2) + "\n").encode() if changed else raw)
    print(len(nodes))
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    sys.exit("forestnode: invalid or unreadable JSON node configuration")
PY
)
rm -f -- "$scratch/key"

# Default certificate names are config-relative. Test the same names that the
# installed service will see, including live legacy certificate renewal links.
declare -a cert_sources=()
shopt -s nullglob
for cert in "$config_dir"/*.cer "$config_dir"/*.key; do
    ln -s -- "$cert" "$scratch/check/${cert##*/}"
done
if [[ -n $source_config ]]; then
    cert_dir=$(dirname -- "$(realpath -- "$source_config")")
    if [[ $cert_dir != "$config_dir" ]]; then
        for cert in "$cert_dir"/*.cer "$cert_dir"/*.key; do
            [[ ${cert##*/} =~ ^(anytls|vless|vmess|shadowsocks|trojan|naive|juicity|tuic|mieru|hysteria2)[0-9]+\.(cer|key)$ ]] || continue
            target="$scratch/check/${cert##*/}"
            if [[ ! -e $target && ! -L $target ]]; then
                ln -s -- "$cert" "$target"
                cert_sources+=("$cert")
            fi
        done
    fi
fi
say 'checking panel configuration, users, certificates and accounting state'
(cd / && timeout 300 "$scratch/forestnode" check -c "$candidate")

forest_enabled=$(systemctl is-enabled "$unit" 2>/dev/null || true)
legacy_enabled=$(systemctl is-enabled "$legacy_unit" 2>/dev/null || true)
[[ $forest_enabled != masked* ]] || die 'forestnode service is masked'
forest_active=false
if systemctl is-active --quiet "$unit"; then forest_active=true; fi
legacy_active=false
if $migrate && systemctl is-active --quiet "$legacy_unit"; then legacy_active=true; fi

changes=true
if [[ ! -d /usr/local/bin ]]; then install -d -m 0755 /usr/local/bin; fi
if [[ ! -d $config_dir ]]; then install -d -m 0700 "$config_dir"; fi
for cert in "${cert_sources[@]}"; do
    target=$config_dir/${cert##*/}
    ln -s -- "$cert" "$target"
    added_links+=("$target")
done
if $forest_active && ! $legacy_active && ! $migrate &&
    [[ $forest_enabled == enabled && -f $binary && -f $unit_file && -f $config ]] &&
    cmp -s "$scratch/forestnode" "$binary" && cmp -s "$scratch/forestnode.service" "$unit_file" &&
    cmp -s "$candidate" "$config" && [[ $(stat -Lc '%a:%u' "$config") == 600:0 &&
    $(stat -Lc '%a:%u' "$binary") == 755:0 && $(stat -Lc '%a:%u' "$unit_file") == 644:0 ]]; then
    changes=false
    install_monitor
    say "Forestnode $version is already installed, enabled and running"
    exit 0
fi
if $legacy_active; then legacy_stopped=true; systemctl stop "$legacy_unit"; fi
if $forest_active; then forest_stopped=true; systemctl stop "$unit"; fi
install_changed "$scratch/forestnode" "$binary" 0755
install_changed "$scratch/forestnode.service" "$unit_file" 0644
install_changed "$candidate" "$config" 0600
systemctl daemon-reload
new_started=true
systemctl start "$unit"

wait_ready() {
    local invocation current seen deadline=$((SECONDS+90))
    invocation=$(systemctl show -p InvocationID --value "$unit")
    [[ $invocation =~ ^[[:xdigit:]]{32}$ ]] || return 1
    while ((SECONDS <= deadline)); do
        systemctl is-active --quiet "$unit" || return 1
        current=$(systemctl show -p InvocationID --value "$unit")
        [[ $current == "$invocation" ]] || return 1
        seen=$(journalctl -q --no-pager -o cat "_SYSTEMD_INVOCATION_ID=$invocation" |
            awk '/^forestnode [0-9]+ listening on / { n++ } END { print n+0 }')
        if ((seen == node_count)); then
            systemctl is-active --quiet "$unit" && [[ $(systemctl show -p InvocationID --value "$unit") == "$invocation" ]]
            return
        fi
        sleep 1
    done
    return 1
}
wait_ready || die 'new service failed listener readiness; see journalctl -u forestnode'
if [[ $forest_enabled != enabled ]]; then
    forest_enabled_changed=true
    systemctl enable "$unit"
fi
if $migrate && [[ $legacy_enabled == enabled || $legacy_enabled == enabled-runtime ]]; then
    legacy_enabled_changed=true
    if [[ $legacy_enabled == enabled-runtime ]]; then systemctl disable --runtime "$legacy_unit"; else systemctl disable "$legacy_unit"; fi
fi
install_monitor
changes=false
say "Forestnode $version is running with $node_count node(s). Logs: journalctl -u forestnode -f"
