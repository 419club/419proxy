#!/bin/bash
# 10-create-iso.sh - Create bootable image from the built LFS system
# x86_64: Creates squashfs, sets up GRUB for BIOS+UEFI, builds hybrid ISO
# aarch64: Delegates to 10-create-sdimage-arm64.sh for RPi SD card image
# This script runs OUTSIDE chroot (on the host)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

check_root

# On ARM64, delegate to the SD card image builder
LFS_ARCH="${LFS_ARCH:-$(uname -m)}"
if [ "$LFS_ARCH" = "aarch64" ]; then
    log_phase "Phase 10: Create Bootable SD Card Image (ARM64)"
    source "$SCRIPT_DIR/10-create-sdimage-arm64.sh"
    exit 0
fi

log_phase "Phase 10: Create Bootable ISO"

# Output goes outside $LFS tree so cleanup step doesn't delete it
OUTPUT_DIR="/root/419proxy-output"
ISO_WORK="$OUTPUT_DIR/.iso-work"
ISO_FILE="$OUTPUT_DIR/419proxy.iso"
GRUB_CFG="$LFS_PROJECT_ROOT/config/grub-iso.cfg"

mkdir -pv "$OUTPUT_DIR"

# ─── Step 1: Exit chroot and unmount virtual filesystems ───
unmount_chroot() {
    log_step "Unmounting virtual filesystems..."

    # Unmount in reverse order, ignore errors for already-unmounted
    umount "$LFS/dev/pts"  2>/dev/null || true
    umount "$LFS/dev/shm"  2>/dev/null || true
    umount "$LFS/dev"      2>/dev/null || true
    umount "$LFS/proc"     2>/dev/null || true
    umount "$LFS/sys"      2>/dev/null || true
    umount "$LFS/run"      2>/dev/null || true

    log_success "Virtual filesystems unmounted"
}

# ─── Step 2: Strip binaries to reduce size ───
strip_binaries() {
    log_step "Stripping binaries..."

    # Strip executables and shared libraries
    find "$LFS/usr/bin" "$LFS/usr/sbin" -type f -executable 2>/dev/null | while read -r f; do
        strip --strip-unneeded "$f" 2>/dev/null || true
    done

    find "$LFS/usr/lib" -type f -name "*.so*" ! -name "ld-linux*" 2>/dev/null | while read -r f; do
        strip --strip-unneeded "$f" 2>/dev/null || true
    done

    find "$LFS/usr/lib" -type f -name "*.a" 2>/dev/null | while read -r f; do
        strip --strip-debug "$f" 2>/dev/null || true
    done

    log_success "Binaries stripped"
}

