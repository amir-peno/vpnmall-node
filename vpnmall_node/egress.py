"""Where customers may NOT connect to from the node: the node itself, private networks and cloud metadata.

A customer's SSH tunnel (and an OpenVPN client's traffic) leaves from this server, so without a guard a customer could
open a tunnel to 127.0.0.1 (databases, the Docker API, this node's own API), to a LAN behind the server, or to the cloud
metadata service. These helpers build the nftables rules; ssh.py and openvpn.py put them in their tables.

The rules only ever match NEW connections that a customer starts (`ct state new`), going OUT. The connections customers
make TO the node (SSH on 2222, OpenVPN on 1194, whether they come directly or through a relay in another country, a reverse
tunnel on 127.0.0.1, Docker's bridge or a private WireGuard/GRE address) are never touched: their packets are not "new
outbound", and nothing here is a rule on incoming traffic. Reply packets of those connections are established, so they pass.
"""
import ipaddress

# customers' Linux users live in this uid range (Dockerfile: UID_MIN/UID_MAX in /etc/login.defs)
UID_MIN = 100000
UID_MAX = 199999
UID_MATCH = f"meta skuid {UID_MIN}-{UID_MAX}"

DENY4 = ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16"]
# fc00::/7 holds fd00:ec2::254 (the AWS IPv6 metadata address); fe80::/10 is link-local
DENY6 = ["::1/128", "fc00::/7", "fe80::/10"]


def parse(items):
    """Addresses/CIDRs from a list (or a comma separated text) -> ([IPv4 networks], [IPv6 networks]) as text, overlaps merged
    (nftables refuses a set whose ranges overlap). An entry that is not an address is skipped."""
    if isinstance(items, str):
        items = items.split(",")
    v4, v6 = [], []
    for item in items or []:
        item = str(item).strip()
        if not item:
            continue
        try:
            net = ipaddress.ip_network(item, strict=False)
        except ValueError:
            print(f"[vpnmall-node] ignoring '{item}': not an IP address or network", flush=True)
            continue
        (v4 if net.version == 4 else v6).append(net)
    return [str(n) for n in ipaddress.collapse_addresses(v4)], [str(n) for n in ipaddress.collapse_addresses(v6)]


def contains(networks, ip):
    """Is the address inside any of the networks (text list from parse)?"""
    try:
        address = ipaddress.ip_address(ip)
    except ValueError:
        return False
    if address.version == 6 and address.ipv4_mapped is not None:
        address = address.ipv4_mapped
    nets = [ipaddress.ip_network(n) for n in networks]
    return any(address.version == net.version and address in net for net in nets)


def nameservers(path="/etc/resolv.conf"):
    """The resolvers of this server, as ([v4], [v6]): customers' tunnels to a host name need them, even when they are on
    127.0.0.53 or a private address."""
    found = []
    try:
        with open(path) as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 2 and parts[0] == "nameserver":
                    found.append(parts[1].split("%")[0])
    except OSError:
        pass
    return parse(found)


def settings(cfg):
    """(guard on?, [allowed v4], [allowed v6]) from cfg['egress']: 'allow' = networks customers may still reach."""
    egress = cfg.get("egress") or {}
    allow4, allow6 = parse(egress.get("allow"))
    return bool(egress.get("guard", True)), allow4, allow6


def _set(items):
    return "{ " + ", ".join(items) + " }"


def guard_lines(who, cfg, accept=(), resolvers=((), ())):
    """nft rule lines (in the order they must run) that refuse a customer's NEW connection to the denied networks.
    `who` is the match that says "a customer's new connection" (for SSH: the uid range; for OpenVPN: the tunnel interface).
    `accept` are extra rule tails that go first (the udpgw port); `resolvers` ([v4], [v6]) may be reached on port 53 only."""
    guard, allow4, allow6 = settings(cfg)
    if not guard:
        return []
    lines = [f"{who} {tail}" for tail in accept]
    for version, addrs in (("ip", resolvers[0]), ("ip6", resolvers[1])):
        for addr in addrs:
            for proto in ("udp", "tcp"):
                lines.append(f"{who} {version} daddr {addr} {proto} dport 53 accept")
    if allow4:
        lines.append(f"{who} ip daddr {_set(allow4)} accept")
    if allow6:
        lines.append(f"{who} ip6 daddr {_set(allow6)} accept")
    lines.append(f"{who} ip daddr {_set(DENY4)} counter reject")
    lines.append(f"{who} ip6 daddr {_set(DENY6)} counter reject")
    return lines
