#!/bin/bash
# 05-chroot-setup.sh - Prepare and enter chroot environment (LFS Chapter 7)
# Creates device nodes, mounts virtual filesystems, creates basic files,
# then copies remaining scripts into chroot for phases 6-10

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

check_root
log_phase "Phase 5: Chroot Setup (LFS Ch. 7)"

# ─── 7.2 Changing Ownership ───
log_step "Changing ownership to root..."
if [ "$LFS_ARCH" = "x86_64" ]; then
    chown -R root:root "$LFS"/{usr,lib,var,etc,bin,sbin,tools,lib64} 2>/dev/null || true
else
    chown -R root:root "$LFS"/{usr,lib,var,etc,bin,sbin,tools} 2>/dev/null || true
fi

# ─── 7.3 Preparing Virtual Kernel File Systems ───
log_step "Creating virtual filesystem mount points..."

mkdir -pv "$LFS"/{dev,proc,sys,run}

# Create essential device nodes
log_step "Creating device nodes..."
if [ ! -c "$LFS/dev/console" ]; then
    mknod -m 600 "$LFS/dev/console" c 5 1
fi
if [ ! -c "$LFS/dev/null" ]; then
    mknod -m 666 "$LFS/dev/null" c 1 3
fi

# ─── 7.3.2 Mounting Virtual Kernel File Systems ───
log_step "Mounting virtual filesystems..."

# Bind mount /dev from host
if ! mountpoint -q "$LFS/dev"; then
    mount -v --bind /dev "$LFS/dev"
fi

# Mount devpts
if ! mountpoint -q "$LFS/dev/pts"; then
    mount -vt devpts devpts -o gid=5,mode=0620 "$LFS/dev/pts"
fi

# Mount proc
if ! mountpoint -q "$LFS/proc"; then
    mount -vt proc proc "$LFS/proc"
fi

# Mount sysfs
if ! mountpoint -q "$LFS/sys"; then
    mount -vt sysfs sysfs "$LFS/sys"
fi

# Mount tmpfs on run
if ! mountpoint -q "$LFS/run"; then
    mount -vt tmpfs tmpfs "$LFS/run"
fi

# Symlink /dev/shm if needed
if [ -h "$LFS/dev/shm" ]; then
    install -dv -m 1777 "$LFS$(readlink "$LFS/dev/shm")"
else
    mount -vt tmpfs -o nosuid,nodev tmpfs "$LFS/dev/shm" 2>/dev/null || true
fi

# ─── 7.5 Creating Directories ───
log_step "Creating FHS directories inside chroot..."

mkdir -pv "$LFS"/{boot,home,mnt,opt,srv}
mkdir -pv "$LFS"/etc/{opt,sysconfig}
mkdir -pv "$LFS"/lib/firmware
mkdir -pv "$LFS"/media/{floppy,cdrom}
mkdir -pv "$LFS"/usr/{,local/}{include,src}
mkdir -pv "$LFS"/usr/local/{bin,lib,sbin}
mkdir -pv "$LFS"/usr/{,local/}share/{color,dict,doc,info,locale,man}
mkdir -pv "$LFS"/usr/{,local/}share/{misc,terminfo,zoneinfo}
mkdir -pv "$LFS"/usr/{,local/}share/man/man{1..8}
mkdir -pv "$LFS"/var/{cache,local,log,mail,opt,spool}
mkdir -pv "$LFS"/var/lib/{color,misc,locate}

ln -sfv /run      "$LFS/var/run"
ln -sfv /run/lock "$LFS/var/lock"

install -dv -m 0750 "$LFS/root"
install -dv -m 1777 "$LFS/tmp" "$LFS/var/tmp"

# ─── 7.6 Creating Essential Files and Symlinks ───
log_step "Creating essential system files..."

# Required symlinks
ln -sfv /proc/self/mounts "$LFS/etc/mtab"

# Create /etc/hosts
cat > "$LFS/etc/hosts" << 'EOF'
127.0.0.1  localhost
::1        localhost ip6-localhost ip6-loopback
EOF

