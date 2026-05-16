#!/usr/bin/env bash

set -e

docker compose up -d cloudflared

echo -n "Waiting for tunnel URL"
for ((i=1; i<=20; i++)); do
  URL=$(docker compose logs cloudflared 2>&1 | grep -o 'https://[a-z0-9-]*\.trycloudflare\.com' | tail -1)
  [ -n "$URL" ] && break
  echo -n "."
  sleep 1
done
echo

if [ -z "$URL" ]; then
  echo "Failed to get tunnel URL" >&2
  exit 1
fi

echo "Tunnel: $URL"
sed -i "s|server_url:.*|server_url: $URL|" headscale.yaml
docker compose up -d headscale

echo """
Headscale UI:  $URL
Tailscale login-server: $URL
"""
