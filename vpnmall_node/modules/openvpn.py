"""OpenVPN for customers: a UDP and a TCP server (each can be off), the login is the customer's Linux username and
password (PAM, only for the group p-openvpn), one shared client profile for everybody."""
import os
import shutil
import socket
import time

from .. import egress, pki, users
from ..config import host_of
from ..system import run

NAME = "openvpn"
RUN = "/run/vpnmall-ovpn"
PAM = "/etc/pam.d/vpnmall-openvpn"
NAT_TABLE = "vpnmall_nat"
GUARD_TABLE = "vpnmall_ovpn"

# proto, tunnel device, the IPv4 network of its clients, their (private, never routed anywhere) IPv6 network
SERVERS = {"udp": ("vpnmall-udp", "10.8.0.0", "fd8c:6f1e:1194:8::/64"), "tcp": ("vpnmall-tcp", "10.9.0.0", "fd8c:6f1e:1194:9::/64")}

PAM_TEXT = """auth     required pam_succeed_if.so user ingroup p-openvpn quiet
auth     required pam_unix.so
account  required pam_unix.so
"""

# Run by openvpn as `nobody`, so they cannot reach the management socket: they keep their own notes. A session is a file
# sessions/USER/IP:PORT; the node writes limits/USER (the devices allowed) and removes notes of connections that are gone.
# A device = a client IP, so a client that reconnects from the same address is never refused. Behind a reverse tunnel every
# client is 127.x, so there each connection (IP:PORT) is a device.
CONNECT = """#!/bin/sh
limit=$(cat "@RUN@/limits/$common_name" 2>/dev/null)
case "$limit" in ''|*[!0-9]*) limit=0 ;; esac
dir="@RUN@/sessions/$common_name"
mkdir -p "$dir"
if [ "$limit" -gt 0 ]; then
    case "$untrusted_ip" in 127.*) me="$untrusted_ip:$untrusted_port" ;; *) me="$untrusted_ip" ;; esac
    ips=$(ls "$dir" | sed '/^127[.]/!s/:[^:]*$//' | sort -u)
    if ! echo "$ips" | grep -qxF "$me" && [ "$(echo "$ips" | grep -c .)" -ge "$limit" ]; then
        exit 1
    fi
fi
touch "$dir/$untrusted_ip:$untrusted_port"
"""

# when a client leaves: forget its session and tell the node the final bytes of that session
DISCONNECT = """#!/bin/sh
rm -f "@RUN@/sessions/$common_name/$untrusted_ip:$untrusted_port"
echo "$common_name $bytes_received $bytes_sent" > "@RUN@/$untrusted_ip:$untrusted_port.$$.$(date +%s)"
"""

TEMPLATE = """port {port}
proto {proto}
dev {dev}
dev-type tun
server {network} 255.255.255.0
topology subnet
ca {pki}/ca.crt
cert {pki}/server.crt
key {pki}/server.key
dh none
tls-crypt {pki}/tls-crypt.key
tls-version-min 1.2
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
auth SHA256
verify-client-cert none
username-as-common-name
duplicate-cn
plugin /usr/lib/openvpn/openvpn-plugin-auth-pam.so vpnmall-openvpn
script-security 2
client-connect {run}/connect.sh
client-disconnect {run}/disconnect.sh
push "redirect-gateway def1 bypass-dhcp"
{ipv6}{dns}
keepalive 5 15
user nobody
group nogroup
persist-key
persist-tun
management {run}/{proto}.sock unix
{udp_only}verb 3
"""

PROFILE = """client
dev tun
nobind
{remotes}
server-poll-timeout 5
connect-retry 2
resolv-retry infinite
remote-cert-tls server
verify-x509-name {name} name
auth-user-pass
auth-nocache
explicit-exit-notify 1
auth SHA256
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
persist-key
persist-tun
verb 3
<ca>
{ca}
</ca>
<tls-crypt>
{tls_crypt}
</tls-crypt>
"""

# {session address: (username, bytes seen last time)} of the connections alive at the last look
state = {}
# the last answer of clients(): usage() and online() both ask in the same tick
looked = {"at": 0.0, "clients": []}


