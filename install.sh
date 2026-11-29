#!/usr/bin/env bash
# Installs (or updates) vpnmall-node in /opt/vpnmall-node and starts it. Run as root.
#
#   curl -fsSL https://raw.githubusercontent.com/amir-peno/vpnmall-node/main/install.sh | sudo bash
#
# The container is ALWAYS built here, on this server, from the Dockerfile and the source this script installs from.
# No prebuilt image is pulled and no other repository is used. The source is, in this order:
#   1. the folder this script is in (a checkout or copy of the whole project that you have read):   bash ./install.sh
#      (never used when the script comes through a pipe: then it is not "in" any folder)
#   2. otherwise the public repository amir-peno/vpnmall-node (tarball of $VPNMALL_NODE_REF, default main). No token needed.
#      If that repository is ever made private again, set GITHUB_TOKEN to a read-only token: it is handed to curl on its
#      standard input (never on a command line), is never written to a file (not in git config, not in a netrc, not in the
#      install folder) and is unset as soon as the download is done. Type it with `read -rs GITHUB_TOKEN`.
# Quick install without any question (recommended; installs Docker too when it is missing):
#   curl -fsSL https://raw.githubusercontent.com/amir-peno/vpnmall-node/main/install.sh | sudo env VPNMALL_INSTALL_DOCKER=1 VPNMALL_YES=1 bash
# Optional (with sudo: `sudo env NAME=value bash`):
#   VPNMALL_YES=1                          ask nothing: take the default (or given) answers
#   VPNMALL_NODE_REF=<branch|tag|commit>   which version of the repository to install (default main)
#   VPNMALL_INSTALL_DOCKER=1               install Docker with Docker's own get.docker.com script when it is missing
# Answers for a first install without questions (defaults in brackets):
#   VPNMALL_HOST         domain or IP customers connect to      [this server's address]
#   VPNMALL_PROTOCOLS    ssh, openvpn or ssh,openvpn             [ssh,openvpn]
#   VPNMALL_API_PORT     API port the panel connects to          [8443]
#   VPNMALL_SSH_PORT     SSH port of the customers               [2222]
#   VPNMALL_UDP_PORT     OpenVPN UDP port, or off                [1194]
#   VPNMALL_TCP_PORT     OpenVPN TCP port, or off                [1194]
#   VPNMALL_UDPGW        yes/no: UDP for video calls over SSH    [yes]
#   ALLOWED_PANEL_IPS    IPs/CIDRs allowed to call the API       [anyone with the key]
#   TRUSTED_TUNNEL_IPS   relay/tunnel IPs never rate limited     [none]
#   VPNMALL_FIREWALL     yes/no: add rules to an active ufw/firewalld   [yes]
# The questions of a first install are read from the terminal itself (/dev/tty), never from standard input, so they work
# when the script comes through a pipe. Without a usable terminal (ssh without -t, cron, CI) it does not wait for anybody:
# it installs with the default answers, exactly as with VPNMALL_YES=1.
# Running it again updates; the data in /opt/vpnmall-node/data stays.

# Run as `curl ... | sudo bash` the script arrives on standard input, and any program it starts could read (swallow) the rest
# of it. So the rest is saved to a file in a new private folder and run from there; that copy removes the folder when it ends.
if [ ! -f "${BASH_SOURCE[0]:-}" ] && [ -z "${VPNMALL_PIPED_DIR:-}" ]; then
    VPNMALL_PIPED_DIR="$(mktemp -d)"
    cat > "$VPNMALL_PIPED_DIR/install.sh"
    export VPNMALL_PIPED_DIR
    exec bash "$VPNMALL_PIPED_DIR/install.sh" "$@"
fi
set -euo pipefail

TARGET=/opt/vpnmall-node
REPO=amir-peno/vpnmall-node
REF="${VPNMALL_NODE_REF:-main}"
PIPED="${VPNMALL_PIPED_DIR:-}"
unset VPNMALL_PIPED_DIR
if [ -n "$PIPED" ]; then
    SRC=""  # it came through a pipe: the folder of the saved copy is not a project folder
else
    SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
fi
WORK=""
trap '[ -z "$WORK" ] || rm -rf -- "$WORK"; [ -z "$PIPED" ] || rm -rf -- "$PIPED"' EXIT

