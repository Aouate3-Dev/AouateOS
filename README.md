# AouateOS

A Debian 13 (trixie) server distro: NAS (Samba/NFS), KVM virtual machines,
Podman containers, Plex Media Server and Pi-hole, all set up out of the box
behind a default-deny firewall. A custom Go web panel (HTTPS, port 443) manages it all from a browser.

Names live in `distro.conf`. Package and file names use the id `aouateos`.

## Status

| Phase | What | State |
| --- | --- | --- |
| 0 | Build pipeline: packages, ISO, CI, test VM | Done, needs first real ISO build |
| 1 | Headless appliance: NAS, VMs, containers, Plex, Pi-hole, firewall | Done, needs testing in a VM |
| 2 | Go web panel (`panel/`, single static binary) | v1 built: dashboard, disks, shares, VMs, containers, apps, services, firewall, updates, backups, logs |

## Quick start

```sh
make test     # static checks (shellcheck, nft -c, testparm, preseed, units)
make iso      # builds build/aouateos-0.1.0-amd64.hybrid.iso (uses podman/docker
              # with a debian:trixie container unless you're on Debian 13 as root)
make vm       # boots the ISO in QEMU with an OS disk + 2 data disks
make vm-installed   # boot the installed VM again without the ISO
```

Write the ISO to a USB stick with `dd` or Balena Etcher. At the boot menu
choose **Install** (not Live).

The installer asks for: hostname, your admin username and password, and
which disk to install to. Pick the OS disk and leave data disks alone.

## What happens on first boot

`aouateos-firstboot.service` runs these steps once. A failed step is retried
on the next boot. It needs internet, because Plex and Pi-hole are downloaded
then. The log is at `/var/log/aouateos-firstboot.log`.

1. **10-network:** converts the installer's network setup to
   systemd-networkd with a `br0` bridge. Static IPs are kept, and the NIC's MAC
   is kept so DHCP reservations still match. If `br0` doesn't come up, it rolls
   back to the original config. On desktop installs, step **61-netmanager**
   then hands `br0` to NetworkManager, so the tray applet shows and edits the
   real connection (headless servers stay on systemd-networkd).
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

Then log in and run `aouateos-info` (or `sudo aouateos-info` to also
see the Pi-hole password). To use the SMB share, set your Samba password
once with `sudo smbpasswd -a $USER`.

To claim Plex, open `http://<server-ip>:32400/web` from a device on the
same LAN.

## Security

Security is on by default, not left as an option:

| Area | What AouateOS does |
| --- | --- |
| Network | Default-deny nftables; every service is LAN-only; dropped packets are sampled to the kernel log (`journalctl -k \| grep aouateos-drop`) |
| SSH | No root login, only `admins`/`sudo` groups, 3 tries, rate-limited; `sudo aouateos-ssh-keyonly` switches to key-only after checking you have a key, so you can't lock yourself out |
| Brute force | fail2ban bans IPs that keep failing SSH logins (1 h, longer for repeat offenders, up to 1 week) |
| Identity | The ISO has no SSH host keys or machine-id; each install generates its own |
| Kernel | Hardened sysctls (no unprivileged eBPF, restricted ptrace/dmesg/kernel pointers, no ICMP redirects or source routing); unused risky protocols (DCCP, SCTP, RDS, TIPC) blocked |
| Confinement | AppArmor on (Debian profiles for libvirt and others). Samba gets an AouateOS profile that follows your shares; it starts in log-only mode (see *Confinement (AppArmor)* below) |
| Samba | SMB2+ only, no NetBIOS, no anonymous or guest access, NTLMv2 only, encryption when the client supports it |
| Updates | Debian security updates install automatically every day |
| Secrets | Pi-hole admin password generated per install and stored root-only (mode 600) |
| Web panel | Signing in only lets you look. Changing anything, opening the terminal, a VM console or the file manager asks for your password again (and your 2FA code if it is on). It stays unlocked for ten minutes of activity, never more than an hour, and the Locked/Unlocked button in the top bar locks it again. Every unlock is in the log (`journalctl -u aouateos-panel \| grep elevat`). The service also runs with a restricted syscall/socket/clock/hostname/kernel-log sandbox. `-no-elevation` turns the re-ask off (not recommended) |
| Disk encryption | The graphical installer shows an "Encrypt system" box on the disk page; the text installer offers "Guided - use entire disk and set up encrypted LVM". Turn it on for laptops |
| Kernel choice | The installer asks for the Debian kernel (signed, default) or XanMod. XanMod is unsigned, so it is refused while Secure Boot is on; change it any time on the Kernel page |
| Audit | `sudo aouateos-check`: firewall, fail2ban, SSH, AppArmor, pending updates, reboot needed, listening ports, SMART, RAID |

Run `sudo aouateos-check` after first boot and whenever something feels off.

## Firewall

nftables blocks all inbound traffic by default. The rules live in their own
`inet aouateos` table, so they don't interfere with libvirt's or Podman's
tables. Each feature is a preset that opens its ports to private (LAN)
addresses only.

```sh
aouateos-firewall list
sudo aouateos-firewall enable nfs
sudo aouateos-firewall disable ssh
```

| Preset | Ports | Default |
| --- | --- | --- |
| ssh | TCP 22 (rate-limited) | on |
| virt-internal | DNS/DHCP on virbr*/podman* bridges | on |
| smb | TCP 445, 5357; UDP 3702 | on |
| mdns | UDP 5353 | on |
| plex | TCP 32400, 8324, 32469; UDP 1900, 32410, 32412-32414 | on after Plex installs |
| pihole | TCP/UDP 53; TCP 8080, 8443 | on after Pi-hole starts |
| nfs | TCP 2049 (NFSv4 only) | off |
| pihole-dhcp | UDP 67 | off |
| plex-remote | TCP 32400 from anywhere | off |
| rdp | TCP 3389 (rate-limited) | on when RDP is picked |
| steam | UDP 27031-27036; TCP 27036, 27037 | on when Steam is picked |
| homeassistant / jellyfin / arr / uptime-kuma / syncthing / navidrome / audiobookshelf | app web UIs | on when the app is installed |
| torrent | TCP/UDP 6881 from anywhere | on with the arr apps |
| panel | TCP 80, 443 (80 only redirects) | on |

For direct Plex remote streaming, enable `plex-remote` (or tick it in the
setup wizard) and forward TCP 32400 on your router. Without it, Plex remote
access still works through Plex's slower relay.

## Setup wizard

`sudo aouateos-setup` over SSH or on the console gives a text wizard; on the
desktop, **AouateOS Setup** in the menu (or `aouateos-setup-gui`) runs the same
wizard in windows, and it opens by itself at an admin's first desktop login.
The first run walks through every step; later runs open a menu to change one
section. Nothing is applied until the review screen.

Steps: server name and time zone, network (DHCP or fixed IP), SSH key and
key-only login, file-sharing password, desktop / Steam / RDP / apps, Pi-hole
upstream DNS and password, backups, phone alerts, firewall ports, and
automatic reboot after updates. Log: `/var/log/aouateos-setup.log`.

## Wake-on-LAN, scheduled tasks and the web terminal

- **Wake-on-LAN** (panel page): lets other computers wake this machine (`aouateos-wol enable`,
  Ethernet only) and sends wake-up packets to machines you list.
- **Scheduled tasks** (panel page, `aouateos-schedule`): run a command hourly, daily, weekly,
  monthly or after boot as a systemd timer. Output is in the journal and a failed run sends an alert.
- **Terminal** (panel page): a command line in the browser. Off until you turn it on. It starts the
  normal Linux login prompt, so a user name and password are needed on top of the panel sign-in,
  and every opened terminal is written to the panel's audit log. At most three at once.

### File manager

The panel's **File manager** page browses, uploads, downloads, renames and deletes
files in your Samba shares, `/home`, `/srv`, `/mnt` and `/media`. Paths are resolved
with symlinks followed and must stay inside the chosen location; deleting a symlink
removes only the link, uploads never overwrite, and every change is audit-logged.

### Disk and temperature history and alerts

The panel's **History** page also charts the fullest drive and the hottest sensor for the
last week. When a drive stays at 90% or more, or a sensor stays at 85 °C or more for about
ten minutes, the panel sends an alert through `aouateos-notify` (at most once a day per
problem, and again only after the value has dropped well below the limit).