# ─── Step 3: Remove build artifacts ───
remove_build_artifacts() {
    log_step "Removing build artifacts to reduce image size..."

    # Remove documentation (not needed on appliance)
    rm -rf "$LFS/usr/share/doc"/*
    rm -rf "$LFS/usr/share/man"/*
    rm -rf "$LFS/usr/share/info"/*
    rm -rf "$LFS/usr/share/gtk-doc" 2>/dev/null || true

    # Remove build scripts from inside the image
    rm -rf "$LFS/root/build"

    # Remove source directory
    rm -rf "$LFS/sources"

    # Remove static libraries (we don't compile on the appliance)
    find "$LFS/usr/lib" -name "*.a" -not -name "libc.a" -not -name "libm.a" \
        -not -name "libpthread.a" -not -name "libdl.a" -delete 2>/dev/null || true

    # Remove .la files
    find "$LFS/usr/lib" -name "*.la" -delete 2>/dev/null || true

    # Remove include headers (not needed at runtime)
    rm -rf "$LFS/usr/include"

    # Remove GCC compiler backends (cc1/cc1plus/lto1 ~970MB unstripped)
    # Keep libgcc_s.so and libstdc++.so runtime libraries
    rm -rf "$LFS/usr/libexec/gcc"
    rm -rf "$LFS/usr/lib/gcc"
    for bin in gcc g++ cpp gcov gcov-dump gcov-tool c++ x86_64-pc-linux-gnu-gcc \
               x86_64-pc-linux-gnu-g++ x86_64-pc-linux-gnu-c++; do
        rm -f "$LFS/usr/bin/$bin" 2>/dev/null || true
    done

    # Remove binutils build tools (not needed on appliance)
    for bin in as ld ld.bfd ld.gold ar ranlib nm objdump objcopy readelf \
               size strings addr2line elfedit gprof; do
        rm -f "$LFS/usr/bin/$bin" 2>/dev/null || true
    done
    rm -rf "$LFS/usr/x86_64-pc-linux-gnu" 2>/dev/null || true

    # Remove locales except C and en_US
    if [ -d "$LFS/usr/share/locale" ]; then
        find "$LFS/usr/share/locale" -mindepth 1 -maxdepth 1 \
            -not -name "C" -not -name "en_US" -not -name "en_US.UTF-8" \
            -exec rm -rf {} + 2>/dev/null || true
    fi

    # Remove cross-compilation tools
    rm -rf "$LFS/tools"

    log_success "Build artifacts removed"
}

# ─── Step 4: Create squashfs ───
create_squashfs() {
    log_step "Creating squashfs filesystem..."

    SQUASHFS_FILE="$ISO_WORK/live/filesystem.squashfs"

    # Remove old squashfs if exists
    rm -f "$SQUASHFS_FILE"

    mksquashfs "$LFS" "$SQUASHFS_FILE" \
        -comp xz \
        -b 1M \
        -Xdict-size 100% \
        -no-exports \
        -noappend \
        -e "$LFS/tools" \
        -e "$LFS/sources" \
        -e "$LFS/root/build"

    SQFS_SIZE=$(du -sh "$SQUASHFS_FILE" | cut -f1)
    log_success "Squashfs created: $SQFS_SIZE"
}

# ─── Step 6a: Prepare GRUB config and kernel in ISO layout ───
prepare_iso_layout() {
    log_step "Preparing ISO layout (kernel + GRUB config)..."

    mkdir -pv "$ISO_WORK/boot/grub"
    mkdir -pv "$ISO_WORK/live"

    # Copy kernel before build artifacts are removed
    if [ -f "$LFS/boot/vmlinuz" ]; then
        cp -v "$LFS/boot/vmlinuz" "$ISO_WORK/boot/vmlinuz"
    elif [ -f "$LFS/boot/vmlinuz-6.10.5-lfs" ]; then
        cp -v "$LFS/boot/vmlinuz-6.10.5-lfs" "$ISO_WORK/boot/vmlinuz"
    else
        die "Kernel image not found in $LFS/boot/"
    fi

    # Copy GRUB config before build directory is cleaned
    assert_file "$GRUB_CFG" "GRUB config not found"
    cp -v "$GRUB_CFG" "$ISO_WORK/boot/grub/grub.cfg"

    log_success "ISO layout prepared"
}

# ─── Step 6b: Build ISO with grub-mkrescue ───
build_iso() {
    log_step "Building hybrid BIOS+UEFI ISO with grub-mkrescue..."

    # grub-mkrescue uses the HOST's grub-mkimage + xorriso + module directories.
    # For hybrid BIOS+UEFI, the host needs both i386-pc and x86_64-efi modules.
    # On Debian: grub-pc-bin (BIOS) and grub-efi-amd64-bin (UEFI).
    # dosfstools and mtools must also be on the host for the EFI partition.

    # Check host has required GRUB modules
    if [ -d "/usr/lib/grub/i386-pc" ]; then
        log_info "Found host BIOS modules: /usr/lib/grub/i386-pc"
    else
        log_warn "Host BIOS modules not found - install grub-pc-bin"
    fi
    if [ -d "/usr/lib/grub/x86_64-efi" ]; then
        log_info "Found host UEFI modules: /usr/lib/grub/x86_64-efi"
    else
        log_warn "Host UEFI modules not found - install grub-efi-amd64-bin for UEFI boot"
    fi

    # Determine which grub-mkrescue to use
    local GRUB_MKRESCUE=""
    if command -v grub-mkrescue >/dev/null 2>&1; then
        GRUB_MKRESCUE="grub-mkrescue"
    elif command -v grub2-mkrescue >/dev/null 2>&1; then
        GRUB_MKRESCUE="grub2-mkrescue"
    else
        die "grub-mkrescue not found on host (install grub-common)"
    fi

    log_info "Using: $GRUB_MKRESCUE"

    "$GRUB_MKRESCUE" \
        --output="$ISO_FILE" \
        "$ISO_WORK" \
        -- \
        -volid "419PROXY" \
        2>&1 | tail -10

    log_success "ISO created: $ISO_FILE"
}

# ─── Step 7: Generate checksums ───
generate_checksums() {
    log_step "Generating checksums..."

    cd "$OUTPUT_DIR"
    sha256sum "$(basename "$ISO_FILE")" > sha256sums.txt
    cat sha256sums.txt

    log_success "Checksums generated: $OUTPUT_DIR/sha256sums.txt"
}

# ─── Step 8: Report ───
report() {
    local iso_size
    iso_size=$(du -sh "$ISO_FILE" | cut -f1)

    echo ""
    log_phase "Build Complete!"
    echo ""
    log_success "ISO file:  $ISO_FILE"
    log_success "ISO size:  $iso_size"
    log_success "Checksums: $OUTPUT_DIR/sha256sums.txt"
    echo ""
    log_info "Test with QEMU (BIOS):"
    log_info "  qemu-system-x86_64 -cdrom $ISO_FILE -m 2048 -boot d"
    echo ""
    log_info "Test with QEMU (UEFI - requires OVMF):"
    log_info "  qemu-system-x86_64 -cdrom $ISO_FILE -m 2048 -boot d -bios /usr/share/OVMF/OVMF_CODE.fd"
    echo ""
    log_info "Write to USB:"
    log_info "  dd if=$ISO_FILE of=/dev/sdX bs=4M status=progress"
    echo ""
}

# Execute steps
# Order matters: copy kernel+grub config BEFORE cleaning build artifacts,
# create squashfs AFTER cleaning for smallest image, build ISO last.
checkpoint_run "10" "unmount"       unmount_chroot
checkpoint_run "10" "strip"         strip_binaries
checkpoint_run "10" "iso-layout"    prepare_iso_layout
checkpoint_run "10" "clean"         remove_build_artifacts
checkpoint_run "10" "squashfs"      create_squashfs
checkpoint_run "10" "iso"           build_iso
checkpoint_run "10" "checksums"     generate_checksums
report
