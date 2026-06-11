# Auto Install

```shell
# Generate seed.iso for autoinstall
mkisofs -output hack/seed.iso -volid cidata -joliet -rock autoinstall/meta-data autoinstall/user-data
```

---

## Todos

- [ ] add frr
- [ ] add bind
- [ ] add wireguard
- [ ] add cloudflared