# Create /etc/passwd with users needed for our appliance
cat > "$LFS/etc/passwd" << 'EOF'
root:x:0:0:root:/root:/bin/bash
bin:x:1:1:bin:/dev/null:/usr/bin/false
daemon:x:6:6:Daemon User:/dev/null:/usr/bin/false
messagebus:x:18:18:D-Bus Message Daemon User:/run/dbus:/usr/bin/false
uuidd:x:80:80:UUID Generation Daemon User:/dev/null:/usr/bin/false
nobody:x:65534:65534:Unprivileged User:/dev/null:/usr/bin/false
nginx:x:100:100:nginx web server:/var/lib/nginx:/usr/bin/false
sshd:x:101:101:sshd privilege separation:/var/empty:/usr/bin/false
EOF

# Create /etc/group
cat > "$LFS/etc/group" << 'EOF'
root:x:0:
bin:x:1:daemon
sys:x:2:
kmem:x:3:
tape:x:4:
tty:x:5:
daemon:x:6:
floppy:x:7:
disk:x:8:
lp:x:9:
dialout:x:10:
audio:x:11:
video:x:12:
utmp:x:13:
cdrom:x:15:
adm:x:16:
messagebus:x:18:
input:x:24:
mail:x:34:
kvm:x:61:
uuidd:x:80:
wheel:x:97:
nginx:x:100:
sshd:x:101:
users:x:999:
nogroup:x:65534:
EOF

# Touch log files that some programs expect
touch "$LFS/var/log"/{btmp,lastlog,faillog,wtmp}
chgrp -v 13 "$LFS/var/log/lastlog"
chmod -v 664 "$LFS/var/log/lastlog"
chmod -v 600 "$LFS/var/log/btmp"

# ─── Copy remaining build scripts into chroot ───
log_step "Copying build scripts into chroot..."

mkdir -pv "$LFS/root/build/scripts/lib"
mkdir -pv "$LFS/root/build/config"

# Copy scripts
cp -v "$SCRIPT_DIR"/06-base-system.sh     "$LFS/root/build/scripts/"
cp -v "$SCRIPT_DIR"/07-kernel.sh           "$LFS/root/build/scripts/"
cp -v "$SCRIPT_DIR"/08-blfs-packages.sh    "$LFS/root/build/scripts/"
cp -v "$SCRIPT_DIR"/09-system-config.sh    "$LFS/root/build/scripts/"
cp -v "$SCRIPT_DIR"/lib/common.sh          "$LFS/root/build/scripts/lib/"
cp -v "$SCRIPT_DIR"/lib/checkpoint.sh      "$LFS/root/build/scripts/lib/"

# Copy lib helpers
if [ -f "$SCRIPT_DIR/lib/initramfs.sh" ]; then
    cp -v "$SCRIPT_DIR"/lib/initramfs.sh   "$LFS/root/build/scripts/lib/"
fi

# Copy configs
cp -rv "$LFS_PROJECT_ROOT"/config/*        "$LFS/root/build/config/"

# Copy arch-specific files if they exist
if [ -d "$LFS_PROJECT_ROOT/arch" ]; then
    cp -rv "$LFS_PROJECT_ROOT"/arch        "$LFS/root/build/"
fi

# Create a helper script that runs inside chroot
cat > "$LFS/root/build/chroot-build.sh" << 'CHROOTSCRIPT'
#!/bin/bash
# This script runs inside the chroot to execute phases 6-9
set -euo pipefail

export LFS=""
export LFS_SRC="/sources"
export LFS_PROJECT_ROOT="/root/build"
export MAKEFLAGS="-j$(nproc)"
export PATH=/usr/bin:/usr/sbin

cd /root/build/scripts

echo "=== Inside chroot - starting base system build ==="

# Phase 6: Base system
bash 06-base-system.sh

# Phase 7: Kernel
bash 07-kernel.sh

# Phase 8: BLFS packages
bash 08-blfs-packages.sh

# Phase 9: System config
bash 09-system-config.sh

echo "=== Chroot builds complete ==="
CHROOTSCRIPT
chmod +x "$LFS/root/build/chroot-build.sh"

log_success "Phase 5 complete: Chroot environment prepared"
log_info ""
log_info "The next phases (6-9) run inside chroot."
log_info "The master build.sh will enter chroot automatically."
