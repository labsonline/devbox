# Redfish

Client-side walkthrough for driving the [sushy-tools](https://docs.openstack.org/sushy-tools/latest/)
Redfish emulator set up in [KCM.md](KCM.md#redfish-bmc-emulator): listing
the libvirt "bare metal" systems it exposes (`bmh-01`/`bmh-02`/`bmh-03`,
`kcm`, `maas`, `ucp`), mounting virtual media, and power-cycling a node the
same way a real BMC would be driven. This is the manual/scripted
counterpart to the [autoinstall](AUTOINSTALL.md) seed-ISO flow in the
[RUNBOOK.md](RUNBOOK.md) persistent path — instead of attaching media to a
libvirt domain directly, media is mounted through the Redfish API against
the node's BMC endpoint.

## Environment

```sh
cp example.env .env   # fill in REDFISH_PASSWORD and MEDIA_URL
set -a; source .env; set +a
```

`REDFISH_URL`, `REDFISH_USERNAME`, `REDFISH_PASSWORD`, `MEDIA_URL`,
`INSTALLER`, and `AUTOINSTALL` come from `.env`. `NODE_ID`, `MEDIA_ID`, and
`SEED_MEDIA_ID` are not static config — they are discovered per run from the
`Systems` and `VirtualMedia` list responses below and exported before the
commands that need them.

```sh
# get node list
curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems

# get node info
curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems/$NODE_ID

# enumerate available media — pick one ID for the installer, a second for
# the optional autoinstall seed; sushy-tools exposes distinct slots per node
curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems/$NODE_ID/VirtualMedia

# mount installer virtual media
curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems/$NODE_ID/VirtualMedia/Cd/Actions/VirtualMedia.InsertMedia \
  -X POST -H "Content-Type: application/json" \
  -d "{\"Image\": \"$MEDIA_URL/$INSTALLER.iso\", \"Inserted\": true, \"WriteProtected\": true}"

# mount optional autoinstall media as a second volume alongside the
# installer — same pattern as attaching hack/seed.iso in AUTOINSTALL.md
curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems/$NODE_ID/VirtualMedia/Floppy/Actions/VirtualMedia.InsertMedia \
  -X POST -H "Content-Type: application/json" \
  -d "{\"Image\": \"$MEDIA_URL/$AUTOINSTALL.iso\", \"Inserted\": true, \"WriteProtected\": true}"

# TODO: add instruction for http cloudinit if no floppy (ex.: aarch64 on libvirt)

# set boot override and power on
curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems/$NODE_ID \
  -X PATCH -H "Content-Type: application/json" \
  -d '{"Boot": {"BootSourceOverrideTarget": "Cd", "BootSourceOverrideEnabled": "Once"}}'

curl -sk -u $REDFISH_USERNAME:$REDFISH_PASSWORD $REDFISH_URL/Systems/$NODE_ID/Actions/ComputerSystem.Reset \
  -X POST -H "Content-Type: application/json" \
  -d '{"ResetType": "On"}'
```

## References

- [KCM.md](KCM.md#redfish-bmc-emulator) — standing up the sushy-tools
  emulator these commands target
- [AUTOINSTALL.md](AUTOINSTALL.md) — the seed-ISO contents mounted as the
  optional autoinstall media above
