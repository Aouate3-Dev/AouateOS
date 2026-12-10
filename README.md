# BrenduhOS

A Debian 13 (trixie) server distro: NAS (Samba/NFS), KVM virtual machines,
Podman containers, Plex Media Server and Pi-hole, all set up out of the box
behind a default-deny firewall. A custom Go web panel comes in Phase 2.

"BrenduhOS" is a working name. To rename it, change `distro.conf`, then run
`grep -rl brenduhos . | xargs sed -i 's/brenduhos/newname/g'` and rename the
`packaging/brenduhos*` directories.

## Status

| Phase | What | State |
| --- | --- | --- |
| 0 | Build pipeline: packages, ISO, CI, test VM | Done, needs first real ISO build |
| 1 | Headless appliance: NAS, VMs, containers, Plex, Pi-hole, firewall | Done, needs testing in a VM |
| 2 | Go web panel (`paneld` + `panel-agent`) | Next |

## Quick start

```sh
make test     # static checks (shellcheck, nft -c, testparm, preseed, units)
make iso      # builds build/brenduhos-0.1.0-amd64.hybrid.iso (uses podman/docker
              # with a debian:trixie container unless you're on Debian 13 as root)
make vm       # boots the ISO in QEMU with an OS disk + 2 data disks
make vm-installed   # boot the installed VM again without the ISO
```

Write the ISO to a USB stick with `dd` or Balena Etcher. At the boot menu
choose **Install** (not Live).

The installer asks for: hostname, your admin username and password, and
which disk to install to. Pick the OS disk and leave data disks alone.

## What happens on first boot

`brenduhos-firstboot.service` runs these steps once. A failed step is retried
on the next boot. It needs internet, because Plex and Pi-hole are downloaded
then. The log is at `/var/log/brenduhos-firstboot.log`.

1. **10-network:** converts the installer's network setup to
   systemd-networkd with a `br0` bridge. Static IPs are kept, and the NIC's MAC
   is kept so DHCP reservations still match. If `br0` doesn't come up, it rolls
   back to the original config.
2. **20-media-share:** creates `/srv/media/{movies,tv,music}`, owned by the
   `media` group, and shares it as `\\server\media`.
3. **30-libvirt:** sets up the `default` NAT network and a `host-bridge`
   network so VMs can sit directly on your LAN.
4. **40-plex:** adds Plex's official repo (`repo.plex.tv`, v2 key), installs
   `plexmediaserver`, adds the `plex` user to `media` (for the library) and to
   `render`/`video` (for GPU transcoding), and opens the Plex ports.
5. **50-pihole:** generates an admin password, pulls `pihole/pihole`, and runs
   it as a Quadlet systemd service with host networking. Its web UI is moved to
   8080/8443 and DNS is bound to `br0` only.

Then log in and run `brenduhos-info` (or `sudo brenduhos-info` to also
see the Pi-hole password). To use the SMB share, set your Samba password
once with `sudo smbpasswd -a $USER`.

To claim Plex, open `http://<server-ip>:32400/web` from a device on the
same LAN.

## Firewall

nftables blocks all inbound traffic by default. The rules live in their own
`inet brenduhos` table, so they don't interfere with libvirt's or Podman's
tables. Each feature is a preset that opens its ports to private (LAN)
addresses only.

```sh
brenduhos-firewall list
sudo brenduhos-firewall enable nfs
sudo brenduhos-firewall disable ssh
```

| Preset | Ports | Default |
| --- | --- | --- |
| ssh | TCP 22 | on |
| virt-internal | DNS/DHCP on virbr*/podman* bridges | on |
| smb | TCP 445, 5357; UDP 3702 | on |
| mdns | UDP 5353 | on |
| plex | TCP 32400, 8324, 32469; UDP 1900, 32410, 32412-32414 | on after Plex installs |
| pihole | TCP/UDP 53; TCP 8080, 8443 | on after Pi-hole starts |
| nfs | TCP 2049 (NFSv4 only) | off |
| pihole-dhcp | UDP 67 | off |
| panel | TCP 80, 443 | off until Phase 2 |

For Plex remote access, forward TCP 32400 on your router.

## Layout

```
distro.conf                 name/version/suite — single source of truth
packaging/build-debs.sh     packaging/<pkg>/ trees -> build/debs/*.deb
packaging/brenduhos-base    firewall, br0 networking, first-boot runner, updates, branding
packaging/brenduhos-nas     Samba, NFSv4, RAID/fs tools, avahi, wsdd, media share
packaging/brenduhos-virt    KVM/QEMU, libvirt, OVMF, swtpm, noVNC, host-bridge network
packaging/brenduhos-containers  Podman + Docker-compatible socket, Quadlet
packaging/brenduhos-apps    Plex + Pi-hole first-boot installs and firewall presets
packaging/brenduhos         metapackage: everything
iso/                        live-build config, installer preseed, image hook
scripts/build-iso.sh        ISO build (native or in a debian:trixie container)
scripts/run-vm.sh           QEMU test VM
tests/run-tests.sh          static checks
.github/workflows/build.yml CI: checks, .debs, ISO artifact
```

## Known limitations (v0.1)

- First boot needs internet: Plex's license doesn't allow putting its package
  inside the ISO.
- The installer is text mode and boots to the Live entry by default; you have
  to pick **Install** yourself. Making Install the default needs custom
  bootloader templates.
- `systemd-resolved` runs with its stub listener off so Pi-hole can have port
  53. The server itself resolves via your upstream DNS, not Pi-hole, so it keeps
  working if the container is down.
- The media library starts on the boot disk; Phase 3 moves it onto a data pool.