### Free HTTPS certificates (Let's Encrypt)

If you own a domain, **Web names → Use a real domain** (or `sudo aouateos-proxy public
home.example.com you@example.com`) switches every name to a free Let's Encrypt
certificate that all devices trust without installing anything. You create the DNS
records (a wildcard or one per name) and forward ports 80 and 443 on your router;
the `web-public` firewall preset is switched on for you. The admin panel stays
reachable only from private networks. `sudo aouateos-proxy lan` goes back to private names.

### Computer backups (Time Machine and Windows/Linux PCs)

**Computer backups** gives each Mac, Windows or Linux computer its own private backup space
on the server, limited to one login. Mac ones are real Time Machine destinations (advertised
over Bonjour, optional size limit); for Windows or Linux it is a locked-down share you point File
History or any backup program at. Stopping a computer only stops sharing; its backups stay on the server.
The server's own backups are separate (Backups page).

## Automatic updates

`aouateos-autoupdate` keeps a machine current from GitHub. It is **off by default**.
`sudo aouateos-autoupdate channel stable` installs only releases signed with the AouateOS update
key (OpenSSL RSA signature) (pointer files in [AouateOS-Updates](https://github.com/Aouate3-Dev/AouateOS-Updates));
`channel main` follows every commit with no signature check, for test machines. A nightly timer
(about 03:40) runs the normal updater when the machine is online and on mains power, after
taking a restore point; it never restarts the machine. Stable also refuses older releases than
the one already installed. `aouateos-autoupdate status`, `check` and `now` show or force it.
The stable channel needs the public update key at `/etc/aouateos/update-key.pem`
(an RSA public key; it is included).

**Bring an older install up to date in one go** (panel fixes, update icon, touch kit and anything else added since it was installed; test machines only, it follows the unsigned `main` channel):

```
curl -fsSL https://raw.githubusercontent.com/Aouate3-Dev/AouateOS/main/scripts/upgrade-this-machine.sh | sudo bash
```

**Tablet buttons and sleep.** On a touchscreen machine with a battery, first boot switches on the
tablet power preset: the power button puts it to sleep, with battery-friendly settings
(`sudo aouateos-hw set tablet off` undoes it; `aouateos-hw set powerkey suspend|poweroff|ignore` changes just
the button). The XFCE panel gets a sound applet (volume keys work through it) and, on machines with a battery, a **Power options** button:
one click for the power profile (saver / balanced / performance), battery saver mode, sleep, screen off, lock and the
desktop's power settings (`aouateos-power-menu`). On a tablet, the first login also sets screen-off and sleep timers
for battery use (change them in the desktop's power settings). Extra hardware
buttons are handled by `aouateos-buttons`, started at login:

Easiest: open **Hardware buttons** from the menu (or type `aouateos-buttons` in a terminal). Each button has a
Learn button and a list of actions. The same from the command line:

```
aouateos-buttons learn menu      # press the "3 dots" button when asked; it then shows/hides the keyboard
aouateos-buttons learn p1        # press P1, then choose what it does:
aouateos-buttons set p1 screenshot        # or lock, sleep, keyboard, cmd:ANY COMMAND
aouateos-buttons list            # what every button does now
aouateos-buttons events          # show raw presses for 20 seconds (for bug reports)
```

It needs the `input` group (administrators get it at first boot; log out and in once). A button that
the kernel never reports (some vendor buttons need a driver) can't be learned.

**Power button tune (for fun, servers included).** `sudo aouateos-hw set powerkey tune` makes the power
button play a MIDI file on the motherboard's PC speaker instead of shutting down; `tune-poweroff`
plays it and then powers off (pressing again while it plays stops the tune, or powers off at once in
that mode). Put your file at `/rick/roll.mid` (the folder is created for you; administrators can write
to it). The speaker plays one note at a time, so the melody is the highest note at each moment and the
drum channel is skipped. Without the file a short built-in jingle plays. Try it with
`sudo aouateos-hw tune-test`. Needs a machine with a PC speaker (the `pcspkr` module); many newer
boards have none. `aouateos-hw set powerkey poweroff` turns it off again.

**Update notifier (panel icon).** On a desktop, administrators get a small icon in the panel
(`aouateos-update-tray`, started at login). About 90 seconds after login and every 30 minutes
(`INTERVAL_MIN` in `~/.config/aouateos/update-tray.conf`) it runs `aouateos-autoupdate check`.
When there is something new it asks (it also counts waiting Debian system updates, which the nightly job only installs when they are security fixes): **Install now**, **Later** or **Skip this version**.
Installing asks for your administrator password, shows the progress, takes the restore point
first like any update, and offers a restart at the end. Clicking the icon checks right away; the
right-click menu also changes the update channel. If the channel is off it asks once which one
to use. The icon is a classic tray icon: it shows on XFCE, Cinnamon and Plasma on X11. The
nightly timer still installs by itself when a channel is set; to be asked first instead, turn
it off with `sudo systemctl disable --now aouateos-autoupdate.timer`.

## Desktop Settings

On the XFCE desktop, **AouateOS Settings** (Applications menu, Settings) is the control
panel. Hardware (display, sound, keyboard, mouse and touchpad, power and battery,
Bluetooth, touch keyboard), network, and personal settings (appearance, wallpaper,
default and startup applications, accessibility) open the matching tool, and only the
tools that are installed are shown. **Users** (add, change password, make or remove
administrator, delete) and **Date and time** (time zone, automatic time) are built in.
**Server** opens the web panel pages for updates, backups, shares, disks, virtual machines
and services. User changes go through `aouateos-users` with an administrator password;
it only touches ordinary accounts and refuses to remove the last administrator or the
account you are using. KDE and Cinnamon keep their own system settings.

## Fingerprint reader

Validity fingerprint sensors (ThinkPad T460, T470 and similar, USB `138a:0090`/`0097`)
are not supported by Debian's stock `fprintd`. `sudo aouateos-tools install fingerprint`
builds the community python-validity driver and open-fprintd from source, downloads the
sensor firmware from Lenovo and starts the driver. It is experimental. Then
`aouateos-fingerprint enroll` (or Settings, Hardware, Fingerprint) scans a finger, and
`sudo aouateos-fingerprint pam on` uses it for `sudo` and login with the password as
fallback. `aouateos-fingerprint status` shows what is working; `reset --yes` factory-resets
the sensor if the driver reports a bad sensor state.

## Browsers

Desktop installs get Firefox and Google Chrome. Chrome isn't in Debian, so first boot (step `63-chrome`) downloads Google's package, which also adds Google's apt repo so Chrome updates with the system. Firefox stays the default browser. If the download fails the step retries next boot; to retry now: `sudo aouateos-firstboot`.

## Remote desktop (RDP)

Picked by default on desktop installs. Connect with Windows Remote Desktop
Connection or the Windows App (Mac, iPhone, Android) to `<server-ip>:3389`.
TLS only, LAN-only firewall preset, no root logins, and only members of the
`rdp-users` group (admins are added automatically). For access from outside
your home use a VPN; don't forward 3389 on your router.

## Remote screen (a KVM in the browser)

See and control this computer's own screen from the web panel: the login screen, the desktop, the mouse and
the keyboard, from any device with a browser. Turn it on under **Screen** in the panel, or in the
**Remote screen** settings window on the machine (or `sudo aouateos-screen on`), then press **Open the
screen**. It reconnects by itself when you log in or out, when the login screen restarts, and when the
tablet rotates. Machines without a desktop share their text console instead.

How it is kept safe:
- x11vnc shares the screen on a private Unix socket that only root can open. **No network port is ever
  opened**; if the installed x11vnc can't do that, the service refuses to start.
- The only way in is through the panel: you must be signed in (with two-step sign-in if you set it up) and
  confirm your password again, and every use is written to the audit log.
- It is **off by default**. While it is on, anyone who gets into the panel can take over the screen, so keep
  two-step sign-in on. Up to three people can watch at once.

Virtual machines already have their own console under Virtual machines.

## Drives and network ports (web panel)

**Disks** page: every drive and partition, with its size, model, serial and SMART health (a SAS card's drives show a SAS tag; *Health* shows the full report). *Mount…* puts a partition at `/mnt/<name>`, and *at every boot* adds a by-UUID entry with `nofail`, so a changed `/dev/sdX` letter or a missing drive never stops the server from starting. *Format…* erases a drive or partition and makes ext4, xfs or btrfs (a whole drive becomes one partition); the system disk and drives in use are refused. *Rescan for new drives* asks the SAS/SATA controllers to look for hot-plugged drives without a reboot. *Browse* opens a mounted drive in the **File manager**. The same actions are available as `sudo aouateos-disk mount|unmount|format|rescan|forget`.

**Drive health and sleep.** `smartd` watches every drive (SATA, SAS and NVMe) with a short self-test each Sunday and a long one every three months, and messages your phone when a drive has a problem. The Disks page adds early warnings that SMART's pass/fail misses (sectors waiting to be re-read, a SAS drive's grown-defect list, NVMe wear) and the temperature, reading sleeping drives without waking them. *Sleep…* lets an idle hard drive spin down after 10 minutes to 4 hours: SATA drives use their own timer; SAS drives are watched by a small service and stopped when idle (the next read wakes them, 10 to 20 seconds). It is off until you turn it on per drive, and the system disk is refused. Use *Sleep now (test)* first, then open a file from the drive. Command line: `aouateos-spindown status|set|clear|now|wake`.

**Network** page > *NIC teaming*: joins two or more wired ports into one connection under the `br0` bridge, so the server keeps its address and MAC (and VMs keep working). Modes: *failover* (works with any switch), *failover + load balancing*, and *LACP* (the switch must be set up for it). The team has to include the port you are connected through, and a change is undone automatically after 90 seconds unless you press *Keep it*. Command line: `sudo aouateos-net team create --try 90 active-backup eno1 eno2` / `team remove` / `team status`. Teaming needs systemd-networkd (the server default).

## Moving from another server (aouateos-migrate)

Replacing a server that already works (say, a Plex box on plain Debian)? `aouateos-migrate` carries
the important parts across, in two steps. The **Migration** window in the menu does both; the same
things work from the command line.

**1. On the old server** (plain Debian or Ubuntu is fine; it is one file and needs only Python 3):

```
curl -fsSL https://raw.githubusercontent.com/Aouate3-Dev/AouateOS/main/packaging/aouateos-base/usr/sbin/aouateos-migrate -o aouateos-migrate
sudo python3 aouateos-migrate export
```

It lists what it found and you tick what to carry (numbers toggle items, `a` all, `n` none). Save the
bundle on a drive that **survives the reinstall**: a USB stick or one of the data drives. It refuses
the drive the system lives on, a FAT drive (4 GB file limit) and a drive without enough free space.

| It carries | How |
| --- | --- |
| **Drive mounts (fstab)** | Every drive is recorded by ID (UUID, label, serial number). On the new install each entry is matched to its drive *now*, so a drive that was `sdb` and is now `sdc` still lands on the right folder, and `/dev/sdb1`-style lines are rewritten to UUIDs. Drives that are not attached are flagged, never guessed (twin drives of the same size are never told apart by size). Mounts are added with `nofail`, so a missing drive cannot stop the boot. |
| **IP address** | Address, gateway, DNS, and the real network card behind a bridge. Applied with a 2-minute automatic undo (`aouateos-net set --try`), so a wrong address cannot lock you out. It refuses to apply an address that still answers (the old server is still on). |
| **Plex** | The whole data folder (libraries, watch history, users, settings, your login) without its caches; Plex is stopped while it copies and started again. A *lean* copy also skips posters and thumbnails, which Plex rebuilds. On the new install the fresh Plex folder is moved aside, never deleted, and Plex is set to wait for its media drives (an unmounted library could make Plex discard its metadata). Data from a newer Plex than the installed one is refused. |
| **Accounts, SSH keys, settings** | Users with the same ids where possible, their groups and authorized keys, and each user's hidden settings folders (not documents, not browser profiles). |
| **Services** | Samba shares, NFS exports, Docker/Podman compose files, a Pi-hole Teleporter file, cron jobs, your own systemd units, and a list of installed programs you pick from (ones that need another repository are listed, not guessed). |
| **Name, time zone, language** | Host name, time zone, locale, and your own `/etc/hosts` lines. |
| **Reference copies** | sshd, firewall, apt sources, RAID/LVM/crypttab and more, saved to read. Nothing is applied from these. |

Secrets (account password hashes, SSH host keys, WireGuard keys, Wi-Fi passwords, mount credentials)
are **left out** unless you add `--secrets` (or tick the box). The Plex login token is inside the Plex
folder, so keep the bundle on a drive you trust.

**2. On the new install**, attach the drive and run `sudo aouateos-migrate import` (or open
Migration and press *Find saved settings*). It opens unmounted drives read-only to find the bundle,
checks every file against its checksum, shows what it will do, and only then applies it. Every file it
replaces is first copied to `/var/lib/aouateos/migrate-backup/`. `--dry-run` shows everything and
changes nothing. A drive it could not find can be chosen by hand in the window, or with
`--map /dev/sdd1=/dev/sdb1`.

**Same IP straight out of the box.** The bundle holds `install/aouateos-install.conf.snippet` with
`HOSTNAME`, `TIMEZONE`, `LOCALE` and `NET_ADDRESS` / `NET_GATEWAY` / `NET_DNS`. Paste those lines into
`aouateos-install.conf` (see *Unattended install*) and the installer itself uses that address, so the
machine is reachable on the old IP from its first boot. With the normal installer, type the same
address when it asks for the network. Otherwise the import step sets it afterwards.

A bundle is treated as data from a drive, not as trusted: it can only write to `/etc`, `/opt`, `/srv`,
`/home`, `/root`, `/usr/local` and the cron spool, and a changed or damaged bundle is refused.

## Support bundle

When something is wrong, **Logs → Support bundle…** in the panel (or the **Support bundle** menu entry, or
`sudo aouateos-support`) collects one `.tar.gz`: versions, disks and controllers, network and firewall state,
failed services, the AouateOS journal, this boot's warnings, first-boot and update logs, SMART summaries and
`aouateos-check`. Passwords, keys and tokens are never collected, lines that look like one are blanked anyway,
and it is plain text, so you can read it before you send it. The last five are kept in
`/var/lib/aouateos/support` (root only).

## Recovery mode

If a setting locked you out (a wrong IP address, a firewall change, a lost 2FA phone, a data drive that is
gone and stalls boot), use the **console**: at the boot menu choose **Advanced options → recovery mode** (or
sign in on the screen or serial port) and run `sudo aouateos-recovery`. It is a plain menu, not a web page,
because the web panel may be exactly what you cannot reach. It can set the LAN back to DHCP, turn the
internet-facing firewall preset off and reload the rules, restart the panel (clearing sign-in lockouts), turn
off 2FA for a user, set a password, list restore points and roll back (your data is kept), switch off
remembered data-drive mounts (commented out in `/etc/fstab`, the drives are not touched), re-run the first-boot
steps and make a support bundle. Each action is also a command, e.g. `sudo aouateos-recovery network`.
Nothing in it deletes files or formats a drive.

## The "Not secure" browser warning

The panel makes its own small certificate authority the first time it starts (or after this update), and
signs its HTTPS certificate with it. A plain self-signed certificate can never stop a browser warning, but a
certificate from a CA that the device trusts does. So: **Security** in the panel, **Download the
certificate**, and install it once on each device (steps are on that page). The warning is then gone.

The CA is fenced in: it can only vouch for this computer's own names (`hostname`, `hostname.local`,
`hostname.lan`, `localhost`) and private/Tailscale addresses, so even a stolen key couldn't be used
against you on real websites. The key is a root-only file in `/var/lib/aouateos/panel/ca-key.pem`.
When the computer gets a new address the certificate is re-issued automatically and nothing changes on
your devices; only renaming the computer needs the new file. Certificates from Let's Encrypt or web names
(Caddy) are separate and unaffected.

## Touchscreens

Picked automatically in the installer when a touchscreen is detected (or tick
**Touchscreen** in `aouateos-setup`). Tap, drag and scrolling work on every
desktop through libinput; the touch option adds:

- **On-screen keyboard**: Onboard on XFCE, Cinnamon and KDE (X11). It pops up
  when you tap a text field, with a floating button to open it by hand.
  Cinnamon's built-in keyboard and Plasma's Maliit keyboard (Wayland) are set
  up too. Uses the trixie-backports Onboard, which fixes Debian 13's build.
  It starts at every login and stays hidden until a text field is tapped;
  on XFCE a **keyboard button on the panel** (next to the clock) shows or hides
  it, and `aouateos-osk toggle|show|hide` does the same from a shell or a key.
- **Long press = right-click**: hold a finger or the pen of a pen-enabled screen still for 0.6 s and the touch
  becomes a right-click (X11 and Wayland, every desktop). A tap, a drag, a
  scroll or a two-finger gesture is unaffected; only the very start of a touch
  is held back until it is clear which one it is. Settings in
  `/etc/aouateos/longpress.conf` (`ENABLED`, `HOLD_MS`, `MOVE_PERCENT`); the
  service is `aouateos-longpress.service`. Holding a key on the on-screen
  keyboard also right-clicks it, so Onboard's own press-and-hold popups do not
  open (set `ENABLED=no` if you rely on them).
- **Login screen keyboard**: LightDM (accessibility menu), Slick greeter, and
  SDDM's Qt virtual keyboard on KDE.
- **Calibration**: "Touchscreen calibration" in the menu (or
  `aouateos-touch-calibrate`). Tap five crosshairs, check the result on a
  test screen, and keep it within 15 seconds or it reverts. Saved as a udev
  libinput calibration matrix, so it applies to X11, Wayland, the login
  screen and every user. With several monitors it also asks which one is the
  touchscreen and ties touch to it. `--reset` removes it, `--list` shows it.
  Calibrating needs an X11 session (on KDE pick "Plasma (X11)" once).
- Pen/tablet drivers (Wacom), rotation sensors, and finger scrolling in Firefox.

## Building the ISO on Windows (WSL 2)

Build inside **WSL 2**, in your Linux home folder (not `/mnt/c`):

```sh
# PowerShell, once:
wsl --install -d Debian          # Debian 13 builds directly; Ubuntu works with podman or docker
# In the Debian terminal:
sudo apt update && sudo apt install -y git make
git clone https://github.com/Aouate3-Dev/AouateOS.git ~/AouateOS && cd ~/AouateOS
make doctor FIX=1                # checks everything and installs what's missing
sudo make iso                    # 30 to 60 minutes; the ISO appears in build/
```

`make doctor` (`scripts/check-build-env.sh`) checks WSL 2 (not WSL 1), that the folder is on the Linux disk, line endings, free space (about 25 GB), memory (4 GB or more; raise it with `[wsl2] memory=8GB swap=8GB` in `C:\Users\<you>\.wslconfig`, then `wsl --shutdown`), the network, and the tools, and says how to fix each problem. `make iso` runs it first; `SKIP_PREFLIGHT=1` skips it. The ISO is then at `\\wsl$\Debian\home\<you>\AouateOS\build\` in Windows Explorer. Keep Windows awake while it builds.

## Testing the installer

`make iso` builds a hybrid ISO (boots from USB or DVD, UEFI or legacy BIOS)
that runs the Debian installer and installs AouateOS.

`make e2e` (headless) and `make e2e-desktop` (XFCE + Steam) do a full test in
QEMU with UEFI firmware and no human input:

1. boot the installer from the ISO and install to a blank 40 GB disk
   using `tests/preseed/<profile>.cfg`,
2. boot the installed system and wait for first boot to finish,
3. check over SSH: firewall, br0, unique host keys, fail2ban, Samba, the
   media share, libvirt, Plex on 32400, Pi-hole DNS and admin page, SSH
   hardening, `aouateos-check`, and (desktop) LightDM, Steam, auto-login and
   the Steam firewall preset.

GitHub Actions runs both profiles on every push after building the ISO, and
uploads the serial console and first-boot logs. Locally you need
`qemu-system-x86 qemu-utils ovmf xorriso sshpass` and KVM.

## Updates

The panel's **Updates** page lists what can be updated (security fixes are marked), installs it, and updates your Flatpak and container apps. A restore point is taken automatically before packages change, so a bad update can be rolled back from the Snapshots page. Under **Automatic updates** you choose what installs by itself every night: security updates only (the default), all updates, or none, and whether the machine restarts itself at a set time when an update needs it. From a shell: `aouateos-update status|set|apps`.

## Save and restore settings

On the **Backups** page, **Save settings** downloads one file that holds this server's settings: shares, firewall presets, backup, alert, UPS and VPN settings, installed-app definitions, 2FA, share links, Wi-Fi and WireGuard, and the keys for encrypted disks. Because that is secret, the file is encrypted with a passphrase you choose (AES-256); keep the passphrase, it can't be recovered. After a reinstall, **Restore settings** puts it all back (a restore point is taken first). It saves settings only: your files, Plex library, VMs and app data come from your backups, and Linux and Samba passwords are not included. From a shell: `aouateos-config export FILE` / `import FILE` (the passphrase is read from standard input).

## Graphical installer

The ISO's default boot entry starts a small graphical session with a Wi-Fi icon (bottom
panel) and the Calamares installer, so you can pick a network, partition (btrfs by default,
same snapshot layout), create your admin account and choose your desktop, extras and
toolkits with the mouse. It saves the same first-boot choices as the text installer, and
carries the Wi-Fi login you used over to first boot when there is no cable. **Install
AouateOS (text mode)** in the boot menu still works as a fallback, and `aouateos.nogui` on
the kernel command line skips the graphical session (then run
`sudo /usr/lib/aouateos/run-calamares` from the console).
Code: `packaging/aouateos-installer/` (settings, branding, and the job module
`usr/lib/aouateos/calamares/modules/aouateos/main.py`).

## Claude Desktop

`sudo aouateos-tools install claude` (or pick **Claude Desktop** in the installer or on the web
panel's Toolkits page) adds Anthropic's apt repository, checks its signing key against the
fingerprint Anthropic publishes, and installs the `claude-desktop` beta app (Chat, Cowork and
Claude Code; a paid Claude plan is needed). Cowork runs in a QEMU/KVM virtual machine, so the
login user is added to the `kvm` group: log out and back in once. Updates arrive with the normal
system updates. Computer Use and dictation are not in the Linux beta yet. It needs a desktop and an
amd64 or arm64 machine.

## Rugged tablets (Getac F110 and similar)

`sudo aouateos-tools install tablet` (also an installer choice; tick Touchscreen too for the on-screen keyboard and calibration).

- **LTE:** `aouateos-lte status` shows modem, SIM, signal and carrier. `aouateos-lte apn <carrier APN>` saves the connection (auto-connect), then `aouateos-lte up` / `down`. `aouateos-lte location` turns on the modem's GPS if it has one. A PIN-locked SIM: `mmcli -i 0 --pin=XXXX`.
- **RFID / NFC cards (window):** open **RFID / NFC cards** from the menu (or `aouateos-rfid gui`). *Read* shows the card type and number, and dumps a whole MIFARE Classic card (factory-default keys and keys you add; it never cracks keys) or an NFC tag with its link/text, and saves it to a file. *Write a tag* puts a link or text on NTAG/Ultralight tags. *Copy a card* copies the data onto another card of the same kind (the new card keeps its own number unless you tick the box, which only works on special writable-number cards). Works with the tablet's reader and USB readers that speak PC/SC; 13.56 MHz cards only. Use it on your own cards and tags.
- **RFID / smart cards (terminal):** `aouateos-rfid list`, `uid` (hold a card to the reader) and `watch` use PC/SC (pcscd, libccid, OpenSC, libnfc). A reader that types the card number like a keyboard needs no setup: click a field and tap the card.
- **Auto-rotate:** the screen and touch follow the tilt sensor on XFCE and Cinnamon (KDE does it by itself). `aouateos-autorotate lock` / `unlock` pins the orientation.
- **Gestures:** touchegg, where Debian provides it.

These helpers are tested against stub modems and readers, not on real hardware. Test on the live USB first: touch, rotation, Wi-Fi, suspend and resume, LTE and the reader.

## Car diagnostics

`sudo aouateos-tools install automotive` (also a choice in the installer, needs a desktop).

- **Any car:** `aouateos-obd` (or OBD2 Scanner in the menu) works with an ELM327 adapter over USB, Bluetooth or Wi-Fi: car info, trouble codes, emissions readiness, freeze frame, live data with CSV logging, and clearing codes (it asks first). Wi-Fi adapters: `aouateos-obd --port socket://192.168.0.10:35000 dtc`. Generic OBD2 only: engine and emissions.
- **CAN and UDS:** can-utils (SocketCAN), python-can, cantools and udsoncan in `/opt/aouateos/obd`, plus Wireshark.
- **BMW E-series (INPA, EDIABAS, NCS Expert):** `aouateos-bmw prefix` makes a 32-bit Wine box, you install your own BMW software into it with `aouateos-bmw run setup.exe`, and `aouateos-bmw com ttyUSB0` maps the K+DCAN cable to COM1. A udev rule sets the FTDI latency timer to 1 ms, which these tools need (`aouateos-bmw cable` shows it).
- **BMW F/G-series (E-Sys):** `aouateos-bmw esys /path/to/E-Sys.jar` runs it over an ENET cable (Java is installed).
- **ISTA+ and Toyota Techstream:** Windows only and fussy under Wine. Use a Windows VM (VMs page) and pass the cable's USB device through to it.

No BMW or Toyota software is included; you supply it. The Wine and VM routes are untested here, and coding a car can brick a module, so keep a battery charger on the car and back up the original coding first.

## Unattended install

Install with no questions: put your choices in a text file, `aouateos-install.conf`
(a documented template is `iso/aouateos-install.conf.example`). **The first setting,
`AUTOINSTALL=yes|no`, switches it on or off**; below it are the disk, host name, user,
password, desktop, extras, toolkits, kernel, branding code, Wi-Fi and what to do afterwards.

Two ways to use it:

1. **Built into the ISO** (starts by itself, 5 seconds after boot):

       scripts/make-unattended-iso.sh aouateos.iso aouateos-install.conf aouateos-auto.iso

   Needs `xorriso`. It checks the file first, so a typo shows up here, not at the machine.
2. **On a second USB stick or drive**: a stick written from the ISO is read-only, but the
   installer looks on every removable drive, so put `aouateos-install.conf` in the top folder
   of any FAT32 stick, plug it in as well (a hub helps on a one-port tablet), and choose
   "unattended install" in the boot menu. (Ventoy sticks also work: the file goes next to the ISO.)

Safety rules, because this erases a disk without asking:

- `ERASE_DISK=yes` is required, and `DISK=auto` only works when there is exactly one
  internal disk (USB sticks are never chosen). Otherwise name the disk, e.g. `/dev/nvme0n1`.
- Anything wrong or missing (bad value, no password, unknown toolkit...) makes the installer
  say so on the console and **ask its normal questions instead** of guessing.
- After an unattended install a marker is left on the machine's EFI partition, so a stick
  left in the port does not install again; the normal boot menu appears instead.
- **A named disk that already holds partitions must be confirmed by its serial number**: add
  `CONFIRM_SERIAL=<serial>` (`lsblk -o NAME,SERIAL`). Without it, or with a wrong one, the
  installer refuses and asks its normal questions; the message shows the serial it found.
  (`DISK=auto` is safe without it: it only works when there is exactly one internal disk.)
  Other internal disks that hold data are logged and never touched.
- The password is in the file, and anyone with the stick can read it. Use `PASSWORD_HASH`
  (made with `openssl passwd -6`) or `FORCE_PASSWORD_CHANGE=yes` so the user must pick a new
  one at first login. There is no disk encryption in this mode (use `aouateos-disk` later).
- The machine needs internet during the install (software is downloaded).

On a tablet with a touchscreen the live installer shows an on-screen keyboard at the bottom
(`aouateos.osk` on the kernel line forces it on, `aouateos.noosk` off).

## ISO builder wizard (and offline installs)

Instead of `make iso`, run the wizard:

    make wizard          # or: scripts/iso-wizard.sh

It checks the computer, asks what you want, and builds the finished ISO:

- **normal installer**, or **unattended** (all the install questions answered in advance:
  disk, host name, user and password, desktop, extras, toolkits, kernel, branding code, Wi-Fi...),
  optionally **starting by itself** at boot (see "Unattended install" above);
- **offline package set**: every Debian package your choices need is downloaded now and put on
  the ISO, so the install does not need the internet. Answers are saved in `build/wizard.conf`
  (the password only as a hash), so the next run starts from them.

`scripts/iso-wizard.sh --no-build` only writes the settings file; `--iso FILE` reuses an ISO
you already built. The pieces also work on their own: `scripts/make-offline-repo.sh` and
`scripts/make-unattended-iso.sh --offline build/offline-repo in.iso conf out.iso`.

How the offline install works: the packages sit on the ISO as a small apt repository. The
installer copies it to the new disk, first boot installs the desktop, extras and toolkits from it
(no network is awaited), then normal package sources are put back and the copy is deleted
(`aouateos-offline status|on|off`). Set `OFFLINE_INSTALL=yes` in the settings (the wizard asks)
when the machine has no network even during the install.

What offline cannot do: only **Debian** packages can be bundled. Things from outside Debian
(Google Chrome, Plex, Tailscale, VS Code, Sunshine, Claude Desktop, the XanMod kernel, Flathub
apps such as Spotify, the Home Assistant/Jellyfin/*arr containers...) are listed by the wizard
before it builds, and their first-boot steps are skipped, not failed; they run on a later boot
once a network is up. Build the package set on the same day as the ISO (the wizard does both in
one run), because the versions must match. Expect several GB (KDE with big toolkits: more), so
use a 16 GB or larger USB stick.

## Branding codes

A branding code re-skins the whole system with another name and look, without changing anything underneath
(`ID=aouateos`, package names and paths stay the same, so every tool keeps working). It is asked for once,
optionally, during install: in the graphical installer a small "Branding code" window appears before the
installer opens (Skip or leave it empty for the standard look), and the text installer asks the same question.
Preseed it with `aouateos/brandcode`. Or switch any time:

```
sudo aouateos-brand code <code>     # apply the brand a code unlocks
aouateos-brand list | status        # brands on this system / the one in use
sudo aouateos-brand reset           # back to the standard AouateOS look
```

A brand changes `/etc/os-release` (name), the console banner and login message, the boot menu (GRUB) and the
boot splash, the login screen (LightDM and SDDM), the wallpaper (XFCE, KDE, Cinnamon), the start-menu icon,
the About page and the web panel (name, accent color, logo), and re-skins the installer itself.

Included: `brenduhnet` (code `potato`): BrenduhNet OS, amber on near-black, the hexagon-and-bolt mark, "Own Your Hardware".
The list of codes holds only their SHA-256 (`usr/share/aouateos/brands/codes`), so the plain code is not in the
repository; this keeps casual snooping out, it is not a secret (a short code can be guessed).

Add a brand: copy `packaging/aouateos-branding/usr/share/aouateos/brands/aouateos/` to a new folder and edit
`brand.conf`; add its images, boot splash (`usr/share/plymouth/themes/<name>`), GRUB theme
(`boot/grub/themes/<name>`) and installer branding (`packaging/aouateos-installer/.../calamares/branding/<name>`);
add a line `<sha256 of the code>  <brand id>` to `codes`. `branding/make-brand-brenduhnet.py` shows how the
BrenduhNet images were generated from the AouateOS generator.

## Windows apps

`sudo aouateos-tools install windows` (or pick **Windows apps** in the installer or on the web
panel's Toolkits page) adds Wine with 32-bit support, Winetricks, DXVK and Bottles, so `.exe`
files open with a double-click. Steam games use Proton separately (choose Steam). It needs a desktop.

## Backups

`sudo aouateos-backup setup /mnt/backup` (or `user@host:/path`) sets up
daily Back In Time snapshots: browsable folders, hard-linked between
snapshots, also visible in the Back In Time GUI on desktop installs.
Cloud targets (`s3:...`, `b2:...`) use restic with encryption instead.
Failures send an alert if ntfy alerts are on (`sudo aouateos-notify --setup`).

## Offsite backups

**Backups → Choose where backups go** sets the destination without the
command line: a local or USB drive, another computer over SSH (Back In Time),
or encrypted offsite backups with restic to a server over SSH, Backblaze B2 or
S3-compatible storage. Offsite data is encrypted before it leaves; the
repository password is generated for you. **Show cloud password** displays it,
and you must keep a copy off this server, because without it the backup can't
be restored. CLI: `sudo aouateos-backup setup <target>`.

## UPS (battery backup)

Plug a USB UPS into the server, open **UPS** in the panel and press **Detect
and set up** (or `sudo aouateos-ups setup`). NUT watches the battery; when it
runs low the server shuts down cleanly, and you get an alert when the power
fails and when it returns. Needs the alert service (ntfy) turned on for
alerts. Only USB HID UPS models are auto-configured; for others edit
`/etc/nut/ups.conf`.

## Remote access (WireGuard)

**Remote access** in the panel (or `sudo aouateos-wg init <public address>`) turns
on a WireGuard server. Add a device, scan its QR code with the WireGuard app,
and your phone or laptop reaches your LAN and uses your Pi-hole for DNS from
anywhere. Forward UDP 51820 on your router to the server. Each device has its
own keys and can be removed at any time. Admin tools' Tailscale is separate:
run `sudo tailscale up` if you prefer it.

## Encrypted data disks

On **Disks**, a spare disk that isn't in use has an **Encrypt…** button (or
`sudo aouateos-disk encrypt /dev/sdb mydata`). It erases the disk, sets up
LUKS2 encryption with btrfs, mounts it at `/srv/mydata` and unlocks it by
itself at boot (the key is on the system disk, so this protects against
someone taking the drive, not the whole server). You get a recovery
passphrase once. It refuses the system disk, anything mounted, and RAID, LVM or
ZFS members; a disk with existing data needs an extra confirmation.

## History charts

The **History** page charts CPU, memory and network over the last hour, 6
hours, 24 hours or 7 days. The panel averages the readings to one point a
minute and saves them to `/var/lib/aouateos/metrics-history.json` every few
minutes, so a restart or reboot doesn't blank the charts (at most the last
few minutes are lost).

## Branding on KDE and Cinnamon

XFCE gets the AouateOS wallpaper from the start. On KDE Plasma and Cinnamon a
small login helper sets the same wallpaper the first time each user signs in
(after that it leaves your choice alone), and the login screens (SDDM and
Slick Greeter) use the AouateOS background.

## Settings (power and hardware)

The **Settings** page (or `sudo aouateos-hw`) controls what a laptop or desktop
does when nobody is at it. By default the machine **never sleeps**, ignores
the lid and runs services all the time. You can allow sleep, make the lid
suspend, change the power button, pick a power profile, switch Bluetooth and
printing on or off, and check for firmware updates (fwupd). It also shows
whether this is a laptop (with battery level) and whether Secure Boot is on.

**Laptop battery life.** On a laptop, turn on **Laptop mode** (`sudo aouateos-hw set laptop on`): it
allows sleep, suspends when the lid closes, switches to the power-saver profile on battery (and back to
your profile on the charger, through a udev rule), and turns on Wi-Fi power saving. Each part can also be
set on its own (`autoprofile`, `wifisave`). **Battery charge limit** (`sudo aouateos-hw set chargelimit 80`,
or `off`) stops charging below 100% on batteries whose kernel driver supports it; the Settings page only
shows it when the battery does. On the first login of an XFCE laptop the screen is set to dim and turn off
sooner on battery (changes you make later in Power Manager are kept). `laptop off` returns to the server
defaults.

## Software sources

The panel's **Software sources** page (or `aouateos-sources`) manages where packages come from without
editing files: turn Debian's `contrib`, `non-free` and `non-free-firmware` on or off, change the download
server (mirror; security updates always stay on security.debian.org), switch trixie-backports on or off
(nothing installs from it unless asked for by name), and turn the sources that toolkits added (Tailscale,
Visual Studio Code, Claude Desktop and so on) on or off. Every change keeps a copy of the old files in
`/var/backups/aouateos-sources` and is checked with `apt-get update`; if apt can't use the result, the old
files come back. A machine that still has the old one-line `/etc/apt/sources.list` gets a Convert button.
Adding a new third-party repository is deliberately not here: a repository can replace any package, so
only the toolkits you install add them.

## IP address on screen

`aouateos-ipoverlay` (or Settings > "IP address on screen") shows the computer's IP address
in the top right corner, just below the top bar. Off by default; the choice is remembered per user.
It is a small see-through label that stays on top and lets mouse clicks through.

## Dark mode

XFCE is dark by default on the first login. `aouateos-theme` (or **Settings, Personal, Dark or light mode**)
switches between dark and light for the current user: GTK 3 and 4 apps, Firefox and the window borders
(when the Greybird or Adwaita-dark themes are installed, which the desktop install does). The choice is kept
across logins, and the LightDM login screen uses a dark theme too. Qt apps follow the GTK theme only if a
platform theme is installed for them.

## BrenduhNet firmware

`sudo aouateos-tools install brenduhnet` adds to the Embedded toolkit (PlatformIO, ARM GCC, CMake, OpenOCD,
can-utils): ESP-IDF (release/v5.5 by default, `AOUATEOS_IDF_BRANCH` to change) in `/opt/esp-idf` with tools for
ESP32-S3, ESP32-P4 and ESP32-C6; run `aouateos-idf` for a shell with `idf.py`, or `aouateos-idf idf.py build`.
It also installs the SDL2 development libraries for LVGL's desktop simulator, python-can, gdb-multiarch and
udev rules so debug probes (J-Link, P&E, CMSIS-DAP, MCU-Link, Espressif USB-JTAG) work without root.
NXP's S32 Design Studio and S32K3 drivers need an NXP account, so they are not installed; the toolkit writes a
checklist with the download links to `/usr/share/doc/aouateos/BRENDUHNET-NXP.txt`.

Secure Boot and the NVIDIA driver don't mix: with Secure Boot on, the driver
module would not load, so the installer skips it and says so in the first-boot
log. Turn Secure Boot off in the firmware settings to use it.

## Wi-Fi

On a laptop, **Network → Wi-Fi** scans, joins and forgets networks (or run
`sudo aouateos-wifi console`). The installer (the text installer included)
asks for your Wi-Fi network name and password when the machine has a Wi-Fi card
and no cable is connected (it looks for the card itself, since a card has no
network interface until its firmware loads). First boot joins that network
automatically, before anything needs to download, then hands it to
NetworkManager. Leave the name empty to skip it; for an unattended install
preseed `aouateos/wifi-ssid` and `aouateos/wifi-pass`. If a machine ends up
with no network, the login screen says so, and `sudo aouateos-wifi console`
scans, asks, and connects even with no NetworkManager and no network yet. Wi-Fi can't be bridged, so on a Wi-Fi-only machine
there is no `br0` and virtual machines use the NAT network instead. Company
(802.1X) networks aren't supported.

## Dashboard checklist and health

New installs show a **Finish setting up** list (wizard, name, two-factor,
backups, alerts and a few optional extras) that ticks itself off. The **Needs
attention** card appears when something is wrong: a failed service, a disk
over 85% full, a failed or overdue backup, a restart waiting, a hot sensor or a
low battery. An hourly check sends a phone alert for a nearly full disk or an
overdue backup.

## Alerts

**Alerts** turns on phone notifications (ntfy), **email** and a **webhook**, sends a test, and lets you
mute whole kinds (backups, services, disks, power, system) for all of them at once.

- **Email** goes through any SMTP server you give it (`aouateos-mail`): STARTTLS or SSL, certificates always
  checked; unencrypted mail is accepted only to a server on your own network. The password is stored in
  `/etc/aouateos/mail.conf` (root only, mode 600), is sent to the tool on standard input, and is never shown
  again. Leaving the password empty when you change the settings keeps the saved one. Use an app password
  if your provider has them.
- **Webhook**: every alert is also POSTed as JSON `{host, title, message, priority, kind}` to an https address
  you choose (Home Assistant, n8n, Discord bridges). `sudo aouateos-notify --webhook URL` / `--webhook off`.

## Weekly security report

Every Sunday night (and on demand: **Security → Weekly security report → Run**, or `sudo aouateos-secreport run`)
the server audits itself with **Lynis** (a hardening score out of 100, warnings and suggestions) and **debsecan**
(installed packages that have a known vulnerability with a fix available). The result is on the Security page;
`sudo aouateos-secreport text` prints it. If there are warnings or packages to update, an alert goes to your phone,
email or webhook. It only reads the system and changes nothing; debsecan downloads Debian's public vulnerability
list, so it needs internet. Security updates themselves still install automatically every day.

## Tailscale

**Remote access** also has Tailscale: no router port to open. Press Connect,
open the sign-in link it prints, and install Tailscale on your devices. Devices
on your tailnet get the same access as your LAN (SSH, the panel). Tailscale
doesn't take over this server's DNS, so Pi-hole keeps working.

## Layout

```
distro.conf                 name/version/suite — single source of truth
packaging/build-debs.sh     packaging/<pkg>/ trees -> build/debs/*.deb
packaging/aouateos-base    firewall, br0 networking, first-boot runner, updates, branding
packaging/aouateos-nas     Samba, NFSv4, RAID/fs tools, avahi, wsdd2, media share
packaging/aouateos-virt    KVM/QEMU, libvirt, OVMF, swtpm, noVNC, host-bridge network
packaging/aouateos-containers  Podman + Docker-compatible socket, Quadlet
packaging/aouateos-apps    Plex + Pi-hole first-boot installs and firewall presets
packaging/aouateos         metapackage: everything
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
- LAN-only presets trust private IPv4 ranges and IPv6 ULA/link-local
  addresses. LAN devices that connect over global IPv6 addresses are treated
  as outside; they fall back to IPv4 after a short delay.
- fail2ban covers SSH only. RDP is protected by the LAN-only rule, a
  connection rate limit, TLS and the rdp-users group, but not by bans.
- NVIDIA with Secure Boot on: Debian signs the driver with a local key that
  you must enroll once (`sudo mokutil --import /var/lib/dkms/mok.pub`, then
  reboot and confirm in the blue MOK screen). Or turn Secure Boot off.
- Pi-hole settings that AouateOS passes in (upstream DNS, password,
  interface) are read-only in Pi-hole's web UI; change them with the setup
  wizard.

## Web panel

Open `https://<server-ip>/` (the panel uses a self-signed certificate, so the
browser warns once; accept it). Sign in with any account in the `sudo` or
`admins` group. Passwords are checked by the system itself (`unix_chkpwd`),
sessions are cookie + CSRF protected, and five wrong passwords lock an address
out for five minutes. The panel refuses to stop itself or the firewall.

Developing it: `cd panel && go test ./...`; it needs only the Go standard
library. Run locally with `go run . -listen 127.0.0.1:8443 -http "" -state /tmp/panel`.

## Network

`aouateos-net` is the one tool that knows whether systemd-networkd or
NetworkManager runs the LAN bridge, and the web panel's **Network** page and
`aouateos-setup` both use it.

```
sudo aouateos-net status
sudo aouateos-net set static 192.168.1.20/24 192.168.1.1 "1.1.1.1 9.9.9.9"
sudo aouateos-net set --try 90 dhcp     # undone automatically unless you run: aouateos-net confirm
sudo aouateos-net use networkmanager    # or: networkd (rolls back if br0 doesn't come up)
```

Changes from the panel are applied a few seconds later and undone after 90
seconds unless you press **Keep it**, so a wrong address can't lock you out.
Wi-Fi is handled by the desktop's network applet (NetworkManager installs).

## Snapshots and rollback

On a fresh install the system disk is btrfs. The system lives in an `@rootfs`
subvolume, while your data (`/home`, `/srv`, `/var/log`, VM disks, containers,
Plex) sits in subvolumes of its own. A **rollback** restores the system and
leaves your data alone.

- Panel: **Snapshots** page. CLI: `sudo aouateos-snapshot list | create | rollback ID | delete ID`.
- Taken automatically before package changes (at most one per 5 minutes), every
  Sunday, and once after first boot. Old automatic ones are pruned.
- Rolling back needs a reboot. The state you rolled back from is kept as its
  own snapshot, so a rollback can be undone.
- Existing ext4 installs have no snapshots; reinstall to get them.

## Virtual machines

The **Virtual machines** page creates KVM guests (Linux, or Windows 10/11 with
UEFI, Secure Boot and a TPM), keeps an install-disc library in `/srv/isos`
(download by https link or copy files in), and opens a VM's screen in a browser
tab. The console is a WebSocket tunnel that only signed-in panel users can use;
the VNC port itself listens on localhost only. VMs are ordinary libvirt
domains, so `virsh` and virt-manager still work on them.

**Manage** on each VM opens the Proxmox-style tools:

- **Live graphs**: CPU and memory for the last hour (sampled every 10 seconds).
- **CPU, memory, disk**: change vCPUs and RAM (takes effect at the next start) and grow
  the virtual disk (grow only, VM shut down; extend the partition inside the guest afterwards).
- **Snapshots**: take, revert and delete (`virsh snapshot-*`; they live inside the qcow2 disk).
- **Clone**: full copy with `virt-clone`, VM shut down, runs as a background job.
- **USB devices**: give a USB device to the VM or take it back (matched by vendor:product ID).
- **PCI devices**: pass a PCI card (GPU, NIC, controller) through. Needs VT-d / AMD-Vi in the
  BIOS and `intel_iommu=on` / `amd_iommu=on`; the card the host is using for its screen is
  never offered; the VM must be shut down.

**Containers** has **Logs** and **Shell** (a root shell inside the container, using
`podman exec`). Shell needs the web terminal switched on (Terminal page) and is audit-logged.

Not included: live migration between servers, since AouateOS is a single machine.

## Kernel and memory

AouateOS boots Debian's standard kernel. The **Kernel** page (or
`sudo aouateos-kernel set standard|rt|auto`) switches between it and the real-time
(PREEMPT_RT) kernel, installing it if needed. The standard kernel is faster for the desktop,
games, VMs and builds; real-time suits audio and machine-control work. The choice survives
kernel updates, and both stay in the boot menu. A third choice, **XanMod**, is a
performance-tuned kernel from the third-party XanMod apt repository (the matching
`linux-xanmod-x64v1..v4` build for your CPU is picked automatically; the signing key is
downloaded, checked to be XanMod's and its fingerprint printed). XanMod kernels aren't
signed for Secure Boot, so the tool refuses to switch while Secure Boot is on. To go back:
`sudo aouateos-kernel set standard` (and `sudo apt remove 'linux-xanmod-*'` to free the space).
The OBS virtual camera driver (v4l2loopback 0.15) doesn't compile on Linux 7.x, so it is skipped for
those kernels (`/etc/dkms/v4l2loopback.conf`); the virtual camera works on the Debian kernels.

Every install gets compressed swap in RAM (zram, zstd, half of RAM) with `vm.swappiness=100`
and `vm.page-cluster=0`, which keeps small-memory laptops responsive and spares the SSD.
Edit `/etc/default/zramswap` to change it (the line `# aouateos` marks the default).

**Performance tuning** (on by default; Kernel page or `sudo aouateos-perf on|off|status`) is
the CachyOS idea on Debian's kernel: BBR + fq networking, larger write-back buffers, lower
cache-pressure, per-drive I/O schedulers (NVMe none, SSD mq-deadline, hard disk BFQ), huge
pages on request only, no NMI watchdog, 15 s stop timeouts. CPU security mitigations are left on.
What Debian can't copy: CachyOS rebuilds the whole distribution for newer CPU instruction sets
(x86-64-v3) and ships custom schedulers; Debian packages target the baseline x86-64.

## Web names (HTTPS)

**Web names** in the panel (or `sudo aouateos-proxy enable`) installs Caddy and
puts the panel behind it. Then `sudo aouateos-proxy add plex 127.0.0.1:32400`
makes `https://plex.<hostname>.lan/` work. Pi-hole answers for the whole
`<hostname>.lan` domain, so devices that use this server for DNS find the names
without more setup. Certificates come from Caddy's private CA; download the root
certificate from the page and trust it on your own devices to remove browser
warnings. Turning it off puts the panel back on ports 80/443.

## Share links (outside access)

**Files** in the panel browses your Samba shares; **Share link** on any file or
folder makes a link people outside your network can open. Each link can expire
(1 hour to 1 year), have a password, and stop after N downloads. Folders download
as a .zip. You can withdraw a link at any time on **Share links**.

How it stays safe:

- The internet never reaches the admin panel. A separate listener on
  `127.0.0.1:8088` knows only `/s/<token>`; a Cloudflare Tunnel (outbound
  connection, no open ports, HTTPS by Cloudflare) forwards to it.
- Tokens are 192 random bits. Passwords are stored as PBKDF2 hashes. Wrong
  passwords and token guessing are rate limited per visitor.
- Links only reach the folder they were made for. Symlinks that leave it are
  refused and left out of zips.
- Set up under **Share links → Set up**: make a tunnel in Cloudflare Zero Trust
  (public hostname pointing to `http://localhost:8088`), paste its token and the
  address. Needs a free Cloudflare account and a domain on it.

## More apps: Ollama and torrents through a VPN

Install from **Apps** in the panel (or `sudo aouateos-app install <name>`).

- **Ollama** (`ollama`): runs language models locally; API on port 11434 for your
  LAN (it has no login, so don't forward it). AMD and Intel GPUs are passed
  through when present. With an NVIDIA GPU whose driver is running, install adds
  NVIDIA's container toolkit (downloaded from NVIDIA's package server) and
  gives Ollama the GPU; if the driver isn't running (for example Secure Boot is
  on) it says so and Ollama uses the CPU. If you add the driver later,
  remove and reinstall Ollama. Check with `podman exec ollama nvidia-smi`.
  Try it: `podman exec -it ollama ollama run llama3.2`.
- **Torrents through a VPN** (`vpn-torrent`): qBittorrent runs inside a Gluetun
  container's network, so its traffic can only leave through the VPN and stops
  completely if the VPN drops. Download an OpenVPN profile from your provider
  (PureVPN works; use its separate VPN username and password) and upload it when
  the panel asks. Web UI on port 8091, downloads go to `/srv/downloads`. Profiles
  that contain script or plugin lines are refused. Port forwarding on the VPN
  side is not configured.

The dashboard lists a link to each web interface that is running (Plex,
Pi-hole, Jellyfin, Home Assistant, Sonarr, Radarr, Prowlarr, qBittorrent,
Ollama).

Desktop installs with "everyday apps" also get Spotify and Bitwarden (from
Flathub) and OpenVPN support in the network applet.

## Two-factor sign-in

**Security** in the panel turns on authenticator-app codes (TOTP) for your panel
account: after your password you enter a 6-digit code. It shows a setup key (no
QR code yet) and eight one-time recovery codes. Lost your phone? On the server:
`sudo aouateos-2fa reset USER`. Codes can't be reused, and wrong codes count
toward the same lockout as wrong passwords.

## Toolkits and game streaming

`aouateos-tools list` shows the software bundles; `sudo aouateos-tools install <name>`
installs one. They can also be picked in the installer, in `aouateos-setup`, or on the
panel's Toolkits page: `pentest`, `wireless`, `webtest`, `recon`, `exploit`, `forensics`, `netmon`, `hardening`, `devtools`, `embedded`,
`adminutils`, `vscode`, `android-studio`, `emulation`, `gaming`, `dictation`, `trillian`, `discord`, `claude`, `brenduhnet`, `makers`, `fabrication` (3D printing, laser,
CNC desktop software), `repair` (electronics repair bench: OpenBoardView boardview viewer, KiCad,
LibrePCB, Gerbv, ngspice, PulseView/sigrok logic analyzers, USBTMC/VISA oscilloscope tools, flashrom,
programmers; board files come from you), `kicad-3d` (KiCad's 3D model library, about 1 GB, so it is a separate choice), `artcraft` (the open-source ArtCraft apps from github.com/storytold: PhotoCraft, VectorCraft, FilmCraft, LightCraft, PrintCraft, EffectCraft and DesignCraft, alternatives to Photoshop, Illustrator, Premiere, Lightroom, Acrobat, After Effects and InDesign; installed as AppImages from their latest GitHub releases and still early builds) `printserver` (OctoPrint and CNCjs) and `automotive` (car diagnostics, below). The hacking and
penetration-testing bundles are for systems and networks you own or are authorized to test.

For Steam streaming the first boot applies what SteamOS tunes: a high
`vm.max_map_count`, uinput access for remote controllers, GameMode, Gamescope, VA-API
encoders for AMD and Intel GPUs, an optional virtual monitor (so it works with no
screen attached) and an optional Sunshine host for Moonlight.

## Start menu (tiles)

XFCE desktops get a touch-friendly **Start**: every app as a big tile, instead of the small cascading menu.
The panel's Menu button and the Super key open it (tap Menu again, or press Esc, to close).

- **Home** shows your pinned apps and the ones you used lately; the buttons along the top filter by kind
  (Internet, Office, Media, Games, Development, Security, Settings, System, Tools) or show **All**.
- **Search**: type, or tap the keyboard button beside the search box; Enter starts the first match.
- **Pin / unpin**: touch and hold a tile (or right-click) for *Pin to Start*, *Unpin* and the app's own extra actions.
- One **Power** button at the bottom opens Sleep / Restart / Shut down / Log out (they are not on the menu itself, so a stray tap can never reach them).
- The gear opens **Start menu settings** (also in the menu): tile size, recent apps, and a switch back to the
  classic XFCE menu. `aouateos-start` runs it from a terminal.

It follows the screen density, so tiles are finger-sized on the tablet. It works on any desktop as an app
(`aouateos-start`), but only XFCE gets it on the panel automatically.

## Confinement (AppArmor)

AppArmor fences a service in, so that if it is ever hacked it can only reach what it needs. Samba (file
sharing) has an AouateOS profile that adds your share folders by itself. It **starts in log-only mode**:
nothing is refused, it only notes what it would refuse, so it can't break your sharing.

Open **Confinement (AppArmor)** from the app menu (or run `sudo aouateos-apparmor gui`): buttons for
*Log only*, *Enforce* and *Off*, and a list of what was logged or refused. The same from the terminal:

```
aouateos-apparmor status
sudo aouateos-apparmor denials          # what it logged: use Samba normally for a few days first
sudo aouateos-apparmor mode smbd enforce
sudo aouateos-apparmor mode smbd complain   # if something stops working, this undoes it
```

Extra rules of your own go in `/etc/apparmor.d/local/aouateos-smbd` and are kept. If Debian or you
already have a profile for Samba (`usr.sbin.smbd`), ours steps aside. `aouateos-check` reminds you
while the profile is still log-only.

## Login PIN

A 4 to 8 digit PIN instead of typing the whole password at the login screen and the lock screen:

Easiest: open **Login PIN** from the app menu (or run `aouateos-pin gui`): two boxes, a Set PIN button and a
Remove PIN button. From a terminal:

```
sudo aouateos-pin set          # choose it (asked twice)
aouateos-pin status
sudo aouateos-pin remove       # back to password only
```

After you set a PIN the login screen (and the lock screen) changes to a PIN pad with a 10-key pad, a
"Use password instead" button and, for people without a PIN, the normal password box. If the new screen ever fails to
start, the old one takes over by itself; `sudo aouateos-pin greeter off` (from a text console, Ctrl+Alt+F2)
goes back for good. You can also type the PIN in a normal password box (ssh and sudo excepted). It works only at the local login and lock screens (LightDM, so XFCE
and Cinnamon; also SDDM/KDE where present). ssh, sudo, the web panel and Samba still need the password.
The PIN is a salted scrypt hash readable only by root, checked by a small root service (a program running as
you cannot read it). Five wrong PINs lock the PIN for 15 minutes; the password keeps working.
Easy PINs (1111, 1234, 2580...) are refused unless you add `--allow-weak`.

Limits to know about: a PIN is short, so it protects against a passer-by, not against someone who takes the
disk out (turn on disk encryption for that). Unlocking with a PIN does not unlock the saved-password keyring
(browser passwords), which asks for the password once.

## Quiet boot menu

The GRUB boot menu stays hidden (no screen-mode switch, so no flicker or distortion before the logo). Press Esc
(or hold Shift on a BIOS machine) in the first 3 seconds to get the menu. Change it in
`/etc/default/grub.d/90-aouateos.cfg` (`GRUB_TIMEOUT_STYLE=menu` shows it again), then `sudo update-grub`.