def servers(cfg):
    return [(proto, cfg["openvpn"][proto]) for proto in SERVERS if cfg["openvpn"].get(proto)]


def ports(cfg):
    return [(f"openvpn", proto, port) for proto, port in servers(cfg)]


def connection(cfg):
    return {"protocol": "openvpn", "host": host_of(cfg, "openvpn"), **{proto: port for proto, port in servers(cfg)},
            "profile": "/profile/openvpn"}


def ready(cfg):
    return pki.exists()


def render(cfg):
    if not ready(cfg):
        return
    os.makedirs(RUN, exist_ok=True)
    os.chmod(RUN, 0o733)  # openvpn (as nobody) writes the disconnect notes here, only root can list them
    with open(PAM, "w") as f:
        f.write(PAM_TEXT)
    for name, text in (("connect.sh", CONNECT), ("disconnect.sh", DISCONNECT)):
        with open(f"{RUN}/{name}", "w") as f:
            f.write(text.replace("@RUN@", RUN))
        os.chmod(f"{RUN}/{name}", 0o755)
    os.makedirs(f"{RUN}/limits", exist_ok=True)
    os.chmod(f"{RUN}/limits", 0o755)
    shutil.rmtree(f"{RUN}/sessions", ignore_errors=True)  # openvpn starts with nobody connected
    os.makedirs(f"{RUN}/sessions")
    shutil.chown(f"{RUN}/sessions", "nobody", "nogroup")
    os.chmod(f"{RUN}/sessions", 0o700)
    dns = "\n".join(f'push "dhcp-option DNS {ip}"' for ip in cfg["openvpn"]["dns"])
    block_v6 = ipv6_guard(cfg)
    for proto, port in servers(cfg):
        dev, network, network6 = SERVERS[proto]
        # IPv6 leak guard: the client gets an IPv6 address and a route for all of the Internet (2000::/3) INTO the tunnel,
        # where the guard table rejects it, so an IPv6-capable phone cannot send IPv6 around the VPN (it falls back to IPv4)
        ipv6 = f'server-ipv6 {network6}\ntun-ipv6\npush "route-ipv6 2000::/3"\n' if block_v6 else ""
        with open(f"/etc/openvpn/vpnmall-{proto}.conf", "w") as f:
            f.write(TEMPLATE.format(port=port, proto=proto, dev=dev, network=network, pki=pki.DIR, run=RUN, dns=dns, ipv6=ipv6,
                                    udp_only="explicit-exit-notify 1\n" if proto == "udp" else ""))
    open_network(cfg)


def ipv6_guard(cfg):
    """Should the tunnel carry the IPv6 black hole? openvpn.ipv6: "auto" (default) = yes when this server has IPv6 switched
    on (an IPv4-only host cannot give the tunnel an IPv6 address, so nothing is added and OpenVPN starts as before),
    "block" = always, "off" = never."""
    mode = str(cfg["openvpn"].get("ipv6", "auto")).lower()
    if mode == "off":
        return False
    if mode == "block":
        return True
    try:
        with open("/proc/sys/net/ipv6/conf/all/disable_ipv6") as f:
            return f.read().strip() == "0"
    except OSError:
        return False


def commands(cfg):
    if not ready(cfg):
        return {}
    return {f"openvpn-{proto}": ["openvpn", "--config", f"/etc/openvpn/vpnmall-{proto}.conf"] for proto, _ in servers(cfg)}


FORWARD_RULES = (
    ("-i", "vpnmall-+", "-j", "ACCEPT"),
    ("-o", "vpnmall-+", "-m", "conntrack", "--ctstate", "RELATED,ESTABLISHED", "-j", "ACCEPT"),
)


def firewall_tool():
    """The iptables that Docker's own rules live in (a host may use the legacy or the nft one), or None."""
    for tool in ("iptables-nft", "iptables-legacy"):
        if run(tool, "-S", "DOCKER-USER", check=False).returncode == 0:
            return tool
    return None


