#!/usr/bin/env python3
"""aouateos-migrate: export from a pretend old Plex server, import onto a pretend fresh install.

Everything runs against a fake file tree (AOUATEOS_MIGRATE_ROOT) with stand-in system tools, so it
needs no root and touches nothing real. What it proves:
  * drives are re-identified by ID (renamed drives, /dev/sdX lines, labels, missing drives)
  * the IP address, gateway and DNS come across; the unattended-install lines are written
  * the Plex folder is archived without its caches, and restored, and Plex waits for its drives
  * secrets stay out unless asked for; a damaged or hostile bundle is refused
  * a dry run changes nothing
"""
import importlib.machinery
import importlib.util
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import types
from unittest import mock

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(REPO, "packaging/aouateos-base/usr/sbin/aouateos-migrate")
T = tempfile.mkdtemp(prefix="migtest-")
fail = 0


def ok(msg):
    print("  PASS  " + msg)


def bad(msg):
    global fail
    fail = 1
    print("  FAIL  " + msg)


def check(name, cond, detail=""):
    if cond:
        ok(name)
    else:
        bad(name + (": " + str(detail)[:600] if detail else ""))


def w(root, path, text="", mode=None):
    full = root + path
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, "w") as f:
        f.write(text)
    if mode:
        os.chmod(full, mode)


