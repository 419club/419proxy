#!/bin/bash
set -euo pipefail

# Build a minimal busybox-based initramfs for x86_64 live-boot
# Finds ISO/CD-ROM, mounts squashfs, sets up overlayfs, switch_root

INITRAMFS_DIR=$(mktemp -d)
OUTPUT="${1:-/root/419proxy-output/.iso-work/boot/initramfs.img}"

echo "Building x86_64 live-boot initramfs..."

# Create directory structure
mkdir -p "$INITRAMFS_DIR"/{bin,dev,etc,lib,mnt,proc,run,sys,tmp}
mkdir -p "$INITRAMFS_DIR"/mnt/{cdrom,squashfs,upper,work,newroot}

# Install static busybox
cp /bin/busybox "$INITRAMFS_DIR/bin/busybox"
chmod 755 "$INITRAMFS_DIR/bin/busybox"

# Create symlinks
for cmd in sh mount umount mkdir switch_root sleep cat echo ls cp mv ln \
           mknod chmod chown grep blkid losetup; do
    ln -sf busybox "$INITRAMFS_DIR/bin/$cmd"
done

# Create init script
cat > "$INITRAMFS_DIR/init" << 'INITEOF'
#!/bin/sh
# 419Proxy x86_64 live-boot init
# Finds ISO/CD-ROM, mounts squashfs, sets up overlayfs, switch_root

echo ""
echo "====================================="
echo "  419Proxy Live Boot - initramfs"
echo "====================================="
echo ""

# Mount essential virtual filesystems
mount -t devtmpfs devtmpfs /dev
mount -t proc     proc     /proc
mount -t sysfs    sysfs    /sys
mount -t tmpfs    tmpfs    /run

# Create device nodes if devtmpfs didn't
[ -c /dev/console ] || mknod -m 600 /dev/console c 5 1
[ -c /dev/null ]    || mknod -m 666 /dev/null    c 1 3

# Parse kernel command line for toram option
TORAM=0
for param in $(cat /proc/cmdline); do
    case "$param" in
        toram) TORAM=1 ;;
    esac
done

# Find the CD-ROM / ISO device containing our squashfs
echo "Searching for 419Proxy media..."
FOUND=""

# Wait for devices to settle
sleep 1

# Try common CD-ROM devices first, then scan all block devices
for dev in /dev/sr0 /dev/sr1 /dev/cdrom /dev/sda /dev/sdb /dev/sda1 /dev/sdb1 /dev/vda /dev/vda1; do
    [ -b "$dev" ] || continue
    mount -t iso9660 -o ro "$dev" /mnt/cdrom 2>/dev/null || \
    mount -t vfat -o ro "$dev" /mnt/cdrom 2>/dev/null || \
    continue

    if [ -f /mnt/cdrom/live/filesystem.squashfs ]; then
        FOUND="$dev"
        echo "Found 419Proxy media at $dev"
        break
    fi
    umount /mnt/cdrom 2>/dev/null
done

if [ -z "$FOUND" ]; then
    echo "ERROR: Could not find 419Proxy media (live/filesystem.squashfs)"
    echo ""
    echo "Available block devices:"
    ls -la /dev/sr* /dev/sd* /dev/vd* /dev/mmcblk* 2>/dev/null || true
    echo ""
    echo "Dropping to emergency shell..."
    exec /bin/sh
fi

# If toram requested, copy squashfs to RAM
SQUASHFS="/mnt/cdrom/live/filesystem.squashfs"
if [ "$TORAM" = "1" ]; then
    echo "Copying squashfs to RAM (this may take a moment)..."
    mkdir -p /run/live
    cp "$SQUASHFS" /run/live/filesystem.squashfs
    umount /mnt/cdrom
    SQUASHFS="/run/live/filesystem.squashfs"
    echo "Squashfs loaded into RAM, media can be removed."
fi

# Mount squashfs
echo "Mounting squashfs filesystem..."
mount -t squashfs -o ro "$SQUASHFS" /mnt/squashfs
if [ $? -ne 0 ]; then
    echo "ERROR: Failed to mount squashfs"
    exec /bin/sh
fi

# Create tmpfs upper layer and set up overlayfs
echo "Setting up overlayfs (squashfs + tmpfs)..."
mount -t tmpfs -o size=512m tmpfs /mnt/upper
mkdir -p /mnt/upper/upper /mnt/upper/work

mount -t overlay overlay \
    -o lowerdir=/mnt/squashfs,upperdir=/mnt/upper/upper,workdir=/mnt/upper/work \
    /mnt/newroot

if [ $? -ne 0 ]; then
    echo "ERROR: Failed to mount overlayfs"
    exec /bin/sh
fi

# Move mount points into the new root
mkdir -p /mnt/newroot/dev /mnt/newroot/proc /mnt/newroot/sys /mnt/newroot/run
mount --move /dev  /mnt/newroot/dev
mount --move /proc /mnt/newroot/proc
mount --move /sys  /mnt/newroot/sys
mount --move /run  /mnt/newroot/run

echo "Switching to real root filesystem..."

# switch_root will unmount the initramfs and pivot to the new root
exec switch_root /mnt/newroot /sbin/init

# Fallback
echo "ERROR: switch_root failed"
exec /bin/sh
INITEOF

chmod 755 "$INITRAMFS_DIR/init"

# Build cpio archive
echo "Compressing initramfs..."
(cd "$INITRAMFS_DIR" && find . | cpio -o -H newc 2>/dev/null | gzip -9 > "$OUTPUT")

SIZE=$(du -sh "$OUTPUT" | cut -f1)
echo "Initramfs created: $OUTPUT ($SIZE)"

rm -rf "$INITRAMFS_DIR"