[ "$(id -u)" = 0 ] || { echo "run as root (sudo)" >&2; exit 1; }

if ! command -v docker >/dev/null; then
    if [ "${VPNMALL_INSTALL_DOCKER:-0}" = 1 ]; then
        echo "Installing Docker (get.docker.com)..."
        curl -fsSL https://get.docker.com | sh
    else
        echo "Docker is not installed. Install Docker Engine and the compose plugin from your distribution's or Docker's" >&2
        echo "documented repository, then run this again (or set VPNMALL_INSTALL_DOCKER=1 to let this script run get.docker.com)." >&2
        exit 1
    fi
fi

# fetch_tarball: the tarball of $REPO at $REF on standard output. With GITHUB_TOKEN set (a private repository) the token is
# given to curl through stdin (printf is a shell builtin): it is in no argument list, no file, no log.
fetch_tarball() {
    local url="https://api.github.com/repos/$REPO/tarball/$REF"
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" | curl -fsSL -K - -H "Accept: application/vnd.github+json" "$url"
    else
        curl -fsSL -H "Accept: application/vnd.github+json" "$url"
    fi
}

# download_source: fetches $REPO at $REF into a temporary folder and sets SRC to it.
download_source() {
    case "${GITHUB_TOKEN:-}" in
        *[!A-Za-z0-9_-]*) echo "GITHUB_TOKEN has characters a GitHub token never has; it was not used." >&2; exit 1 ;;
    esac
    case "$REF" in
        ""|-*|*..*|*[!A-Za-z0-9._/-]*) echo "VPNMALL_NODE_REF is not a branch, tag or commit name: $REF" >&2; exit 1 ;;
    esac
    WORK="$(mktemp -d)"
    echo "Downloading $REPO ($REF)..."
    if ! fetch_tarball | tar -xz -C "$WORK" --strip-components=1; then
        echo "The download failed. Check the internet connection and the name $REF; if github.com/$REPO is private, set GITHUB_TOKEN" >&2
        echo "(a read-only token):   read -rs GITHUB_TOKEN; export GITHUB_TOKEN" >&2
        exit 1
    fi
    unset GITHUB_TOKEN  # nothing that runs after this (docker, compose, the node) ever sees it
    [ -f "$WORK/Dockerfile" ] || { echo "The download has no Dockerfile: check the name $REF." >&2; exit 1; }
    SRC="$WORK"
}

# OpenVPN clients are routed through this server (a container on the host network cannot set this itself)
echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-vpnmall-node.conf
sysctl -q -w net.ipv4.ip_forward=1

{ [ -n "$SRC" ] && [ -f "$SRC/Dockerfile" ]; } || download_source
mkdir -p "$TARGET"
rm -rf "$TARGET/vpnmall_node"  # a file removed in a new version must not stay behind
[ "$SRC" = "$TARGET" ] || cp -r "$SRC/Dockerfile" "$SRC/docker-compose.yml" "$SRC/vpnmall_node" "$SRC/bin" "$TARGET/"
chmod +x "$TARGET/bin/vpnmall-node"
ln -sf "$TARGET/bin/vpnmall-node" /usr/local/bin/vpnmall-node

# ---- first setup: what to run, on which ports (only when there is no config yet; an update never asks) ----
CONFIG="$TARGET/data/config.json"
# The questions are asked on, and answered from, the terminal itself (file descriptors 3 = in, 4 = out), never on standard
# input: run as `curl ... | sudo bash`, standard input is the pipe that carried this script.
TTY_IN=/dev/tty
TTY_OUT=/dev/tty
INTERACTIVE=0
if [ ! -f "$CONFIG" ] && [ "${VPNMALL_YES:-0}" != "1" ]; then
    # really open it (in a subshell first): a terminal that "exists" and looks readable still fails to open when the
    # process has none (ssh without -t, cron, CI), and waiting on it is what must never happen
    if ( exec 3<"$TTY_IN" 4>"$TTY_OUT" ) 2>/dev/null; then
        exec 3<"$TTY_IN" 4>"$TTY_OUT"
        INTERACTIVE=1
    else
        echo "No interactive terminal found: installing with the default answers (the same as VPNMALL_YES=1)."
        echo "Change anything afterwards with the vpnmall-node command; to give other answers, run this from a terminal"
        echo "or pass the VPNMALL_* variables (listed at the top of install.sh)."
    fi