def guard_rules(cfg):
    """The OpenVPN egress guard + IPv6 black hole, as nft text for its own table (so a problem here never touches the
    counting or NAT tables). Only what comes IN from a tunnel interface (vpnmall-*) is matched, and only NEW connections:
    the OpenVPN servers' public ports (UDP/TCP 1194, reached directly or through a relay) and the replies of the clients'
    own connections are never matched.
      forward: a client's new connection to loopback/private/CGNAT/link-local/metadata addresses is rejected; all IPv6
               leaving a client is rejected (the leak guard, see render());
      input:   a client cannot start a connection to this server itself (only ping, and DNS to a resolver set in
               openvpn.dns that is on this server or the LAN)."""
    who = 'iifname "vpnmall-*" ct state new'
    resolvers = egress.parse(cfg["openvpn"].get("dns"))
    forward = egress.guard_lines(who, cfg, resolvers=resolvers)

    if not forward:
        return ""

    forward.append('iifname "vpnmall-*" meta nfproto ipv6 reject')
    accept = [line for line in egress.guard_lines(who, cfg, resolvers=resolvers) if line.endswith(" accept")]
    inbound = ['iifname "vpnmall-*" meta l4proto { icmp, ipv6-icmp } accept', *accept, f"{who} reject"]
    lines = [f"add table inet {GUARD_TABLE}", f"delete table inet {GUARD_TABLE}", f"table inet {GUARD_TABLE} {{",
             "  chain fwd { type filter hook forward priority -160; policy accept;",
             *(f"    {line}" for line in forward), "  }",
             "  chain in { type filter hook input priority -160; policy accept;",
             *(f"    {line}" for line in inbound), "  }", "}"]
    return "\n".join(lines) + "\n"


def open_network(cfg):
    """The clients' traffic is routed through this server: masquerade it, and let it pass Docker's FORWARD policy."""
    nets = ", ".join(f"{network}/24" for _, network, _ in SERVERS.values())
    run("nft", "-f", "-", input=(
        f"add table ip {NAT_TABLE}\ndelete table ip {NAT_TABLE}\n"
        f"table ip {NAT_TABLE} {{\n"
        f"  chain post {{\n"
        f"    type nat hook postrouting priority 100; policy accept;\n"
        f'    ip saddr {{ {nets} }} oifname != "vpnmall-*" masquerade\n'
        f"  }}\n"
        f"}}\n"))
    run("nft", "delete", "table", "inet", GUARD_TABLE, check=False)
    guard = guard_rules(cfg)
    if guard:
        try:
            run("nft", "-f", "-", input=guard)
        except RuntimeError as e:
            # OpenVPN itself must still come up: say it loudly (vpnmall-node doctor checks for the table too)
            print(f"[vpnmall-node] openvpn egress guard could not be loaded ({e}); clients are NOT isolated", flush=True)
    tool = firewall_tool()  # no DOCKER-USER chain = Docker does not close FORWARD, nothing to open
    for rule in FORWARD_RULES if tool else ():
        if run(tool, "-C", "DOCKER-USER", *rule, check=False).returncode != 0:
            run(tool, "-I", "DOCKER-USER", *rule)


def stop(cfg):
    run("nft", "delete", "table", "ip", NAT_TABLE, check=False)
    run("nft", "delete", "table", "inet", GUARD_TABLE, check=False)
    tool = firewall_tool()
    for rule in FORWARD_RULES if tool else ():
        run(tool, "-D", "DOCKER-USER", *rule, check=False)


def ask(proto, command):
    """One command to the management socket of a server; returns what it answered."""
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(3)
    try:
        sock.connect(f"{RUN}/{proto}.sock")
        sock.sendall(command.encode() + b"\n")
        text = b""
        while not (text.rstrip().endswith(b"END") or b"SUCCESS" in text or b"ERROR" in text):
            chunk = sock.recv(65536)
            if not chunk:
                break
            text += chunk
        return text.decode(errors="replace")
    finally:
        sock.close()


