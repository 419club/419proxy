# 419Proxy

**A stateless, hardened, Linux From Scratch reverse proxy appliance that boots entirely into RAM and trusts nothing it didn't build itself.**

Version 0.0.1 -- The Stark Fist of Removal (for your old proxy)

---

## What Is This

419Proxy is a single-purpose nginx reverse proxy built from absolute scratch using [Linux From Scratch 12.2](https://www.linuxfromscratch.org/lfs/view/12.2/). It boots from an ISO or USB stick, loads the entire operating system into RAM, pulls its nginx configuration from a network share (NFS, S3, HTTPS, etc.), and runs with zero persistent local storage.

Reboot it and it comes back clean. Every time. The Conspiracy cannot persist where there is no persistence.

There is no package manager. There is no bloat. There is no apt, no yum, no snap, no flatpak, no systemd, no dbus, no polkit. Every single binary was compiled from source with hardening flags. The kernel was configured by hand. "Bob" would be proud, if "Bob" understood computers, which He does not, but that is fine because "Bob" understands Slack, and Slack is what this gives you.

### What You Get

- A ~700MB bootable ISO (x86_64) or SD card image (Raspberry Pi 4)
- Boots to RAM in under 30 seconds
- Pulls nginx config from NFS/S3/HTTPS at boot -- change config, reboot, done
- Hardened kernel (KASLR, stack protector, FORTIFY_SOURCE, no /dev/mem, no wireless, no bluetooth, no sound, no USB mass storage)
- Hardened sysctl (rp_filter, syncookies, dmesg_restrict, kptr_restrict, ASLR)
- iptables firewall with default DROP, SYN flood protection, SSH rate limiting
- Dropbear SSH (~110KB vs OpenSSH's ~1.5MB) for remote access
- Web-based admin panel for managing sites, SSL certs, and services
- ACME/Let's Encrypt support via acme.sh with Cloudflare DNS validation
- SysVinit because this is a single-purpose appliance, not a laptop
- Dual architecture: x86_64 and aarch64 (Raspberry Pi 4) from one codebase

### What You Do Not Get

- A general-purpose Linux distribution
- A comfortable environment for the Pinks
- Any sympathy when you break it
- Eternal Salvation (but also no recurring fees)

---

## Architecture

```
                        BOOT SEQUENCE
                        =============

  BIOS/UEFI --> GRUB --> kernel + initramfs
                              |
                              v
                    find ISO/CD-ROM media
                              |
                              v
                    mount squashfs (read-only)
                              |
                              v
                    overlayfs (squashfs + tmpfs)
                              |
                              v
                         switch_root
                              |
                              v
                    SysVinit (runlevel 3)
                              |
              +---------------+---------------+
              |               |               |
              v               v               v
         rc.sysinit      S10iptables     S20dropbear
              |           S20network      S30nginx
              |                           S40admin
              v
        Mount NFS / pull config
        Copy nginx conf to /etc/nginx/
        Copy SSL certs
        Copy SSH authorized_keys
        Generate ephemeral host keys
```

The system is **stateless**. All writable state lives on a tmpfs overlay. On reboot, everything is gone. Configuration lives on your NFS server (or S3 bucket, or HTTPS endpoint). The proxy is disposable. The config source is the truth.

---

## Quick Start

### Prerequisites

An x86_64 Linux build host with:
- GCC, G++, Binutils, Bison, Gawk, M4, Make, Patch, Perl, Python3, Texinfo
- xorriso, squashfs-tools, grub-mkrescue, dosfstools, mtools
- grub-efi-amd64-bin (for UEFI boot support)
- ~15 GB free disk space
- Root access
- Patience (the full build takes several hours -- time enough to read the Book of the SubGenius)

### Build

```bash
git clone https://github.com/bob-419club/419proxy.git
cd 419proxy

# Check that your host has the required tools
make host-check

# Download all source packages (~500MB)
make download

# Build everything (phases 0-10)
sudo make all

# Or run a specific phase
sudo make phase-6
```

The build system has checkpoints. If it fails, fix the issue and run again -- it picks up where it left off. Use `make clean` to start fresh, or `make status` to see where you are.

### Output

```
output/
  419proxy.iso        # Bootable ISO (~700MB)
  sha256sums.txt      # Checksums
```

### Boot It

**QEMU (testing):**
```bash
make test          # with KVM
make test-no-kvm   # without KVM (slow, but it works)
```

**Bare metal or VM:**
Burn the ISO to a USB stick or mount it as a CD-ROM in your hypervisor. Boot from it. Select "419Proxy (DHCP + NFS)" from the GRUB menu. Watch it go.

---

## Configuration

419Proxy pulls its configuration from a network source at every boot. The default is NFS, but the admin panel also supports HTTPS and S3 backends (SMB and rsync are planned).

### NFS Setup (Default)

Create an NFS export on your file server:

```
/export/nginx-proxy/
  nginx/
    nginx.conf          # Main nginx config (optional -- builtin default is fine)
    conf.d/
      proxy.conf        # Your reverse proxy rules
    ssl/
      example.com.pem   # SSL certificate
      example.com.key   # SSL private key
  admin/
    419proxy-admin.py   # Admin panel (updates itself from NFS)
    static/
  ssh/
    authorized_keys     # SSH public keys for remote access
  www/
    example.com/        # Static site content
```

Export it:
```bash
echo "/export/nginx-proxy *(ro,sync,no_subtree_check,no_root_squash)" >> /etc/exports
exportfs -ra
```

### GRUB Configuration

Edit `config/grub-iso.cfg` before building to set your NFS server:

```
menuentry "419Proxy (DHCP + NFS)" {
    linux /boot/vmlinuz boot=live toram \
        nfs_server=192.168.69.10 nfs_path=/export/nginx-proxy \
        ip=dhcp quiet
    initrd /boot/initramfs.img
}
```

Or set a static IP:
```
    ip=192.168.69.100::192.168.69.1:255.255.255.0::eth0:none quiet
```

### Admin Panel

Once booted, the web admin is available at:
- `http://<appliance-ip>:9080` (HTTP)
- `https://<appliance-ip>:9443` (HTTPS, if SSL certs are available)

The admin panel lets you:
- Add, edit, and remove reverse proxy sites
- Edit nginx configuration files directly
- Upload and manage SSL certificates
- Issue Let's Encrypt certs via ACME/Cloudflare DNS
- Switch config sources (NFS, HTTPS, S3)
- View logs, manage services, reboot

An auth token is generated on each boot and printed to the console log. Check `dmesg` or `/var/log/419proxy-admin.log` for the token.

---

## Build Phases

| Phase | Script | Description |
|-------|--------|-------------|
| 0 | `00-host-check.sh` | Verify build host has required tools |
| 1 | `01-download.sh` | Download and verify all source packages |
| 2 | `02-setup-env.sh` | Create $LFS directory tree, build user |
| 3 | `03-cross-toolchain.sh` | Cross-compile binutils, GCC, glibc |
| 4 | `04-temp-tools.sh` | Cross-compile temporary utilities |
| 5 | `05-chroot-setup.sh` | Prepare and enter chroot environment |
| 6 | `06-base-system.sh` | Build all ~75 LFS base packages (longest phase) |
| 7 | `07-kernel.sh` | Compile hardened Linux kernel |
| 8 | `08-blfs-packages.sh` | Build nginx, dropbear, iptables, nfs-utils, acme.sh, dosfstools, mtools |
| 9 | `09-system-config.sh` | System hardening, init scripts, config source + logging setup |
| 10 | `10-create-iso.sh` | Create squashfs, build hybrid BIOS+UEFI ISO with GRUB |

Phases 0-5 and 10 run on the host. Phases 6-9 run inside chroot.

---

## Kernel Hardening

The kernel is configured with every reasonable hardening option enabled and every unnecessary attack surface disabled. The Conspiracy gets nothing.

**Enabled:**
- KASLR (`RANDOMIZE_BASE`)
- Stack protector (`STACKPROTECTOR_STRONG`)
- Fortified source (`FORTIFY_SOURCE`)
- Page table isolation (`PAGE_TABLE_ISOLATION`)
- Zero-on-alloc and zero-on-free (`INIT_ON_ALLOC_DEFAULT_ON`, `INIT_ON_FREE_DEFAULT_ON`)
- Strict kernel RWX (`STRICT_KERNEL_RWX`)
- Hardened usercopy (`HARDENED_USERCOPY`)
- No legacy vsyscall (`LEGACY_VSYSCALL_NONE`)

**Disabled:**
- `/dev/mem`, `/dev/kmem`
- Wireless, Bluetooth, Sound
- USB mass storage
- `COMPAT_BRK`
- Module loading from userspace (optional)

**Networking:**
- Netfilter with conntrack
- SYN cookies
- iptables (filter, nat, mangle)

**Filesystem:**
- squashfs, overlayfs, tmpfs (built-in for live boot)
- NFS v4 client
- ext4, vfat (for SD card boot on Pi)

See `config/kernel.config` for the full configuration.

---

## Raspberry Pi 4 (aarch64)

419Proxy also builds for the Raspberry Pi 4 Model B. Same codebase, same build system, different output.

```bash
# On an aarch64 build host (or ARM64 VM):
make all
# Output: output/419proxy-rpi.img.gz
```

Flash the image to an SD card:
```bash
gunzip -c output/419proxy-rpi.img.gz | dd of=/dev/sdX bs=4M status=progress
```

The Pi build uses the RPi firmware bootloader instead of GRUB, and produces a compressed SD card image instead of an ISO. Everything else is the same. The NFS parameters go in `arch/aarch64/cmdline.txt`.

---

## Project Structure

```
419proxy/
  build.sh                      # Master build orchestrator
  Makefile                      # Convenience targets
  packages/
    wget-list                   # Source package URLs
    md5sums                     # Checksums for verification
  scripts/
    00-host-check.sh            # Phase 0: host prerequisites
    01-download.sh              # Phase 1: download sources
    02-setup-env.sh             # Phase 2: prepare environment
    03-cross-toolchain.sh       # Phase 3: cross-compile toolchain
    04-temp-tools.sh            # Phase 4: temporary tools
    05-chroot-setup.sh          # Phase 5: chroot setup
    06-base-system.sh           # Phase 6: build base system
    07-kernel.sh                # Phase 7: compile kernel
    08-blfs-packages.sh         # Phase 8: BLFS packages
    09-system-config.sh         # Phase 9: system configuration
    10-create-iso.sh            # Phase 10: create ISO
    build-x86-initramfs.sh      # Build initramfs for x86 live boot
    lib/
      common.sh                 # Shared functions, logging
      checkpoint.sh             # Build resume support
      initramfs.sh              # Initramfs helpers
  config/
    kernel.config               # Hardened kernel configuration (x86_64)
    grub-iso.cfg                # GRUB boot menu
    config-source.conf          # Config source definition (NFS/HTTPS/S3)
    nfs-boot.conf               # Legacy NFS server/path (fallback)
    logging.conf                # Log mode: file, syslog, or off
    iptables-rules.sh           # Firewall rules
    sysctl-hardening.conf       # Runtime kernel hardening
    nginx/
      nginx.conf                # Default nginx config (fallback)
      logging.conf              # Nginx logging include (generated at boot)
      proxy-template.conf       # Example proxy block template
    init/
      rc.sysinit                # Boot init script (multi-protocol config pull)
      rc.nginx                  # Nginx service control
      rc.dropbear               # Dropbear SSH service control
      rc.iptables               # Firewall service control
      rc.admin                  # Admin panel service control
      rc.acme-renew             # ACME cert auto-renewal daemon
      rc.shutdown               # Clean shutdown
  nfs-share/                    # Example NFS share structure
    nginx/
      conf.d/
        proxy-example.conf      # Example reverse proxy config
    admin/
      419proxy-admin.py         # Admin panel backend
      static/                   # Admin panel frontend
  arch/
    aarch64/
      config.txt                # RPi boot config
      cmdline.txt               # RPi kernel parameters
      kernel.config             # ARM64 kernel configuration
```

---

## FAQ

**Q: Why build from scratch instead of using Alpine/Debian/whatever?**

Because every package in a distribution is a package you did not audit, did not compile, and did not choose. 419Proxy contains exactly what it needs and nothing else. There is no cron. There is no logrotate. There is no man-db. The SubGenius does not need a manual.

**Q: Why SysVinit?**

Because this is an appliance that starts four services in a fixed order. It does not need a dependency graph, socket activation, or a binary log format. SysVinit does the job in under 500 bytes of shell script. That is Slack.

**Q: Is this production-ready?**

It is proxying traffic right now. Whether YOUR traffic is ready for it is between you and "Bob".

**Q: What if I need to update nginx?**

Change the version in `packages/wget-list`, update the checksum in `packages/md5sums`, rebuild. The build system handles the rest. Or just edit the nginx config on your NFS share and reboot. The proxy is disposable, remember?

**Q: Can I run this in a VM?**

Yes. VMware, VirtualBox, QEMU/KVM, UTM, Proxmox, whatever. The ISO is a hybrid BIOS+UEFI image that works as both a CD-ROM and a USB stick in either boot mode.

**Q: What is the default root password?**

There is no password. Console login is passwordless. SSH requires a key (place it in your NFS share at `ssh/authorized_keys`). If you need a password, set one after boot with `passwd`. It will be forgotten on reboot, like all things in the material world.

**Q: What is the Church of the SubGenius?**

The Church of the SubGenius is the only religion that accepts the inherent absurdity of the universe and charges you $35 for the privilege. It has nothing to do with this proxy server, except that the person who built it has good taste. See [subgenius.com](https://www.subgenius.com/).

---

## Contributing

Pull requests welcome. Keep it minimal. Do not add systemd. Do not add a package manager. Do not add features that serve The Conspiracy.

If your PR makes the ISO larger without making the proxy better, it will be met with the Stark Fist of Removal.

---

## License

MIT. Do whatever you want. "Bob" does not care and neither do we.

---

*Praise "Bob". Repent. Quit your job. Slack off.*
