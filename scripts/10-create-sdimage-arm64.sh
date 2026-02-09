#!/bin/bash
# 10-create-sdimage-arm64.sh - Create bootable RPi 4 SD card image
# Sourced from 10-create-iso.sh when LFS_ARCH=aarch64
# Creates: output/419proxy-rpi.img.gz
#
# Image layout:
#   Partition 1: FAT32, 256MB, "BOOT" - RPi firmware + kernel + initramfs + DTBs
#   Partition 2: ext4, rest, "rootfs"  - filesystem.squashfs

# These variables are inherited from 10-create-iso.sh via source
# SCRIPT_DIR, LFS, LFS_PROJECT_ROOT are already set

source "$SCRIPT_DIR/lib/initramfs.sh"

OUTPUT_DIR="$LFS_PROJECT_ROOT/output"
IMG_WORK="$LFS_PROJECT_ROOT/output/.img-work"
IMG_FILE="$OUTPUT_DIR/419proxy-rpi.img"
IMG_GZ="$OUTPUT_DIR/419proxy-rpi.img.gz"
BOOT_SIZE_MB=256
IMG_SIZE_MB=2048  # Total image size - will be expanded on first SD write if needed

ARCH_DIR="$LFS_PROJECT_ROOT/arch/aarch64"

# RPi firmware files to download
RPI_FW_URL="https://github.com/raspberrypi/firmware/raw/stable/boot"
RPI_FW_FILES="bootcode.bin start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2711-rpi-400.dtb bcm2711-rpi-cm4.dtb"

mkdir -pv "$OUTPUT_DIR"
mkdir -pv "$IMG_WORK"

# ─── Step 1: Unmount chroot ───
unmount_chroot() {
    log_step "Unmounting virtual filesystems..."
    umount "$LFS/dev/pts"  2>/dev/null || true
    umount "$LFS/dev/shm"  2>/dev/null || true
    umount "$LFS/dev"      2>/dev/null || true
    umount "$LFS/proc"     2>/dev/null || true
    umount "$LFS/sys"      2>/dev/null || true
    umount "$LFS/run"      2>/dev/null || true
    log_success "Virtual filesystems unmounted"
}

# ─── Step 2: Strip binaries ───
strip_binaries() {
    log_step "Stripping binaries..."
    find "$LFS/usr/bin" "$LFS/usr/sbin" -type f -executable 2>/dev/null | while read -r f; do
        strip --strip-unneeded "$f" 2>/dev/null || true
    done
    find "$LFS/usr/lib" -type f -name "*.so*" 2>/dev/null | while read -r f; do
        strip --strip-unneeded "$f" 2>/dev/null || true
    done
    find "$LFS/usr/lib" -type f -name "*.a" 2>/dev/null | while read -r f; do
        strip --strip-debug "$f" 2>/dev/null || true
    done
    log_success "Binaries stripped"
}

