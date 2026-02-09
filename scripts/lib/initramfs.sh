#!/bin/bash
# initramfs.sh - Build a minimal busybox-based initramfs for stateless boot
# Used by the ARM64 SD card image builder (10-create-sdimage-arm64.sh)
# Creates an initramfs that mounts squashfs + overlayfs, then switch_root

set -euo pipefail

# Build initramfs from the LFS root filesystem
# Args: $1 = path to LFS root, $2 = output cpio.gz path
build_initramfs() {
    local lfs_root="$1"
    local output="$2"
    local initramfs_dir
    initramfs_dir=$(mktemp -d)

    log_step "Building initramfs..."

    # Create directory structure
    mkdir -p "$initramfs_dir"/{bin,dev,etc,lib,mnt,proc,run,sys,tmp}
    mkdir -p "$initramfs_dir"/mnt/{lower,upper,work,newroot}

    # Install static busybox
    local busybox="$lfs_root/usr/bin/busybox-static"
    if [ ! -f "$busybox" ]; then
        die "busybox-static not found at $busybox - build it in phase 8"
    fi

    cp "$busybox" "$initramfs_dir/bin/busybox"
    chmod 755 "$initramfs_dir/bin/busybox"

    # Create busybox symlinks for commands needed during init
    local cmds="sh mount umount mkdir switch_root sleep mdev cat echo ls cp mv ln"
    cmds="$cmds modprobe insmod lsmod mknod chmod chown"
    for cmd in $cmds; do
        ln -s busybox "$initramfs_dir/bin/$cmd"
    done

    # Create the init script
    cat > "$initramfs_dir/init" << 'INITEOF'
#!/bin/sh
# 419Proxy initramfs init script
# Mounts squashfs from SD card partition 2, sets up overlayfs, switch_root

echo "419Proxy initramfs starting..."

# Mount essential virtual filesystems
mount -t devtmpfs devtmpfs /dev
mount -t proc     proc     /proc
mount -t sysfs    sysfs    /sys
mount -t tmpfs    tmpfs    /run

# Create device nodes if devtmpfs didn't
[ -c /dev/console ] || mknod -m 600 /dev/console c 5 1
[ -c /dev/null ]    || mknod -m 666 /dev/null    c 1 3

# Wait for SD card device to appear (mmcblk0p2 = rootfs partition)
echo "Waiting for SD card root partition..."
TIMEOUT=30
COUNT=0
while [ ! -b /dev/mmcblk0p2 ] && [ $COUNT -lt $TIMEOUT ]; do
    sleep 0.5
    COUNT=$((COUNT + 1))
done

if [ ! -b /dev/mmcblk0p2 ]; then
    echo "ERROR: /dev/mmcblk0p2 not found after ${TIMEOUT}s"
    echo "Available block devices:"
    ls -la /dev/mmcblk* /dev/sd* 2>/dev/null || true
    echo "Dropping to emergency shell..."
    exec /bin/sh
fi

# Mount the root partition (ext4) which contains filesystem.squashfs
echo "Mounting root partition..."
mount -t ext4 -o ro /dev/mmcblk0p2 /mnt/lower 2>/dev/null
if [ $? -ne 0 ]; then
    echo "ERROR: Failed to mount /dev/mmcblk0p2"
    exec /bin/sh
fi

# Check for squashfs image
SQUASHFS="/mnt/lower/filesystem.squashfs"
if [ ! -f "$SQUASHFS" ]; then
    echo "ERROR: $SQUASHFS not found on root partition"
    echo "Contents of /mnt/lower:"
    ls -la /mnt/lower/
    exec /bin/sh
fi

# Mount squashfs as the actual lower layer
echo "Mounting squashfs filesystem..."
mkdir -p /mnt/squashfs
mount -t squashfs -o ro "$SQUASHFS" /mnt/squashfs
if [ $? -ne 0 ]; then
    echo "ERROR: Failed to mount squashfs"
    exec /bin/sh
fi

# Create tmpfs for the upper (writable) layer
echo "Setting up overlayfs (squashfs + tmpfs)..."
mount -t tmpfs -o size=256m tmpfs /mnt/upper
mkdir -p /mnt/upper/upper /mnt/upper/work

# Mount overlayfs combining squashfs (read-only) + tmpfs (read-write)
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

# Fallback - should never reach here
echo "ERROR: switch_root failed"
exec /bin/sh
INITEOF

    chmod 755 "$initramfs_dir/init"

    # Create the cpio archive
    log_step "Compressing initramfs..."
    (cd "$initramfs_dir" && find . | cpio -o -H newc 2>/dev/null | gzip -9 > "$output")

    local size
    size=$(du -sh "$output" | cut -f1)
    log_success "Initramfs created: $output ($size)"

    # Clean up
    rm -rf "$initramfs_dir"
}