fi

CHOSEN_TCP=()   # TCP ports taken by this setup, so two services of the node never get the same one

# port_busy PROTO PORT -> the name of the program that listens there (succeeds only when something does)
port_busy() {
    command -v ss >/dev/null || return 1
    local flag="-ltnp"
    [ "$1" = udp ] && flag="-lunp"
    local line name
    line="$(ss -H $flag "sport = :$2" 2>/dev/null | head -1)"
    [ -n "$line" ] || return 1
    name="$(sed -n 's/.*users:(("\([^"]*\)".*/\1/p' <<<"$line")"
    echo "${name:-another program}"
}

# next_free PROTO PORT -> the first free port after PORT
next_free() {
    local p=$(( $2 + 1 ))
    while port_busy "$1" "$p" >/dev/null || { [ "$1" = tcp ] && [[ " ${CHOSEN_TCP[*]:-} " == *" $p "* ]]; }; do
        p=$(( p + 1 ))
    done
    echo "$p"
}

# ask LABEL DEFAULT -> the answer (the default on an empty line)
ask() {
    local answer=""
    printf '%s [just press Enter for: %s]: ' "$1" "$2" >&4
    IFS= read -r -u 3 answer || answer=""
    echo "${answer:-$2}"
}

# ask_port VAR PROTO LABEL DEFAULT [off]: asks until the port is a number, free and not taken by this setup.
# Not interactive: takes the value of $VAR (or the default) and stops when it cannot be used.
ask_port() {
    local var="$1" proto="$2" label="$3" default="$4" off="${5:-}" value owner
    value="${!var:-$default}"
    while true; do
        [ "$INTERACTIVE" = 1 ] && value="$(ask "$label" "$value")"
        if [ -n "$off" ] && [ "$value" = off ]; then
            value=0
            break
        fi
        if ! [[ "$value" =~ ^[0-9]+$ ]] || [ "$value" -lt 1 ] || [ "$value" -gt 65535 ]; then
            echo "  '$value' is not a port (1-65535${off:+, or off})." >&2
            [ "$INTERACTIVE" = 1 ] || exit 1
            value="$default"
            continue
        elif [ "$proto" = tcp ] && [[ " ${CHOSEN_TCP[*]:-} " == *" $value "* ]]; then
            echo "  $value is already used by another service of this node." >&2
        elif owner="$(port_busy "$proto" "$value")"; then
            echo "  $proto/$value is in use by $owner." >&2
        else
            break
        fi
        [ "$INTERACTIVE" = 1 ] || { echo "Free that port or give another one (variable $var)." >&2; exit 1; }
        value="$(next_free "$proto" "$value")"
        echo "  Free port suggested: $value" >&2
    done
    if [ "$proto" = tcp ] && [ "$value" != 0 ]; then
        CHOSEN_TCP+=("$value")
    fi
    printf -v "$var" '%s' "$value"
}

# json_list "a, b" -> ["a", "b"]  (an empty text -> [])
json_list() {
    local out="" item
    local -a items=()
    [ -n "${1//[[:space:]]/}" ] || { printf '[]'; return; }
    IFS=',' read -ra items <<<"$1"
    for item in "${items[@]}"; do
        item="${item//[[:space:]]/}"
        [ -n "$item" ] && out+="${out:+, }\"$item\""
    done
    printf '[%s]' "$out"
}

# valid_ips "a,b" succeeds when the text is empty or every item looks like an IPv4/IPv6 address or CIDR
valid_ips() {
    local item
    local -a items=()
    [ -n "${1//[[:space:]]/}" ] || return 0
    IFS=',' read -ra items <<<"$1"
    for item in "${items[@]}"; do
        item="${item//[[:space:]]/}"
        [ -z "$item" ] && continue
        [[ "$item" =~ ^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$ ]] || return 1
    done
}

# ask_ips VAR LABEL: the value of $VAR (from the environment) or the answer; "-" = none. Asks again on a typo (stops when not interactive).
ask_ips() {
    local var="$1" label="$2" value
    value="${!var:-}"
    while true; do
        [ "$INTERACTIVE" = 1 ] && value="$(ask "$label" "${value:--}")"
        [ "$value" = "-" ] && value=""
        if valid_ips "$value"; then
            break
        fi
        echo "  '$value' is not a list of IP addresses or CIDRs (comma separated, e.g. 203.0.113.5,10.9.0.0/24)." >&2
        [ "$INTERACTIVE" = 1 ] || exit 1
        value=""
    done
    printf -v "$var" '%s' "$value"
}

first_setup() {
    local host protocols yn owner ssh_on=0 ovpn_on=0 udpgw=0 list=""
    echo
    if [ "$INTERACTIVE" = 1 ]; then
        echo "First setup. For every question you can just press Enter: the value after \"Enter for:\" is used."
        echo "Everything can be changed later with the vpnmall-node command."
        echo "No questions at all? Press Ctrl+C now and run:"
        echo "  curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sudo env VPNMALL_INSTALL_DOCKER=1 VPNMALL_YES=1 bash"
    else
        echo "First setup (default answers)"
    fi

    host="${VPNMALL_HOST:-}"
    [ "$INTERACTIVE" = 1 ] && host="$(ask "Domain or IP customers connect to (- = this server's address)" "${host:--}")"
    [ "$host" = "-" ] && host=""

    protocols="${VPNMALL_PROTOCOLS:-ssh,openvpn}"
    [ "$INTERACTIVE" = 1 ] && protocols="$(ask "Protocols to run (ssh, openvpn, or ssh,openvpn)" "$protocols")"
    [[ ",$protocols," == *,ssh,* ]] && ssh_on=1
    [[ ",$protocols," == *,openvpn,* ]] && ovpn_on=1
    if [ "$ssh_on$ovpn_on" = 00 ]; then
        echo "Give at least one of: ssh, openvpn" >&2
        exit 1
    fi

    VPNMALL_API_PORT="${VPNMALL_API_PORT:-}"
    VPNMALL_SSH_PORT="${VPNMALL_SSH_PORT:-}"
    VPNMALL_UDP_PORT="${VPNMALL_UDP_PORT:-}"
    VPNMALL_TCP_PORT="${VPNMALL_TCP_PORT:-}"

    ask_port VPNMALL_API_PORT tcp "API port (the panel connects here)" 8443

    SSH_PORT=2222
    if [ "$ssh_on" = 1 ]; then
        ask_port VPNMALL_SSH_PORT tcp "SSH port of the customers" 2222
        SSH_PORT="$VPNMALL_SSH_PORT"
        yn="${VPNMALL_UDPGW:-yes}"
        [ "$INTERACTIVE" = 1 ] && yn="$(ask "UDP for video calls over SSH (udpgw, not counted in usage)? yes/no" "$yn")"
        if [[ "$yn" =~ ^[yY] ]]; then
            if owner="$(port_busy tcp 7300)"; then
                echo "  tcp/7300 (udpgw) is in use by $owner: udpgw stays off (vpnmall-node ssh-udpgw PORT turns it on later)." >&2
            else
                udpgw=7300
            fi
        fi
    fi

    UDP_PORT=0
    TCP_PORT=0
    if [ "$ovpn_on" = 1 ]; then
        ask_port VPNMALL_UDP_PORT udp "OpenVPN UDP port (or off)" 1194 off
        ask_port VPNMALL_TCP_PORT tcp "OpenVPN TCP port (or off)" 1194 off
        UDP_PORT="$VPNMALL_UDP_PORT"
        TCP_PORT="$VPNMALL_TCP_PORT"
        if [ "$UDP_PORT" = 0 ] && [ "$TCP_PORT" = 0 ]; then
            echo "Keep at least one of the OpenVPN UDP and TCP ports." >&2
            exit 1
        fi
    fi

    [ "$ssh_on" = 1 ] && list='"ssh"'
    [ "$ovpn_on" = 1 ] && list="${list:+$list, }\"openvpn\""

    if [ "$INTERACTIVE" = 1 ]; then
        echo
        echo "Customers usually reach this node THROUGH a relay (a server in Iran: Backhaul/Rathole/FRP/Gost, a port forward,"
        echo "HAProxy, a WireGuard/GRE tunnel). Then hundreds of customers arrive from ONE address, and the panel may call the API"
        echo "through the tunnel too. Two optional lists (comma separated IPs or CIDRs; '-' = none) take care of that:"
        echo "  - API allow-list: who may call the API on port $VPNMALL_API_PORT. List the panel's address AND the relay/tunnel address"
        echo "    its calls arrive from. Empty = anyone with the key (the key is still required)."
        echo "  - Trusted tunnel addresses: your relay/tunnel endpoints. They are never SSH rate limited (the rate limit is off"
        echo "    by default; this list matters only if you turn it on later). Loopback and Docker bridges are always exempt."
    fi
    ask_ips ALLOWED_PANEL_IPS "IPs allowed to call the API (- = anyone)"
    ask_ips TRUSTED_TUNNEL_IPS "Trusted relay/tunnel IPs (- = none)"

    echo
    echo "Summary:"
    echo "  address:   ${host:-(the address of this server)}"
    echo "  protocols: $protocols"
    echo "  API:       $VPNMALL_API_PORT/tcp"
    [ "$ssh_on" = 1 ] && echo "  SSH:       $SSH_PORT/tcp$([ "$udpgw" != 0 ] && echo ", udpgw on 127.0.0.1:$udpgw")"
    [ "$ovpn_on" = 1 ] && echo "  OpenVPN:   udp $([ "$UDP_PORT" = 0 ] && echo off || echo "$UDP_PORT"), tcp $([ "$TCP_PORT" = 0 ] && echo off || echo "$TCP_PORT")"
    echo "  API allow-list:  ${ALLOWED_PANEL_IPS:-anyone with the key}"
    echo "  tunnel IPs:      ${TRUSTED_TUNNEL_IPS:-none}"
    if [ "$INTERACTIVE" = 1 ]; then
        yn="$(ask "Continue? yes/no" yes)"
        [[ "$yn" =~ ^[yY] ]] || { echo "Stopped; nothing was started. Run the command again."; exit 1; }
    fi

    mkdir -p "$TARGET/data"
    cat > "$CONFIG" <<CONFIG_END
{
  "host": "$host",
  "api": {"port": $VPNMALL_API_PORT, "key": "", "allowed_ips": $(json_list "$ALLOWED_PANEL_IPS")},
  "ssh": {"port": $SSH_PORT, "udpgw": $udpgw},
  "openvpn": {"udp": $UDP_PORT, "tcp": $TCP_PORT, "dns": ["1.1.1.1", "8.8.8.8"]},
  "trusted_tunnel_ips": $(json_list "$TRUSTED_TUNNEL_IPS"),
  "protocols": [$list]
}
CONFIG_END

    # what to open: "proto port label [sources]" (sources only for the API, from the allow-list)
    PORT_RULES+=("tcp $VPNMALL_API_PORT api ${ALLOWED_PANEL_IPS// /}")
    [ "$ssh_on" = 1 ] && PORT_RULES+=("tcp $SSH_PORT ssh")
    [ "$UDP_PORT" != 0 ] && PORT_RULES+=("udp $UDP_PORT openvpn-udp")
    [ "$TCP_PORT" != 0 ] && PORT_RULES+=("tcp $TCP_PORT openvpn-tcp")
    return 0
}

# ---- firewall: only ADDS allow rules, and only to a firewall that is already running. It never enables a firewall, never
# resets or deletes a rule and never changes a default policy, so the admin's SSH port and the ports of your Iran tunnels
# (custom ones you opened yourself) are left exactly as they are.

# fw_kind -> ufw | firewalld | none  (a firewall counts only when it is active now)
fw_kind() {
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | head -1 | grep -qi '^Status: active'; then
        echo ufw
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        echo firewalld
    else
        echo none
    fi
}

# fw_commands KIND PROTO PORT [SOURCES]: prints the commands that open the port (to the sources only, when given)
fw_commands() {
    local kind="$1" proto="$2" port="$3" sources="${4:-}" src family
    local -a list=()
    [ -n "$sources" ] && IFS=',' read -ra list <<<"$sources"
    if [ "${#list[@]}" -eq 0 ]; then
        if [ "$kind" = ufw ]; then
            echo "ufw allow $port/$proto"
        else
            echo "firewall-cmd --permanent --add-port=$port/$proto"
            echo "firewall-cmd --add-port=$port/$proto"
        fi
        return
    fi
    for src in "${list[@]}"; do
        family=ipv4
        [[ "$src" == *:* ]] && family=ipv6
        if [ "$kind" = ufw ]; then
            echo "ufw allow from $src to any port $port proto $proto"
        else
            echo "firewall-cmd --permanent --add-rich-rule='rule family=\"$family\" source address=\"$src\" port port=\"$port\" protocol=\"$proto\" accept'"
            echo "firewall-cmd --add-rich-rule='rule family=\"$family\" source address=\"$src\" port port=\"$port\" protocol=\"$proto\" accept'"
        fi
    done
}

# firewall_step: shows (and, when allowed, runs) the rules for the ports chosen at first setup
firewall_step() {
    local kind rule proto port label sources cmd answer
    local -a cmds=()
    [ "${#PORT_RULES[@]}" -gt 0 ] || return 0
    kind="$(fw_kind)"
    for rule in "${PORT_RULES[@]}"; do
        read -r proto port label sources <<<"$rule"
        while IFS= read -r cmd; do
            cmds+=("$cmd   # $label")
        done < <(fw_commands "${kind/none/ufw}" "$proto" "$port" "$sources")
    done

    echo
    if [ "$kind" = none ]; then
        echo "No active firewall (ufw / firewalld) was found, so nothing was changed, and none was switched on."
        echo "If you run one, add these rules (ufw shown; for firewalld use 'firewall-cmd --permanent --add-port=PORT/PROTO' then '--reload'):"
        printf '  %s\n' "${cmds[@]}"
    else
        echo "Firewall found and active: $kind. These rules would be ADDED (nothing is removed, reset or switched on):"
        printf '  %s\n' "${cmds[@]}"
        answer="${VPNMALL_FIREWALL:-}"
        if [ -z "$answer" ]; then
            if [ "$INTERACTIVE" = 1 ]; then
                answer="$(ask "Add these rules now? yes/no" yes)"
            else
                answer=yes
            fi
        fi
        if [[ "$answer" =~ ^[yY] ]]; then
            for rule in "${PORT_RULES[@]}"; do
                read -r proto port label sources <<<"$rule"
                while IFS= read -r cmd; do
                    echo "+ $cmd"
                    eval "$cmd" || echo "  (that rule failed; add it by hand)" >&2
                done < <(fw_commands "$kind" "$proto" "$port" "$sources")
            done
        else
            echo "Skipped: run them yourself when you are ready."
        fi
    fi
    if [ -z "${ALLOWED_PANEL_IPS:-}" ]; then
        echo
        echo "The API port is open to everyone (the API key is still required). Restrict it to the panel with:"
        echo "  vpnmall-node api --allowed-ips <panel-ip>[,<relay-or-tunnel-ip>]   and open the port only for those addresses in the firewall."
    fi
    echo "Also open the same ports in your hosting provider's firewall, if it has one. Ports you opened yourself (the admin's"
    echo "SSH, your relay/tunnel ports) are not touched by this installer."
}

PORT_RULES=()
ALLOWED_PANEL_IPS="${ALLOWED_PANEL_IPS:-}"
TRUSTED_TUNNEL_IPS="${TRUSTED_TUNNEL_IPS:-}"
if [ ! -f "$CONFIG" ]; then
    first_setup
fi
if [ "$INTERACTIVE" = 1 ]; then
    exec 3<&- 4>&-  # the programs started below never see the terminal descriptors
fi

cd "$TARGET"
# Always built here from the source that was just installed; nothing is pulled from a registry
docker compose up -d --build

echo "Waiting for the node..."
for _ in $(seq 40); do
    vpnmall-node api >/dev/null 2>&1 && break
    sleep 1
done

echo
echo "vpnmall-node is running. What to give the panel when you add this server as a node:"
vpnmall-node api || true
echo
firewall_step
echo
echo "Next: upload the OpenVPN certificate in the panel (Panels), add this node there, then check it with: vpnmall-node doctor"
