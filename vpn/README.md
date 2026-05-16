# VPN

```shell
# Install Docker
sudo apt-get update -y
sudo apt-get install -y docker.io docker-compose

# Run the VPN server
run.sh

# Create user + preauth key
docker compose exec headscale headscale users create sandbox
docker compose exec headscale headscale preauthkeys create --user sandbox --reusable --expiration 24h

# On client — point at tunnel URL instead of Tailscale
sudo tailscale up --login-server=<tunnel-url> --auth-key=<preauth-key> --accept-routes --reset

# Verify DERP path being used (expected without direct UDP)
tailscale netcheck
tailscale status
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
