# AouateOS: AppArmor profile for the Samba file server (smbd).
# Installed by "aouateos-apparmor sync smbd"; @FLAGS@ is filled in from the chosen mode
# (complain = only log what would be refused, enforce = refuse it).
# Share folders are added automatically from /etc/samba/aouateos-shares.conf.
# Your own extra rules go in /etc/apparmor.d/local/aouateos-smbd.
include <tunables/global>

profile aouateos-smbd /usr/sbin/smbd @FLAGS@ {
  include <abstractions/base>
  include <abstractions/nameservice>
  include <abstractions/authentication>

  capability audit_write,
  capability chown,
  capability dac_override,
  capability dac_read_search,
  capability fowner,
  capability fsetid,
  capability ipc_lock,
  capability kill,
  capability lease,
  capability net_bind_service,
  capability setgid,
  capability setuid,
  capability sys_chroot,
  capability sys_resource,

  network,
  signal,
  ptrace,
  unix,

  /usr/sbin/smbd mrix,
  /usr/lib/@{multiarch}/samba/** mrix,
  /usr/share/samba/** r,
  /usr/share/zoneinfo/** r,

  /etc/samba/** r,
  /etc/libnl-3/** r,
  /etc/netconfig r,
  /etc/gai.conf r,

  /var/lib/samba/** rwkl,
  /var/cache/samba/** rwkl,
  /var/log/samba/** rw,
  /run/samba/** rwkl,
  /run/systemd/notify rw,
  /run/nscd/* rw,
  /run/dbus/system_bus_socket rw,

  /proc/** r,
  /sys/devices/system/cpu/** r,
  /sys/kernel/mm/transparent_hugepage/* r,
  /dev/null rw,
  /dev/urandom r,
  /tmp/** rwk,

  # The share folders (generated), then anything you add yourself.
  include if exists <aouateos/smbd-shares>
  include if exists <local/aouateos-smbd>
}
