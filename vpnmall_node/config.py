"""The one config file (/data/config.json) every other part is rendered from."""
import json
import os

VERSION = "1.0.0"
DATA = os.environ.get("VPNMALL_DATA", "/data")
PATH = f"{DATA}/config.json"

DEFAULTS = {
    "host": "",
    # allowed_ips: addresses/CIDRs that may call the API ([] = any, as before). Behind a tunnel, list the panel AND the
    # relay/tunnel address the panel's calls arrive from. The env var ALLOWED_PANEL_IPS (comma separated) wins when set.
    "api": {"port": 8443, "key": "", "allowed_ips": []},
    # ssh.udpgw: UDP for video calls over the tunnel, on 127.0.0.1 only; 0 = off
    # ssh.max_startups: sshd's MaxStartups (connections still in login at once). Generous on purpose: hundreds of customers
    #   arriving through ONE relay address reconnect at the same moment. "start:rate:full"
    # ssh.rate_limit: new SSH connections per minute allowed from ONE address, 0 = off (the default). Turn it on only when
    #   customers connect from their own addresses; behind a relay they all share one address, which would be cut off.
    "ssh": {"port": 2222, "udpgw": 7300, "max_startups": "100:30:400", "rate_limit": 0},
    # addresses/CIDRs of your relay / tunnel endpoints: never rate limited. Loopback and Docker bridges are always exempt.
    # The env var TRUSTED_TUNNEL_IPS (comma separated) wins when set.
    "trusted_tunnel_ips": [],
    # a port of 0 = that server is off; ipv6: "auto" (block IPv6 leaks when the server has IPv6 on) | "block" | "off"
    "openvpn": {"udp": 1194, "tcp": 1194, "dns": ["1.1.1.1", "8.8.8.8"], "ipv6": "auto"},
    # egress guard (vpnmall_node/egress.py): customers cannot open connections to the node itself, private networks or cloud
    # metadata. allow = networks (CIDR) they may still reach, e.g. a private resolver or an internal service you want to offer.
    "egress": {"guard": True, "allow": []},
    # protocols switched on; a group is a set of protocols a subscription may use
    "protocols": ["ssh", "openvpn"],
}

# these groups always exist; the admin may add more
DEFAULT_GROUPS = {"ssh": ["ssh"], "openvpn": ["openvpn"], "ssh+openvpn": ["ssh", "openvpn"]}


def host_of(cfg, protocol):
    """The address customers use for a protocol: its own host when one is set, else the host of the node."""
    return cfg[protocol].get("host") or cfg["host"]


def env_list(name):
    """A comma separated environment variable as a list (empty when unset or blank)."""
    return [item.strip() for item in os.environ.get(name, "").split(",") if item.strip()]


def allowed_panel_ips(cfg):
    """Who may call the API: ALLOWED_PANEL_IPS when set, else api.allowed_ips. [] = anybody."""
    return env_list("ALLOWED_PANEL_IPS") or list(cfg["api"].get("allowed_ips") or [])


def trusted_tunnel_ips(cfg):
    """Relay/tunnel addresses that are never rate limited: TRUSTED_TUNNEL_IPS when set, else trusted_tunnel_ips."""
    return env_list("TRUSTED_TUNNEL_IPS") or list(cfg.get("trusted_tunnel_ips") or [])


def load():
    cfg = json.loads(json.dumps(DEFAULTS))
    if os.path.exists(PATH):
        with open(PATH) as f:
            saved = json.load(f)
        for key, value in saved.items():
            if isinstance(value, dict) and isinstance(cfg.get(key), dict):
                cfg[key].update(value)
            else:
                cfg[key] = value
    cfg["groups"] = {**DEFAULT_GROUPS, **cfg.get("groups", {})}
    return cfg


def save(cfg):
    os.makedirs(DATA, exist_ok=True)
    tmp = PATH + ".tmp"
    with open(tmp, "w") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, PATH)
