# Base image: Debian 12 (bookworm). To freeze it exactly, build with
#   docker compose build --build-arg DEBIAN_IMAGE=debian:12-slim@sha256:<digest you checked>
ARG DEBIAN_IMAGE=debian:12-slim

# The only thing downloaded from outside Debian's own repositories: UDP over the SSH tunnel for video calls, badvpn's udpgw
# (not packaged for Debian 12), built from its source at a release tag. For a stricter pin, give the commit you reviewed:
#   docker compose build --build-arg BADVPN_REF=<commit sha>
FROM ${DEBIAN_IMAGE} AS udpgw
ARG BADVPN_REF=1.999.130
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential cmake git ca-certificates \
    && git clone https://github.com/ambrop72/badvpn.git /src \
    && git -C /src checkout "${BADVPN_REF}" \
    && cmake -S /src -B /build -DBUILD_NOTHING_BY_DEFAULT=1 -DBUILD_UDPGW=1 \
    && make -C /build install

FROM ${DEBIAN_IMAGE}

RUN apt-get update \
    && apt-get install -y --no-install-recommends python3 ca-certificates openssh-server openssl procps passwd iproute2 nftables iptables openvpn \
    && rm -rf /var/lib/apt/lists/*

# Customers' Linux users live far above the host's own users: the container shares the host's network, and the
# traffic counters match on the numeric uid. (The egress guard in vpnmall_node/modules/ssh.py uses the same range.)
RUN sed -i 's/^UID_MIN.*/UID_MIN 100000/; s/^UID_MAX.*/UID_MAX 199999/' /etc/login.defs

COPY --from=udpgw /usr/local/bin/badvpn-udpgw /usr/local/bin/badvpn-udpgw
COPY vpnmall_node /app/vpnmall_node
ENV PYTHONPATH=/app PYTHONUNBUFFERED=1
ENTRYPOINT ["python3", "-m", "vpnmall_node.supervisor"]