def clients(cfg):
    """Connected clients of every server: [{user, ip, addr, proto, seconds, total}]."""
    if time.monotonic() - looked["at"] < 2:
        return looked["clients"]
    found = []
    for proto, _ in servers(cfg):
        try:
            text = ask(proto, "status 3")
        except OSError:
            continue
        columns = []
        for line in text.splitlines():
            cells = line.split("\t")
            if cells[0] == "HEADER" and cells[1] == "CLIENT_LIST":
                columns = cells[2:]
            elif cells[0] == "CLIENT_LIST" and columns:
                row = dict(zip(columns, cells[1:]))
                addr = row["Real Address"]
                found.append({
                    "user": row.get("Username") or row["Common Name"],
                    "ip": addr.rsplit(":", 1)[0], "addr": addr, "proto": proto,
                    "seconds": max(int(time.time()) - int(row["Connected Since (time_t)"]), 0),
                    "total": int(row["Bytes Received"]) + int(row["Bytes Sent"]),
                })
    looked.update(at=time.monotonic(), clients=found)
    return found


def finished():
    """The notes openvpn left when sessions ended: {session address: (username, total bytes)}."""
    notes = {}
    if not os.path.isdir(RUN):
        return notes
    for name in os.listdir(RUN):
        path = f"{RUN}/{name}"
        if name.endswith((".sock", ".sh")) or "." not in name or not os.path.isfile(path):
            continue
        try:
            user, received, sent = open(path).read().split()
            notes[name.rsplit(".", 2)[0]] = (user, int(received) + int(sent))
            os.remove(path)
        except (OSError, ValueError):
            pass
    return notes


def sync(cfg):
    """Every tick: tells the connect script each user's device limit, and forgets the session notes of connections
    that are gone (openvpn killed, or a disconnect that never ran). A note younger than 20 s may be a client that is
    not in the status yet."""
    if not ready(cfg):
        return
    folder = f"{RUN}/limits"
    wanted = {row["username"]: str(row["devices"]) for row in users.all_users()}
    for name in os.listdir(folder):
        if name not in wanted:
            os.remove(f"{folder}/{name}")
    for name, value in wanted.items():
        path = f"{folder}/{name}"
        if not os.path.exists(path) or open(path).read() != value:
            with open(path + ".tmp", "w") as f:
                f.write(value)
            os.replace(path + ".tmp", path)
    alive = {c["addr"] for c in clients(cfg)}
    root = f"{RUN}/sessions"
    for user in os.listdir(root):
        for note in os.listdir(f"{root}/{user}"):
            path = f"{root}/{user}/{note}"
            if note not in alive and time.time() - os.path.getmtime(path) > 20:
                os.remove(path)


def usage(cfg):
    """Bytes used since the last call: {username: bytes}. A session's counter restarts at every connection, so
    this keeps what it showed last time; the final numbers of ended sessions come from the disconnect notes."""
    deltas = {}
    notes = finished()
    alive = clients(cfg)
    for c in alive:
        if c["addr"] in notes:
            continue
        last = state.get(c["addr"], (c["user"], 0))[1]
        deltas[c["user"]] = deltas.get(c["user"], 0) + max(c["total"] - last, 0)
        state[c["addr"]] = (c["user"], c["total"])
    for addr, (user, total) in notes.items():
        last = state.pop(addr, (user, 0))[1]
        deltas[user] = deltas.get(user, 0) + max(total - last, 0)
    listed = {c["addr"] for c in alive}
    for addr in [a for a in state if a not in listed]:
        del state[addr]  # gone without a note (openvpn was killed): at most one look of its bytes is lost
    return deltas


def online(cfg):
    return clients(cfg)


def drop(conn):
    ask(conn["proto"], f"kill {conn['addr']}")


def profile(cfg):
    """The client file, the same for every customer (the username and password are typed in the app)."""
    host = host_of(cfg, "openvpn")

    if not host:
        raise ValueError("set the host first: vpnmall-node host <domain-or-ip>")
    if not ready(cfg):
        raise ValueError("no certificate yet: vpnmall-node pki create (or import)")
    remotes = "\n".join(f"remote {host} {port} {proto}" for proto, port in servers(cfg))
    if not remotes:
        raise ValueError("OpenVPN is off on both UDP and TCP")
    return PROFILE.format(remotes=remotes, name=pki.server_name(), ca=pki.read("ca.crt"),
                          tls_crypt=pki.read("tls-crypt.key"))
