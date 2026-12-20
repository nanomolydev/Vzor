#!/bin/bash
# A TURN server for room voice (coturn) on Emil's server: when two devices can't reach each other
# directly (mobile network, VPN, strict NAT), the call goes through it. Voice only: about
# 50 kbit/s a person, limits below keep it so.
#
# Run on the server as root: bash setup.sh
# No lasting password anywhere but here: the secret is made on the server, kept in
# /etc/vzor-relay.env (TURN_SECRET), and vzor-relay hands the app a pass for a day made from it
# (GET /turn, coturn's use-auth-secret).
set -euo pipefail
ENV=/etc/vzor-relay.env
if ! grep -q '^TURN_SECRET=' "$ENV" 2>/dev/null; then
  echo "TURN_SECRET=$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')" >> "$ENV"
  chmod 600 "$ENV"
fi
TURN_SECRET=$(grep '^TURN_SECRET=' "$ENV" | cut -d= -f2-)

IP=$(curl -s4 --max-time 10 https://api.ipify.org || hostname -I | awk '{print $1}')

if ! command -v turnserver >/dev/null; then
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq coturn
fi

cat > /etc/turnserver.conf <<EOF
# Vzor room voice. Made by tools/turn/setup.sh.
listening-port=3478
listening-ip=$IP
external-ip=$IP
relay-ip=$IP
min-port=49160
max-port=49260
realm=vzor
fingerprint
use-auth-secret
static-auth-secret=$TURN_SECRET
# Voice only: a few sessions a person, 200 kbit/s each, 100 sessions in all.
user-quota=12
total-quota=100
max-bps=200000
stale-nonce=600
# Never a way into this server or its networks.
no-multicast-peers
no-loopback-peers
denied-peer-ip=0.0.0.0-0.255.255.255
denied-peer-ip=10.0.0.0-10.255.255.255
denied-peer-ip=100.64.0.0-100.127.255.255
denied-peer-ip=127.0.0.0-127.255.255.255
denied-peer-ip=169.254.0.0-169.254.255.255
denied-peer-ip=172.16.0.0-172.31.255.255
denied-peer-ip=192.168.0.0-192.168.255.255
denied-peer-ip=$IP
no-cli
no-tls
no-dtls
log-file=/var/log/turnserver.log
simple-log
EOF
chmod 640 /etc/turnserver.conf
chgrp turnserver /etc/turnserver.conf 2>/dev/null || true

# Debian/Ubuntu ship it off.
[ -f /etc/default/coturn ] && sed -i 's/^#\?TURNSERVER_ENABLED=.*/TURNSERVER_ENABLED=1/' /etc/default/coturn
systemctl enable coturn >/dev/null 2>&1
systemctl restart coturn
sleep 1
systemctl is-active coturn
# The relay hands out the passes: it reads TURN_SECRET from its env file at start.
systemctl restart vzor-relay
systemctl is-active vzor-relay
ss -lntup | grep -E ':3478 ' || true