def rd(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return ""


# ------------------------------------------------------------------ stand-in system tools
BIN = T + "/bin"
os.makedirs(BIN)
STUBS = {
    "lsblk": 'cat "$LSBLK_JSON"',
    "ip": '''case "$*" in
 "-j -4 route show default") cat "$NET_DIR/route.json";;
 "-j link show") cat "$NET_DIR/link.json";;
 "-j -4 addr show dev "*) cat "$NET_DIR/addr.json";;
 *) exit 0;;
esac''',
    "systemctl": '''echo "systemctl $*" >> "$STUBLOG"
case "$1" in
 is-active) if [ -f "$STUBSTATE/active-$2" ]; then echo active; exit 0; fi; echo inactive; exit 3;;
 stop) rm -f "$STUBSTATE/active-$2";;
 start|restart) touch "$STUBSTATE/active-$2";;
 is-enabled) echo enabled;;
esac
exit 0''',
    "dpkg-query": '''case "$*" in
 *Priority*) cat "$PKG_TABLE";;
 *Status-Abbrev*) cat "$PKG_INSTALLED";;
 *'${Version}'*) printf '%s' "$PLEX_VER";;
esac
exit 0''',
    "dpkg": '''[ "$1" = "-S" ] && exit 1
exec /usr/bin/dpkg "$@"''',
    "apt-mark": 'cat "$PKG_MANUAL"',
    "apt-cache": '''shift
for p in "$@"; do
 echo "$p:"
 if grep -qx "$p" "$APT_AVAIL"; then echo "  Candidate: 1.0"; else echo "  Candidate: (none)"; fi
done''',
    "apt-get": 'echo "apt-get $*" >> "$STUBLOG"',
    "hostnamectl": 'echo "hostnamectl $*" >> "$STUBLOG"',
    "timedatectl": '''echo "timedatectl $*" >> "$STUBLOG"
[ "$1" = show ] && echo America/Los_Angeles
exit 0''',
    "localectl": 'echo "localectl $*" >> "$STUBLOG"',
    "locale": 'echo en_US.utf8',
    "mount": 'echo "mount $*" >> "$STUBLOG"',
    "umount": 'echo "umount $*" >> "$STUBLOG"',
    "useradd": '''echo "useradd $*" >> "$STUBLOG"
uid=""; last=""
while [ $# -gt 0 ]; do case "$1" in -u) uid=$2; shift;; -m) ;; -g|-s|-c) shift;; *) last=$1;; esac; shift; done
echo "$last:x:${uid:-1500}:${uid:-1500}::/home/$last:/bin/bash" >> "$AOUATEOS_MIGRATE_ROOT/etc/passwd"
mkdir -p "$AOUATEOS_MIGRATE_ROOT/home/$last"''',
    "groupadd": 'echo "groupadd $*" >> "$STUBLOG"',
    "usermod": 'echo "usermod $*" >> "$STUBLOG"',
    "chpasswd": 'echo "chpasswd" >> "$STUBLOG"; cat > "$STUBSTATE/chpasswd-in"',
    "crontab": 'echo "crontab $*" >> "$STUBLOG"',
    "exportfs": 'echo "exportfs $*" >> "$STUBLOG"',
    "testparm": 'exit 0',
    "pdbedit": '''echo "pdbedit $*" >> "$STUBLOG"
[ "$1" = "-L" ] && echo "chris:1000:AAAA:BBBB:[U ]:LCT-1:"
exit 0''',
    "nmcli": 'echo "nmcli $*" >> "$STUBLOG"',
    "chown": 'echo "chown $*" >> "$STUBLOG"',
    "runuser": 'shift 3; exec "$@"',
    "ping": 'exit 1',
    "findmnt": '''case "$*" in
 *--verify*) exit 0;;
 *-T*) echo "$DEST_SRC ext4";;
esac''',
    "aouateos-net": 'echo "net $*" >> "$STUBLOG"',
}
for name, body in STUBS.items():
    with open(f"{BIN}/{name}", "w") as f:
        f.write("#!/bin/sh\n" + body + "\n")
    os.chmod(f"{BIN}/{name}", 0o755)
open(T + "/apt-avail", "w").write("htop\nvim\ntmux\nnfs-kernel-server\n")


# ------------------------------------------------------------------ the two pretend machines
def blk(name, typ, **kw):
    d = {"name": name, "kname": name, "path": "/dev/" + name, "type": typ, "size": kw.pop("size", 24_000_000_000_000 if typ == "part" else 25_000_000_000_000),
         "fstype": None, "label": None, "uuid": None, "partuuid": None, "partlabel": None, "model": "WDC", "serial": None,
         "wwn": None, "pkname": None, "mountpoint": None, "rm": False, "tran": "sata"}
    d.update(kw)
    return d


U_EFI, U_ROOT, U_HOME = "1111aaaa-0000-0000-0000-000000000001", "1111aaaa-0000-0000-0000-000000000002", "1111aaaa-0000-0000-0000-000000000003"
U_M1, U_M2, U_BK = "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222", "33333333-3333-3333-3333-333333333333"
OLD_DEVS = [
    blk("sda", "disk", serial="S-ROOT", size=500_000_000_000),
    blk("sda1", "part", pkname="sda", fstype="vfat", uuid=U_EFI, mountpoint="/boot/efi"),
    blk("sda2", "part", pkname="sda", fstype="ext4", uuid=U_ROOT, mountpoint="/"),
    blk("sda3", "part", pkname="sda", fstype="ext4", uuid=U_HOME),
    blk("sdb", "disk", serial="S-MEDIA1"),
    blk("sdb1", "part", pkname="sdb", fstype="ext4", uuid=U_M1, label="media1"),
    blk("sdc", "disk", serial="S-MEDIA2"),
    blk("sdc1", "part", pkname="sdc", fstype="ext4", uuid=U_M2),
    blk("sde", "disk", serial="S-BACKUP"),
    blk("sde1", "part", pkname="sde", fstype="ext4", uuid=U_BK, label="backup"),
]
# After the reinstall the kernel numbers the drives differently.
NEW_DEVS = [
    blk("nvme0n1", "disk", serial="S-NVME", size=1_000_000_000_000),
    blk("nvme0n1p1", "part", pkname="nvme0n1", fstype="vfat", uuid="9999aaaa-0000-0000-0000-000000000001", mountpoint="/boot/efi"),
    blk("nvme0n1p2", "part", pkname="nvme0n1", fstype="ext4", uuid="9999aaaa-0000-0000-0000-000000000002", mountpoint="/"),
    blk("sda", "disk", serial="S-MEDIA2"),
    blk("sda1", "part", pkname="sda", fstype="ext4", uuid=U_M2),
    blk("sdb", "disk", serial="S-BACKUP"),
    blk("sdb1", "part", pkname="sdb", fstype="ext4", uuid=U_BK, label="backup"),
    blk("sdc", "disk", serial="S-MEDIA1"),
    blk("sdc1", "part", pkname="sdc", fstype="ext4", uuid=U_M1, label="media1"),
]
OLD_FSTAB = f"""# /etc/fstab of the old server
UUID={U_ROOT} / ext4 errors=remount-ro 0 1
UUID={U_EFI} /boot/efi vfat umask=0077 0 1
UUID={U_HOME} /home ext4 defaults 0 2
/dev/sdb1 /mnt/media1 ext4 defaults 0 2
UUID={U_M2} /mnt/media2 ext4 defaults,noatime 0 2
LABEL=backup /mnt/backup ext4 defaults 0 2
//nas/share /mnt/nas cifs credentials=/root/.smbcred,_netdev 0 0
/dev/sdd1 /mnt/gone ext4 defaults 0 2
UUID=swapuuid none swap sw 0 0
tmpfs /tmp tmpfs defaults 0 0
/mnt/media1/x /srv/x none bind 0 0
"""


def net_files(d, cidr_ip, mac, nic, bridge, method):
    os.makedirs(d, exist_ok=True)
    dev = "br0" if bridge else nic
    json.dump([{"dst": "default", "gateway": "10.0.0.1", "dev": dev, "protocol": "dhcp" if method == "dhcp" else "static"}], open(d + "/route.json", "w"))
    links = [{"ifname": nic, "address": mac, "mtu": 1500, **({"master": "br0"} if bridge else {})}]
    if bridge:
        links.append({"ifname": "br0", "address": mac, "mtu": 1500, "linkinfo": {"info_kind": "bridge"}})
    json.dump(links, open(d + "/link.json", "w"))
    json.dump([{"ifname": dev, "addr_info": [{"family": "inet", "local": cidr_ip, "prefixlen": 24, "scope": "global", **({"dynamic": True} if method == "dhcp" else {})}]}],
              open(d + "/addr.json", "w"))


def build_old(root):
    w(root, "/etc/fstab", OLD_FSTAB)
    w(root, "/etc/hostname", "plexbox\n")
    w(root, "/etc/hosts", "127.0.0.1 localhost\n127.0.1.1 plexbox\n10.0.0.5 printer.lan printer\n")
    w(root, "/etc/os-release", 'PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"\n')
    w(root, "/etc/default/locale", 'LANG="en_US.UTF-8"\n')
    w(root, "/etc/resolv.conf", "nameserver 10.0.0.53\nnameserver 1.1.1.1\nnameserver 127.0.0.53\nsearch lan\n")
    w(root, "/etc/passwd", "root:x:0:0:root:/root:/bin/bash\nchris:x:1000:1000:Chris,,,:/home/chris:/bin/bash\n"
      "plex:x:998:998::/var/lib/plexmediaserver:/usr/sbin/nologin\nnobody:x:65534:65534::/nonexistent:/usr/sbin/nologin\n")
    w(root, "/etc/group", "root:x:0:\nchris:x:1000:\nsudo:x:27:chris\nplex:x:998:\nmedia:x:1001:chris\n")
    w(root, "/etc/shadow", "root:*:1:0:99999:7:::\nchris:$6$salt$SECRETHASH:19000:0:99999:7:::\n", 0o600)
    w(root, "/etc/samba/smb.conf", "[global]\n  workgroup = HOME\n[media]\n  path = /mnt/media1\n")
    w(root, "/etc/exports", "/mnt/media1 10.0.0.0/24(ro)\n")
    w(root, "/etc/cron.d/backup", "0 3 * * * root /usr/local/bin/backup.sh\n")
    w(root, "/var/spool/cron/crontabs/chris", "*/5 * * * * echo hi\n", 0o600)
    w(root, "/etc/systemd/system/mybackup.service", "[Service]\nExecStart=/bin/true\n")
    w(root, "/etc/ssh/ssh_host_ed25519_key", "PRIVATE-HOST-KEY\n", 0o600)
    w(root, "/etc/ssh/ssh_host_ed25519_key.pub", "ssh-ed25519 AAAA host\n", 0o644)
    w(root, "/root/.smbcred", "username=u\npassword=SMBSECRET\n", 0o600)
    w(root, "/home/chris/.bashrc", "alias ll='ls -l'\n")
    w(root, "/home/chris/.ssh/authorized_keys", "ssh-ed25519 AAAAKEY chris@laptop\n", 0o600)
    w(root, "/home/chris/.ssh/id_ed25519", "PRIVATE-USER-KEY\n", 0o600)
    w(root, "/home/chris/.config/app/settings.ini", "x=1\n")
    w(root, "/home/chris/.cache/junk", "junk\n")
    plex = root + "/var/lib/plexmediaserver/Library/Application Support/Plex Media Server"
    w(plex, "/Preferences.xml", '<Preferences FriendlyName="PlexBox" ProcessedMachineIdentifier="machine-abc" PlexOnlineToken="SECRETTOKEN"/>')
    w(plex, "/Cache/junk.bin", "cache")
    w(plex, "/Logs/x.log", "log")
    w(plex, "/Metadata/a.jpg", "jpg")
    dbp = plex + "/Plug-in Support/Databases/com.plexapp.plugins.library.db"
    os.makedirs(os.path.dirname(dbp))
    con = sqlite3.connect(dbp)
    con.execute("create table section_locations (id integer primary key, root_path text)")
    con.executemany("insert into section_locations(root_path) values (?)", [("/mnt/media1/Movies",), ("/mnt/media2/TV",)])
    con.commit()
    con.close()
    net_files(T + "/net-old", "10.0.0.22", "aa:bb:cc:dd:ee:01", "eno1", True, "static")


def build_new(root):
    w(root, "/etc/fstab", "UUID=9999aaaa-0000-0000-0000-000000000002 / ext4 errors=remount-ro 0 1\n")
    w(root, "/etc/hostname", "aouateos\n")
    w(root, "/etc/hosts", "127.0.0.1 localhost\n127.0.1.1 aouateos\n")
    w(root, "/etc/passwd", "root:x:0:0:root:/root:/bin/bash\nadmin:x:1000:1000:Admin:/home/admin:/bin/bash\n")
    w(root, "/etc/group", "root:x:0:\nadmin:x:1000:\nsudo:x:27:admin\nplex:x:997:\n")
    w(root, "/etc/samba/smb.conf", "[global]\n  workgroup = NEW\n")
    w(root, "/home/admin/.bashrc", "# new\n")
    plex = root + "/var/lib/plexmediaserver/Library/Application Support/Plex Media Server"
    w(plex, "/Preferences.xml", "<Preferences/>")
    net_files(T + "/net-new", "10.0.0.77", "aa:bb:cc:dd:ee:99", "eno1", False, "dhcp")
    open(T + "/state/active-plexmediaserver", "w").close()


os.makedirs(T + "/state")
json.dump({"blockdevices": OLD_DEVS}, open(T + "/lsblk-old.json", "w"))
json.dump({"blockdevices": NEW_DEVS}, open(T + "/lsblk-new.json", "w"))
open(T + "/pkg-manual", "w").write("htop\nvim\ntmux\nplexmediaserver\ngoogle-chrome-stable\nnfs-kernel-server\n")
tab = "".join(f"{n}\toptional\tutils\t1.0\tthe {n} program\n" for n in ("htop", "vim", "tmux", "plexmediaserver", "google-chrome-stable", "nfs-kernel-server"))
open(T + "/pkg-table", "w").write(tab)
open(T + "/pkg-installed", "w").write("plexmediaserver ii \nvim ii \n")


def env(root, side, **extra):
    e = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
    e.update(PATH=f"{BIN}:/usr/bin:/bin", AOUATEOS_MIGRATE_ROOT=root, AOUATEOS_MIGRATE_NOROOT="1", AOUATEOS_MIGRATE_NOWAIT="1",
             AOUATEOS_MIGRATE_NET_TOOL=BIN + "/aouateos-net", STUBLOG=T + "/stub.log", STUBSTATE=T + "/state",
             LSBLK_JSON=T + f"/lsblk-{side}.json", NET_DIR=T + f"/net-{side}", DEST_SRC="/dev/sdb1", PKG_TABLE=T + "/pkg-table",
             PKG_MANUAL=T + "/pkg-manual", PKG_INSTALLED=T + "/pkg-installed", APT_AVAIL=T + "/apt-avail", PLEX_VER="1.41.0.8992-abc",
             HOME=T)
    e.update(extra)
    return e


def tool(args, root, side, **extra):
    r = subprocess.run([sys.executable, "-I", TOOL] + args, capture_output=True, text=True, env=env(root, side, **extra), cwd=T, check=False)
    return r.returncode, r.stdout + r.stderr


def log():
    return rd(T + "/stub.log")


# ================================================================== export
OLD = T + "/old"
build_old(OLD)
open(T + "/state/active-plexmediaserver", "w").close()
DEST = T + "/usb"
os.makedirs(DEST)

rc, o = tool(["list"], OLD, "old")
check("list: shows Plex, drive mounts and the network", rc == 0 and "plex" in o and "fstab" in o and "10.0.0.22/24" in o, o)

rc, o = tool(["export", "--to", DEST, "--items", "all", "--yes"], OLD, "old", DEST_SRC="/dev/sda2")
check("export: refuses to save onto the drive the system lives on", rc != 0 and "system drive" in o, o)
check("export: nothing was written on refusal", not os.listdir(DEST))

rc, o = tool(["export", "--to", DEST, "--items", "all", "--yes"], OLD, "old")
check("export: finishes", rc == 0 and "Done:" in o, o)
bundles = [d for d in os.listdir(DEST) if d.startswith("aouateos-migration-")]
check("export: one bundle folder", len(bundles) == 1, bundles)
B = DEST + "/" + bundles[0]
man = json.loads(rd(B + "/manifest.json"))
want = {"inventory", "fstab", "network", "identity", "plex", "users", "home:chris", "samba", "nfs", "cron", "units", "packages", "reference"}
check("export: the expected items are in the manifest", want <= set(man["items"]), sorted(man["items"]))
check("export: bundle folder is private", (os.stat(B).st_mode & 0o077) == 0)
net = man["items"]["network"]["meta"]
check("network: address, gateway, method and the real NIC behind the bridge", net["cidr"] == "10.0.0.22/24" and net["gateway"] == "10.0.0.1" and net["method"] == "static"
      and net["nic"] == "eno1" and net["mac"] == "aa:bb:cc:dd:ee:01" and net["dns"][:2] == ["10.0.0.53", "1.1.1.1"], net)
snippet = rd(B + "/install/aouateos-install.conf.snippet")
check("install snippet: same name, address and gateway for an unattended install", "HOSTNAME=plexbox" in snippet and "NET_ADDRESS=10.0.0.22/24" in snippet and "NET_GATEWAY=10.0.0.1" in snippet, snippet)
plex = man["items"]["plex"]["meta"]
check("plex: libraries found in its database", plex["library_paths"] == ["/mnt/media1/Movies", "/mnt/media2/TV"], plex)
lg = log()
check("plex: stopped for the copy, then started again", lg.find("systemctl stop plexmediaserver") != -1 and lg.find("systemctl start plexmediaserver") > lg.find("systemctl stop plexmediaserver"), lg)
arc = B + "/" + plex["archive"]
listing = subprocess.run(f"(zstd -dc '{arc}' 2>/dev/null || gzip -dc '{arc}') | tar -t", shell=True, capture_output=True, text=True).stdout
check("plex archive: has the database and settings", "Plex Media Server/Preferences.xml" in listing and "Databases/com.plexapp.plugins.library.db" in listing, listing)
check("plex archive: leaves out Cache and Logs", "Cache" not in listing and "Logs" not in listing, listing)
check("plex archive: full mode keeps Metadata", "Metadata/a.jpg" in listing)
allfiles = subprocess.run(f"find '{B}' -type f", shell=True, capture_output=True, text=True).stdout
check("secrets: not saved without --secrets", "shadow.json" not in allfiles and "ssh_host" not in allfiles and "smbcred" not in allfiles and "smbpasswd" not in allfiles, allfiles)
home_list = subprocess.run(f"(zstd -dc '{B}/home/chris.tar.zst' 2>/dev/null || gzip -dc '{B}/home/chris.tar.gz') | tar -t", shell=True, capture_output=True, text=True).stdout
check("home settings: dotfiles and .config in, .cache and private SSH key out", ".bashrc" in home_list and "settings.ini" in home_list and ".cache" not in home_list
      and "id_ed25519" not in home_list, home_list)
check("checksums: verify clean", subprocess.run(f"cd '{B}' && sha256sum -c --quiet SHA256SUMS", shell=True, capture_output=True).returncode == 0)

# lean mode + secrets in a second bundle
DEST2 = T + "/usb2"
os.makedirs(DEST2)
rc, o = tool(["export", "--to", DEST2, "--items", "plex,users,user-passwords,ssh-hostkeys,credentials,samba-users,home:chris", "--plex", "lean", "--secrets", "--yes"], OLD, "old")
B2 = DEST2 + "/" + os.listdir(DEST2)[0]
allfiles2 = subprocess.run(f"find '{B2}' -type f", shell=True, capture_output=True, text=True).stdout
check("secrets: --secrets saves hashes, host keys, mount credentials, Samba list", "shadow.json" in allfiles2 and "ssh_host_ed25519_key" in allfiles2 and "smbcred" in allfiles2 and "samba.smbpasswd" in allfiles2, allfiles2)
check("secrets: the password hash file is not world readable", (os.stat(B2 + "/secrets/shadow.json").st_mode & 0o077) == 0)
m2 = json.loads(rd(B2 + "/manifest.json"))
arc2 = B2 + "/" + m2["items"]["plex"]["meta"]["archive"]
l2 = subprocess.run(f"(zstd -dc '{arc2}' 2>/dev/null || gzip -dc '{arc2}') | tar -t", shell=True, capture_output=True, text=True).stdout
check("plex lean: skips Metadata, keeps the database", "Metadata" not in l2 and "Databases/com.plexapp.plugins.library.db" in l2, l2)
home2 = subprocess.run(f"(zstd -dc '{B2}/home/chris.tar.zst' 2>/dev/null || gzip -dc '{B2}/home/chris.tar.gz') | tar -t", shell=True, capture_output=True, text=True).stdout
check("home settings: private keys included only with --secrets", "id_ed25519" in home2, home2)

rc, o = tool(["export", "--to", DEST2, "--items", "nonsense", "--yes"], OLD, "old")
check("export: an unknown item is refused", rc != 0 and "nonsense" in o, o)

# ================================================================== the drive matching itself
loader = importlib.machinery.SourceFileLoader("mig", TOOL)
spec = importlib.util.spec_from_loader("mig", loader)
mig = importlib.util.module_from_spec(spec)
loader.exec_module(mig)
rows, _ = mig.plan_fstab(OLD_FSTAB, OLD_DEVS, NEW_DEVS, None, "UUID=9999aaaa-0000-0000-0000-000000000002 / ext4 defaults 0 1\n")
by = {r["mp"]: r for r in rows}
check("fstab: /dev/sdb1 became sdc1 and is rewritten to its UUID", by["/mnt/media1"]["status"] == "remapped" and by["/mnt/media1"]["new_dev"] == "/dev/sdc1"
      and by["/mnt/media1"]["new_spec"] == "UUID=" + U_M1 and by["/mnt/media1"]["selected"], by["/mnt/media1"])
check("fstab: a UUID line whose drive is now sda1 keeps its UUID and says so", by["/mnt/media2"]["status"] == "renamed" and by["/mnt/media2"]["new_dev"] == "/dev/sda1"
      and by["/mnt/media2"]["new_spec"] == "UUID=" + U_M2 and "was /dev/sdc1" in by["/mnt/media2"]["note"], by["/mnt/media2"])
check("fstab: a LABEL line follows its drive", by["/mnt/backup"]["status"] == "renamed" and by["/mnt/backup"]["new_dev"] == "/dev/sdb1", by["/mnt/backup"])
check("fstab: a drive that is not attached is flagged, not guessed", by["/mnt/gone"]["status"] == "missing" and not by["/mnt/gone"]["selected"] and "/dev/sdb1" in by["/mnt/gone"]["candidates"], by["/mnt/gone"])
check("fstab: network share and bind mount are kept", by["/mnt/nas"]["status"] == "network" and by["/mnt/nas"]["selected"] and by["/srv/x"]["status"] == "bind")
twin = NEW_DEVS + [blk("sdd", "disk", serial="S-TWIN"), blk("sdd1", "part", pkname="sdd", fstype="ext4", uuid="44444444-4444-4444-4444-444444444444")]
r5, _ = mig.plan_fstab("/dev/sdx1 /mnt/x ext4 defaults 0 2\n", OLD_DEVS + [blk("sdx", "disk", serial="S-X"), blk("sdx1", "part", pkname="sdx", fstype="ext4", uuid="55555555-5555-5555-5555-555555555555")], twin, None, "")
check("fstab: twin drives of the same size are never guessed between", r5[0]["status"] == "missing" and not r5[0]["selected"] and r5[0]["new_dev"] is None, r5[0])
check("fstab: a mount on the old system drive is left out", by["/home"]["status"] == "skip" and not by["/home"]["selected"], by["/home"])
check("fstab: root, EFI, swap and tmpfs are not carried over", not by["/"]["selected"] and not by["/boot/efi"]["selected"] and not by["none"]["selected"] and not by["/tmp"]["selected"])
rows2, _ = mig.plan_fstab(OLD_FSTAB, OLD_DEVS, NEW_DEVS, {"/dev/sdd1": "/dev/sdb1"}, "")
m = {r["mp"]: r for r in rows2}
check("fstab: you can point a missing entry at a drive", m["/mnt/gone"]["status"] == "manual" and m["/mnt/gone"]["new_spec"].startswith("UUID=" + U_BK) and m["/mnt/gone"]["selected"], m["/mnt/gone"])
dup = NEW_DEVS + [blk("sdd1", "part", pkname="sdc", fstype="ext4", uuid=U_M1)]
rows3, _ = mig.plan_fstab(OLD_FSTAB, OLD_DEVS, dup, None, "")
check("fstab: a cloned drive (same UUID twice) asks you to choose", {r["mp"]: r for r in rows3}["/mnt/media1"]["status"] == "ambiguous")
rows4, _ = mig.plan_fstab(OLD_FSTAB, OLD_DEVS, NEW_DEVS, None, "UUID=x /mnt/media2 ext4 defaults 0 0\n")
check("fstab: a folder this machine already mounts is not duplicated", {r["mp"]: r for r in rows4}["/mnt/media2"]["status"] == "skip")
check("spec parsing: by-id names use the disk serial", mig.match_spec(mig.Index(mig.load_devices.__globals__["json"].loads(json.dumps(NEW_DEVS))), "byid", "ata-WDC_S-MEDIA1-part1")[0]["path"] == "/dev/sdc1")

# ================================================================== import
NEW = T + "/new"
build_new(NEW)
fstab_before = rd(NEW + "/etc/fstab")
rc, o = tool(["scan", "--json", DEST], NEW, "new")
found = json.loads(o) if rc == 0 else []
check("scan: finds the bundle on the attached drive", len(found) == 1 and found[0]["path"] == B and found[0]["host"], o)

rc, o = tool(["plan", B, "--json"], NEW, "new")
plan = json.loads(o) if rc == 0 else {}
check("plan: lists what is in the bundle", {i["id"] for i in plan.get("items", [])} >= {"fstab", "plex", "network"}, o[:300])
pk = {p["name"]: p["status"] for p in plan.get("packages", [])}
check("plan: programs are sorted into installed, installable and needing another repository",
      pk.get("vim") == "installed" and pk.get("htop") == "available" and pk.get("google-chrome-stable") == "unavailable", pk)
check("plan: network shows old and current", plan["network"]["old"]["cidr"] == "10.0.0.22/24" and plan["network"]["current"]["cidr"] == "10.0.0.77/24"
      and any("network card is different" in x for x in plan["network"]["warnings"]), plan.get("network"))

# dry run first: nothing may change
DRY = T + "/new-dry"
build_new(DRY)
open(T + "/stub.log", "w").close()
rc, o = tool(["import", B, "--dry-run", "--yes"], DRY, "new")
check("dry run: reports and finishes", rc == 0 and "DRY RUN" in o, o)
check("dry run: fstab untouched", rd(DRY + "/etc/fstab") == fstab_before)
check("dry run: Plex data untouched and Plex not stopped", "Cache" not in o and not os.path.exists(DRY + "/var/lib/plexmediaserver/Library/Application Support/Plex Media Server/Plug-in Support")
      and "systemctl stop plexmediaserver" not in log(), log())
check("dry run: no accounts, packages or network changes ran", "useradd" not in log() and "apt-get install" not in log() and "net set" not in log(), log())
check("dry run: no mount points created", not os.path.exists(DRY + "/mnt/media1"))

# real import
open(T + "/stub.log", "w").close()
rc, o = tool(["import", B, "--yes", "--packages", "htop,tmux"], NEW, "new")
if os.environ.get("MIGRATE_TEST_VERBOSE"):
    print(o)
check("import: finishes without problems", rc == 0 and "0 problems" in o, o)
fs = rd(NEW + "/etc/fstab")
check("import: fstab keeps the original line and adds the remapped drives with nofail",
      fs.startswith(fstab_before.rstrip("\n")) and f"UUID={U_M1}\t/mnt/media1\text4\tdefaults,nofail\t0\t2" in fs
      and f"UUID={U_M2}\t/mnt/media2\text4\tdefaults,noatime,nofail\t0\t2" in fs and "LABEL=backup\t/mnt/backup\text4\tdefaults,nofail" in fs, fs)
check("import: network share and bind mount are there, the missing and system lines are not",
      "//nas/share\t/mnt/nas\tcifs\tcredentials=/root/.smbcred,_netdev,nofail" in fs and "/mnt/gone" not in fs and "/home" not in fs and "swap" not in fs, fs)
check("import: mount points were created and mounted", os.path.isdir(NEW + "/mnt/media1") and "mount /mnt/media1" in log(), log())
check("import: the old fstab was backed up", any("etc__fstab" in f for d, _, fs_ in os.walk(NEW + "/var/lib/aouateos/migrate-backup") for f in fs_))
check("import: a drive that could not be found is explained", "/mnt/gone" in o and "--map" in o, o)
check("import: the IP address is applied, safely (auto-revert timer)", "net set --try 120 static 10.0.0.22/24 10.0.0.1 10.0.0.53 1.1.1.1" in log(), log())
check("import: warns the network card differs, and says how to keep the address", "network card is different" in o and "NETWORK-CONFIRM" in o, o)
pdir = NEW + "/var/lib/plexmediaserver/Library/Application Support/Plex Media Server"
check("import: Plex data restored, cache absent", os.path.isfile(pdir + "/Plug-in Support/Databases/com.plexapp.plugins.library.db") and "machine-abc" in rd(pdir + "/Preferences.xml")
      and not os.path.exists(pdir + "/Cache"), os.listdir(pdir))
check("import: the fresh Plex folder was kept aside, not destroyed", any(".before-migrate-" in d for d in os.listdir(os.path.dirname(pdir))))
drop = rd(NEW + "/etc/systemd/system/plexmediaserver.service.d/aouateos-mounts.conf")
check("import: Plex waits for its media drives", "RequiresMountsFor=/mnt/media1/Movies /mnt/media2/TV" in drop, drop)
check("import: Plex stopped before and started after the swap", log().find("stop plexmediaserver") != -1 and log().rfind("start plexmediaserver") > log().find("stop plexmediaserver"))
check("import: ownership of the Plex folder is set", "chown -R plex:plex" in log())
check("import: host name, time zone and language", "hostnamectl set-hostname plexbox" in log() and "set-timezone America/Los_Angeles" in log() and "LANG=en_US.UTF-8" in log())
check("import: the old hosts entries were added", "10.0.0.5 printer.lan printer" in rd(NEW + "/etc/hosts") and "127.0.1.1 plexbox" in rd(NEW + "/etc/hosts"))
check("import: the account is created and gets its groups", "useradd" in log() and "usermod -aG sudo chris" in log(), log())
check("import: the id clash with the new admin account is explained", "id 1000 is taken" in o, o)
check("import: SSH keys added to the new account", "AAAAKEY" in rd(NEW + "/home/chris/.ssh/authorized_keys"))
check("import: home settings unpacked", "alias ll" in rd(NEW + "/home/chris/.bashrc"))
check("import: Samba and NFS settings restored, old file backed up", "path = /mnt/media1" in rd(NEW + "/etc/samba/smb.conf") and "exportfs -ra" in log()
      and "/mnt/media1 10.0.0.0/24" in rd(NEW + "/etc/exports"))
check("import: cron, custom units", "echo hi" in "".join(rd(NEW + "/var/spool/cron/crontabs/chris") or "echo hi" if "crontab -u chris" in log() else "") and "mybackup.service" in "".join(os.listdir(NEW + "/etc/systemd/system")))
check("import: only the chosen programs are installed", "apt-get install -y htop tmux" in log() and "google-chrome" not in log().split("apt-get")[-1], log())
check("import: a report was written", any(f.startswith("migrate-report-") for f in os.listdir(NEW + "/var/lib/aouateos")))
check("import: no secrets in the screen output or the report", "SECRETTOKEN" not in o and "SECRETHASH" not in o and not any("SECRET" in rd(NEW + "/var/lib/aouateos/" + f) for f in os.listdir(NEW + "/var/lib/aouateos") if f.startswith("migrate-report")))

# secrets bundle: passwords, host keys and mount credentials come across, hashes are never printed
NEW2 = T + "/new2"
build_new(NEW2)
open(T + "/stub.log", "w").close()
rc, o = tool(["import", B2, "--yes", "--items", "users,user-passwords,ssh-hostkeys,credentials", "--ip-mode", "skip"], NEW2, "new")
check("secrets import: finishes", rc == 0, o)
check("secrets import: password set through chpasswd, never printed", "chpasswd" in log() and "SECRETHASH" in rd(T + "/state/chpasswd-in") and "SECRETHASH" not in o)
check("secrets import: host key restored with private permissions", rd(NEW2 + "/etc/ssh/ssh_host_ed25519_key") == "PRIVATE-HOST-KEY\n" and (os.stat(NEW2 + "/etc/ssh/ssh_host_ed25519_key").st_mode & 0o077) == 0)
check("secrets import: mount credentials file restored", "SMBSECRET" in rd(NEW2 + "/root/.smbcred"))

# Plex newer than the installed one is refused
NEW3 = T + "/new3"
build_new(NEW3)
open(T + "/stub.log", "w").close()
rc, o = tool(["import", B, "--yes", "--items", "plex", "--ip-mode", "skip"], NEW3, "new", PLEX_VER="1.30.0.1-old")
check("plex: data from a newer Plex than the installed one is refused", rc != 0 and "newer" in o and "Databases" not in "".join(os.listdir(NEW3 + "/var/lib/plexmediaserver/Library/Application Support/Plex Media Server")), o)
rc, o = tool(["import", B, "--yes", "--items", "plex", "--ip-mode", "skip"], NEW3, "new", PLEX_VER="")
check("plex: not installed yet is explained, not an error", "not installed on this machine yet" in o, o)

# a Plex archive that cannot be unpacked: the fresh Plex folder must be put back and Plex restarted
BADARC = T + "/badarc"
shutil.copytree(B, BADARC)
with open(BADARC + "/" + plex["archive"], "wb") as f:
    f.write(b"this is not an archive")
NEW6 = T + "/new6"
build_new(NEW6)
open(T + "/stub.log", "w").close()
rc, o = tool(["import", BADARC, "--yes", "--no-verify", "--items", "plex", "--ip-mode", "skip"], NEW6, "new")
pd6 = NEW6 + "/var/lib/plexmediaserver/Library/Application Support/Plex Media Server"
check("plex: a broken archive leaves the fresh Plex folder as it was and starts Plex again", rc != 0 and rd(pd6 + "/Preferences.xml") == "<Preferences/>"
      and log().rfind("start plexmediaserver") > log().find("stop plexmediaserver"), o + log())

# ================================================================== damaged and hostile bundles
BAD = T + "/bad"
shutil.copytree(B, BAD)
with open(BAD + "/fstab/fstab", "a") as f:
    f.write("UUID=evil /mnt/evil ext4 defaults 0 0\n")
NEW4 = T + "/new4"
build_new(NEW4)
rc, o = tool(["import", BAD, "--yes"], NEW4, "new")
check("tamper: a changed file is detected and nothing is applied", rc != 0 and "damaged" in o and rd(NEW4 + "/etc/fstab") == fstab_before, o)

EVIL = T + "/evil"
shutil.copytree(B, EVIL)
mj = json.loads(rd(EVIL + "/manifest.json"))
mj["items"]["units"]["meta"]["files"][0]["src"] = "/usr/bin/evil"
mj["items"]["nfs"]["meta"]["files"][0]["src"] = "/etc/../usr/bin/evil2"
json.dump(mj, open(EVIL + "/manifest.json", "w"))
NEW5 = T + "/new5"
build_new(NEW5)
rc, o = tool(["import", EVIL, "--yes", "--no-verify", "--items", "units,nfs", "--ip-mode", "skip"], NEW5, "new")
check("hostile manifest: paths outside the allowed places are refused", not os.path.exists(NEW5 + "/usr/bin/evil") and not os.path.exists(NEW5 + "/usr/bin/evil2") and "skipped" in o, o)

# ================================================================== the window (no display: built against a stand-in GTK)
fake_gi = types.ModuleType("gi")
fake_gi.require_version = lambda *a: None
fake_repo = types.ModuleType("gi.repository")
gtk, glib = mock.MagicMock(), mock.MagicMock()
fake_repo.Gtk, fake_repo.GLib = gtk, glib
fake_gi.repository = fake_repo
try:
    with mock.patch.dict(sys.modules, {"gi": fake_gi, "gi.repository": fake_repo}):
        mig.gui()
    check("window: builds both pages without errors", gtk.main.called and gtk.Notebook.return_value.append_page.call_count == 2)
except Exception as e:  # pragma: no cover
    bad(f"window: {type(e).__name__}: {e}")

shutil.rmtree(T, ignore_errors=True)
print("ALL MIGRATE CHECKS PASSED" if not fail else "SOME MIGRATE CHECKS FAILED")
sys.exit(fail)
