# VPN

```shell
# Install Docker
sudo apt-get update -y
sudo apt-get install -y docker.io docker-compose

# Create Cloudflared credentials file from base64-encoded environment variable
echo -n $CF_TOKEN | base64 -d | sed 's/"a"/"AccountTag"/;s/"t"/"TunnelID"/;s/"s"/"TunnelSecret"/' > sandbox.json

# Initialize Docker Swarm (required for secrets)
docker swarm init

# Create Docker secret for Cloudflared credentials
docker secret create cloudflare_creds sandbox.json

# Run the VPN server
docker stack deploy -d -c compose.yaml vpn

# FIXME: Create DNS record for the tunnel
docker exec $(docker ps -q -f name=vpn_cloudflare) cloudflared tunnel login
docker exec $(docker ps -q -f name=vpn_cloudflare) cloudflared tunnel route dns sandbox hs.sdbx.labsonline.ca

# Create user + preauth key
docker exec $(docker ps -q -f name=vpn_headscale) headscale users create sandbox

USER_ID=$(docker exec $(docker ps -q -f name=vpn_headscale) headscale users list -o json | grep -o '"id": [0-9]*' | head -1 | grep -o '[0-9]*')
docker exec $(docker ps -q -f name=vpn_headscale) headscale preauthkeys create --user "$USER_ID" --reusable --expiration 24h

# Monitor logs for troubleshooting
docker service logs --follow vpn_headscale

# On client — point at tunnel URL instead of Tailscale
LOGIN_SERVER=https://hs.sdbx.labsonline.ca
AUTH_KEY=<preauth-key>
sudo tailscale up --login-server=$LOGIN_SERVER --auth-key=$AUTH_KEY --accept-routes --reset

# Verify DERP path being used (expected without direct UDP)
tailscale netcheck
tailscale status

# Stop the VPN server
docker stack rm vpn
```

---

Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.