# ─── Step 3: Remove build artifacts ───
remove_build_artifacts() {
    log_step "Removing build artifacts..."
    rm -rf "$LFS/usr/share/doc"/*
    rm -rf "$LFS/usr/share/man"/*
    rm -rf "$LFS/usr/share/info"/*
    rm -rf "$LFS/usr/share/gtk-doc" 2>/dev/null || true
    rm -rf "$LFS/root/build"
    rm -rf "$LFS/sources"
    find "$LFS/usr/lib" -name "*.a" -not -name "libc.a" -not -name "libm.a" \
        -not -name "libpthread.a" -not -name "libdl.a" -delete 2>/dev/null || true
    find "$LFS/usr/lib" -name "*.la" -delete 2>/dev/null || true
    rm -rf "$LFS/usr/include"

    # Remove GCC compiler backends (cc1/cc1plus/lto1 ~970MB unstripped)
    # Keep libgcc_s.so and libstdc++.so runtime libraries
    rm -rf "$LFS/usr/libexec/gcc"
    rm -rf "$LFS/usr/lib/gcc"
    for bin in gcc g++ cpp gcov gcov-dump gcov-tool c++ aarch64-lfs-linux-gnu-gcc \
               aarch64-lfs-linux-gnu-g++ aarch64-lfs-linux-gnu-c++; do
        rm -f "$LFS/usr/bin/$bin" 2>/dev/null || true
    done

    # Remove binutils build tools (not needed on appliance)
    for bin in as ld ld.bfd ld.gold ar ranlib nm objdump objcopy readelf \
               size strings addr2line elfedit gprof; do
        rm -f "$LFS/usr/bin/$bin" 2>/dev/null || true
    done
    rm -rf "$LFS/usr/aarch64-lfs-linux-gnu" 2>/dev/null || true
    if [ -d "$LFS/usr/share/locale" ]; then
        find "$LFS/usr/share/locale" -mindepth 1 -maxdepth 1 \
            -not -name "C" -not -name "en_US" -not -name "en_US.UTF-8" \
            -exec rm -rf {} + 2>/dev/null || true
    fi
    rm -rf "$LFS/tools"
    log_success "Build artifacts removed"
}

# ─── Step 4: Create squashfs ───
create_squashfs() {
    log_step "Creating squashfs filesystem..."
    local squashfs_file="$IMG_WORK/filesystem.squashfs"
    rm -f "$squashfs_file"

    mksquashfs "$LFS" "$squashfs_file" \
        -comp xz \
        -b 1M \
        -Xdict-size 100% \
        -no-exports \
        -noappend \
        -e "$LFS/tools" \
        -e "$LFS/sources" \
        -e "$LFS/root/build"

    local sqfs_size
    sqfs_size=$(du -sh "$squashfs_file" | cut -f1)
    log_success "Squashfs created: $sqfs_size"
}

# ─── Step 5: Build initramfs ───
create_initramfs() {
    build_initramfs "$LFS" "$IMG_WORK/initramfs.cpio.gz"
}

# ─── Step 6: Download RPi firmware ───
download_rpi_firmware() {
    log_step "Downloading Raspberry Pi firmware files..."
    local fw_dir="$IMG_WORK/firmware"
    mkdir -p "$fw_dir"

    for file in $RPI_FW_FILES; do
        if [ -f "$fw_dir/$file" ]; then
            log_info "Already have: $file"
        else
            log_info "Downloading: $file"
            wget -q -O "$fw_dir/$file" "$RPI_FW_URL/$file" || \
                die "Failed to download RPi firmware file: $file"
        fi
    done
    log_success "RPi firmware files ready"
}

# ─── Step 7: Create SD card image ───
create_sdimage() {
    log_step "Creating SD card image..."

    # Calculate required size based on squashfs + boot partition
    local sqfs_size_mb
    sqfs_size_mb=$(( $(stat -c%s "$IMG_WORK/filesystem.squashfs") / 1048576 + 64 ))
    local total_mb=$(( BOOT_SIZE_MB + sqfs_size_mb + 16 ))  # 16MB buffer
    if [ "$total_mb" -lt "$IMG_SIZE_MB" ]; then
        total_mb=$IMG_SIZE_MB
    fi

    log_info "Image size: ${total_mb}MB (boot: ${BOOT_SIZE_MB}MB, rootfs: ${sqfs_size_mb}MB)"

    # Create empty image
    rm -f "$IMG_FILE"
    dd if=/dev/zero of="$IMG_FILE" bs=1M count="$total_mb" status=progress

    # Partition the image
    log_step "Partitioning image..."
    parted -s "$IMG_FILE" mklabel msdos
    parted -s "$IMG_FILE" mkpart primary fat32 1MiB ${BOOT_SIZE_MB}MiB
    parted -s "$IMG_FILE" mkpart primary ext4 ${BOOT_SIZE_MB}MiB 100%
    parted -s "$IMG_FILE" set 1 boot on
    parted -s "$IMG_FILE" set 1 lba on

    # Set up loop device
    log_step "Setting up loop device..."
    local loop_dev
    loop_dev=$(losetup --find --show --partscan "$IMG_FILE")
    log_info "Loop device: $loop_dev"

    # Wait for partition devices
    sleep 1
    partprobe "$loop_dev" 2>/dev/null || true
    sleep 1

    local boot_part="${loop_dev}p1"
    local root_part="${loop_dev}p2"

    # Verify partition devices exist
    if [ ! -b "$boot_part" ] || [ ! -b "$root_part" ]; then
        # Try alternative naming
        boot_part="${loop_dev}p1"
        root_part="${loop_dev}p2"
        if [ ! -b "$boot_part" ]; then
            losetup -d "$loop_dev"
            die "Partition devices not found: $boot_part"
        fi
    fi

    # Format partitions
    log_step "Formatting partitions..."
    mkfs.vfat -F 32 -n "BOOT" "$boot_part"
    mkfs.ext4 -L "rootfs" -q "$root_part"

    # Mount and populate boot partition
    log_step "Populating boot partition..."
    local boot_mnt="$IMG_WORK/mnt-boot"
    local root_mnt="$IMG_WORK/mnt-root"
    mkdir -p "$boot_mnt" "$root_mnt"

    mount "$boot_part" "$boot_mnt"

    # Copy RPi firmware
    cp "$IMG_WORK/firmware"/* "$boot_mnt/"

    # Copy kernel as kernel8.img (RPi 4 ARM64 convention)
    if [ -f "$LFS/boot/vmlinuz" ]; then
        cp "$LFS/boot/vmlinuz" "$boot_mnt/kernel8.img"
    else
        die "Kernel image not found at $LFS/boot/vmlinuz"
    fi

    # Copy initramfs
    cp "$IMG_WORK/initramfs.cpio.gz" "$boot_mnt/"

    # Copy device tree blobs from kernel build (prefer these over firmware's)
    if [ -d "$LFS/boot/dtbs" ]; then
        cp "$LFS/boot/dtbs"/*.dtb "$boot_mnt/" 2>/dev/null || true
        if [ -d "$LFS/boot/dtbs/overlays" ]; then
            mkdir -p "$boot_mnt/overlays"
            cp "$LFS/boot/dtbs/overlays"/*.dtbo "$boot_mnt/overlays/" 2>/dev/null || true
        fi
    fi

    # Copy boot config files
    assert_file "$ARCH_DIR/config.txt" "RPi config.txt not found"
    assert_file "$ARCH_DIR/cmdline.txt" "RPi cmdline.txt not found"
    cp "$ARCH_DIR/config.txt"  "$boot_mnt/"
    cp "$ARCH_DIR/cmdline.txt" "$boot_mnt/"

    log_info "Boot partition contents:"
    ls -lh "$boot_mnt/"

    # Mount and populate root partition
    log_step "Populating root partition..."
    mount "$root_part" "$root_mnt"
    cp "$IMG_WORK/filesystem.squashfs" "$root_mnt/"

    local root_size
    root_size=$(du -sh "$root_mnt/filesystem.squashfs" | cut -f1)
    log_info "Root partition squashfs: $root_size"

    # Unmount
    sync
    umount "$boot_mnt"
    umount "$root_mnt"
    losetup -d "$loop_dev"

    log_success "SD card image created: $IMG_FILE"
}

# ─── Step 8: Compress image ───
compress_image() {
    log_step "Compressing SD card image..."
    rm -f "$IMG_GZ"
    gzip -9 -k "$IMG_FILE"
    rm -f "$IMG_FILE"

    local gz_size
    gz_size=$(du -sh "$IMG_GZ" | cut -f1)
    log_success "Compressed image: $IMG_GZ ($gz_size)"
}

# ─── Step 9: Generate checksums ───
generate_checksums() {
    log_step "Generating checksums..."
    cd "$OUTPUT_DIR"
    sha256sum "$(basename "$IMG_GZ")" > sha256sums.txt
    cat sha256sums.txt
    log_success "Checksums generated: $OUTPUT_DIR/sha256sums.txt"
}

# ─── Step 10: Report ───
report() {
    local img_size
    img_size=$(du -sh "$IMG_GZ" | cut -f1)

    echo ""
    log_phase "Build Complete!"
    echo ""
    log_success "Image file: $IMG_GZ"
    log_success "Image size: $img_size"
    log_success "Checksums:  $OUTPUT_DIR/sha256sums.txt"
    echo ""
    log_info "Write to SD card:"
    log_info "  gunzip -c $IMG_GZ | sudo dd of=/dev/sdX bs=4M status=progress"
    log_info ""
    log_info "On macOS:"
    log_info "  gunzip -c $IMG_GZ | sudo dd of=/dev/rdiskN bs=4m"
    echo ""
}

# Execute steps
checkpoint_run "10" "unmount"       unmount_chroot
checkpoint_run "10" "strip"         strip_binaries
checkpoint_run "10" "clean"         remove_build_artifacts
checkpoint_run "10" "squashfs"      create_squashfs
checkpoint_run "10" "initramfs"     create_initramfs
checkpoint_run "10" "rpi-firmware"  download_rpi_firmware
checkpoint_run "10" "sdimage"       create_sdimage
checkpoint_run "10" "compress"      compress_image
checkpoint_run "10" "checksums"     generate_checksums
report
