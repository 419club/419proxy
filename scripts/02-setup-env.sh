#!/bin/bash
# 02-setup-env.sh - Create $LFS directory tree, build user, and copy sources
# LFS Chapter 2.6, 2.7, 4.2, 4.3, 4.4

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

check_root
log_phase "Phase 2: Prepare Build Environment"

log_step "Setting up LFS directory: $LFS"

# Create the main LFS directory
mkdir -pv "$LFS"

# Create FHS directory structure (LFS Chapter 4.2)
log_step "Creating FHS directory tree..."

mkdir -pv "$LFS"/{etc,var} "$LFS"/usr/{bin,lib,sbin}

# Symlinks for simplified cross-compilation (LFS Chapter 4.2)
for dir in bin lib sbin; do
    if [ ! -L "$LFS/$dir" ]; then
        ln -sv "usr/$dir" "$LFS/$dir"
    fi
done

# lib64 for x86_64 (not needed on aarch64)
if [ "$LFS_ARCH" = "x86_64" ] && [ ! -d "$LFS/lib64" ]; then
    mkdir -pv "$LFS/lib64"
fi

# Cross-tools directory
mkdir -pv "$LFS/tools"

# Sources directory
mkdir -pv "$LFS/sources"
chmod -v a+wt "$LFS/sources"

# Create lfs user if doesn't exist
log_step "Setting up lfs build user..."

if ! id lfs >/dev/null 2>&1; then
    groupadd lfs 2>/dev/null || true
    useradd -s /bin/bash -g lfs -m -k /dev/null lfs 2>/dev/null || true
    log_success "Created lfs user"
else
    log_info "lfs user already exists"
fi

# Grant ownership
if [ "$LFS_ARCH" = "x86_64" ]; then
    chown -v lfs "$LFS"/{usr{,/*},lib,var,etc,bin,sbin,tools,lib64,sources} 2>/dev/null || true
else
    chown -v lfs "$LFS"/{usr{,/*},lib,var,etc,bin,sbin,tools,sources} 2>/dev/null || true
fi

# Copy source tarballs to $LFS/sources
log_step "Copying source packages to $LFS/sources/..."

SRC_FROM="$LFS_PROJECT_ROOT/packages/sources"
if [ -d "$SRC_FROM" ] && ls "$SRC_FROM"/*.tar.* >/dev/null 2>&1; then
    cp -n "$SRC_FROM"/*.tar.* "$LFS/sources/" 2>/dev/null || true
    cp -n "$SRC_FROM"/*.patch "$LFS/sources/" 2>/dev/null || true
    chown lfs:lfs "$LFS/sources/"*
    log_success "Sources copied to $LFS/sources/"
else
    log_warn "No source tarballs found in $SRC_FROM - run phase 1 first"
fi

# Create lfs user's bash profile for the build environment
log_step "Configuring lfs user environment..."

cat > /home/lfs/.bash_profile << 'PROFILE'
exec env -i HOME=$HOME TERM=$TERM PS1='\u:\w\$ ' /bin/bash
PROFILE

cat > /home/lfs/.bashrc << BASHRC
set +h
umask 022
LFS=$LFS
LC_ALL=POSIX
LFS_TGT=$LFS_TGT
PATH=/usr/bin
if [ ! -L /bin ]; then PATH=/bin:\$PATH; fi
PATH=\$LFS/tools/bin:\$PATH
CONFIG_SITE=\$LFS/usr/share/config.site
export LFS LC_ALL LFS_TGT PATH CONFIG_SITE
export MAKEFLAGS="-j$(nproc_val)"
BASHRC

chown lfs:lfs /home/lfs/.bash_profile /home/lfs/.bashrc

log_success "Build environment prepared"
log_info "LFS=$LFS"
log_info "LFS_TGT=$LFS_TGT"
