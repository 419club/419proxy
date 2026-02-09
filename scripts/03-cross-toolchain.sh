#!/bin/bash
# 03-cross-toolchain.sh - Build cross-compilation toolchain (LFS Chapter 5)
# Builds: Binutils Pass 1, GCC Pass 1, Linux API Headers, Glibc, Libstdc++
# Runs as the lfs user

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

check_root
log_phase "Phase 3: Cross-Compilation Toolchain (LFS Ch. 5)"

SRC="$LFS/sources"

# Helper: run a build step as the lfs user
as_lfs() {
    sudo -u lfs env \
        HOME=/home/lfs \
        TERM="$TERM" \
        LFS="$LFS" \
        LFS_TGT="$LFS_TGT" \
        PATH="$LFS/tools/bin:/usr/bin:/bin" \
        MAKEFLAGS="-j$(nproc_val)" \
        bash -e -c "$1"
}

# ─── 5.2 Binutils-2.43.1 - Pass 1 ───
build_binutils_pass1() {
    log_step "5.2 Binutils-2.43.1 - Pass 1"
    as_lfs "
        cd $SRC
        rm -rf binutils-2.43.1
        tar -xf binutils-2.43.1.tar.xz
        cd binutils-2.43.1
        mkdir -v build && cd build
        ../configure                  \
            --prefix=$LFS/tools       \
            --with-sysroot=$LFS       \
            --target=$LFS_TGT         \
            --disable-nls             \
            --enable-gprofng=no       \
            --disable-werror          \
            --enable-new-dtags        \
            --enable-default-hash-style=gnu
        make -j$(nproc)
        make install
        cd $SRC && rm -rf binutils-2.43.1
    "
    assert_file "$LFS/tools/bin/${LFS_TGT}-ld" "Binutils Pass 1 failed"
    log_success "Binutils Pass 1 complete"
}

# ─── 5.3 GCC-14.2.0 - Pass 1 ───
build_gcc_pass1() {
    log_step "5.3 GCC-14.2.0 - Pass 1"
    as_lfs "
        cd $SRC
        rm -rf gcc-14.2.0
        tar -xf gcc-14.2.0.tar.xz
        cd gcc-14.2.0

        # Extract support libraries inside GCC source tree
        tar -xf ../mpfr-4.2.1.tar.xz && mv -v mpfr-4.2.1 mpfr
        tar -xf ../gmp-6.3.0.tar.xz  && mv -v gmp-6.3.0 gmp
        tar -xf ../mpc-1.3.1.tar.gz   && mv -v mpc-1.3.1 mpc

        # On x86_64, set the default directory name for 64-bit libraries to lib
        case \$(uname -m) in
            x86_64)
                sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64
                ;;
        esac

        mkdir -v build && cd build
        ../configure                                       \
            --target=$LFS_TGT                              \
            --prefix=$LFS/tools                            \
            --with-glibc-version=2.40                      \
            --with-sysroot=$LFS                            \
            --with-newlib                                   \
            --without-headers                               \
            --enable-default-pie                            \
            --enable-default-ssp                            \
            --disable-nls                                   \
            --disable-shared                                \
            --disable-multilib                              \
            --disable-threads                               \
            --disable-libatomic                             \
            --disable-libgomp                               \
            --disable-libquadmath                           \
            --disable-libssp                                \
            --disable-libvtv                                \
            --disable-libstdcxx                             \
            --enable-languages=c,c++
        make -j$(nproc)
        make install

        # Create a full version of the internal header (limits.h workaround)
        cd ..
        cat gcc/limitx.h gcc/glimits.h gcc/limity.h > \
            \$(dirname \$($LFS_TGT-gcc -print-libgcc-file-name))/include/limits.h

        cd $SRC && rm -rf gcc-14.2.0
    "
    assert_file "$LFS/tools/bin/${LFS_TGT}-gcc" "GCC Pass 1 failed"
    log_success "GCC Pass 1 complete"
}

# ─── 5.4 Linux-6.10.5 API Headers ───
build_linux_headers() {
    log_step "5.4 Linux-6.10.5 API Headers"
    as_lfs "
        cd $SRC
        rm -rf linux-6.10.5
        tar -xf linux-6.10.5.tar.xz
        cd linux-6.10.5
        make mrproper
        make headers
        find usr/include -type f ! -name '*.h' -delete
        cp -rv usr/include $LFS/usr
        cd $SRC && rm -rf linux-6.10.5
    "
    assert_file "$LFS/usr/include/linux/kernel.h" "Linux headers failed"
    log_success "Linux API Headers complete"
}

# ─── 5.5 Glibc-2.40 ───
build_glibc() {
    log_step "5.5 Glibc-2.40"
    as_lfs "
        cd $SRC
        rm -rf glibc-2.40
        tar -xf glibc-2.40.tar.xz
        cd glibc-2.40

        # Symlink for LSB compliance / dynamic linker
        case \$(uname -m) in
            x86_64)  ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64
                     ln -sfv ../lib/ld-linux-x86-64.so.2 $LFS/lib64/ld-lsb-x86-64.so.3
                     ;;
            aarch64) ln -sfv ../lib/ld-linux-aarch64.so.1 $LFS/lib/ld-linux-aarch64.so.1 2>/dev/null || true
                     ;;
        esac

        # Apply glibc FHS patch
        if [ -f ../glibc-2.40-fhs-1.patch ]; then
            patch -Np1 -i ../glibc-2.40-fhs-1.patch
        fi

        mkdir -v build && cd build
        echo 'rootsbindir=/usr/sbin' > configparms
        ../configure                             \
            --prefix=/usr                        \
            --host=$LFS_TGT                      \
            --build=\$(../scripts/config.guess)   \
            --enable-kernel=4.19                  \
            --with-headers=$LFS/usr/include       \
            --disable-nscd                        \
            libc_cv_slibdir=/usr/lib
        make -j$(nproc)
        make DESTDIR=$LFS install

        # Fix hardcoded path to the executable loader in ldd
        sed '/RTLDLIST=/s@/usr@@g' -i $LFS/usr/bin/ldd

        cd $SRC && rm -rf glibc-2.40
    "

    # Sanity check: verify the cross-toolchain works
    log_info "Running cross-toolchain sanity check..."
    as_lfs "
        cd $SRC
        echo 'int main(){}' | $LFS_TGT-gcc -xc -
        readelf -l a.out | grep ld-linux
        rm -f a.out
    "
    log_success "Glibc complete - cross-toolchain verified"
}

# ─── 5.6 Libstdc++ from GCC-14.2.0 ───
build_libstdcxx() {
    log_step "5.6 Libstdc++ from GCC-14.2.0"
    as_lfs "
        cd $SRC
        rm -rf gcc-14.2.0
        tar -xf gcc-14.2.0.tar.xz
        cd gcc-14.2.0
        mkdir -v build && cd build
        ../libstdc++-v3/configure            \
            --host=$LFS_TGT                  \
            --build=\$(../config.guess)       \
            --prefix=/usr                     \
            --disable-multilib                \
            --disable-nls                     \
            --disable-libstdcxx-pch           \
            --with-gxx-include-dir=/tools/$LFS_TGT/include/c++/14.2.0
        make -j$(nproc)
        make DESTDIR=$LFS install
        # Remove unneeded .la files (lib64 on aarch64)
        rm -vf $LFS/usr/lib/lib{stdc++{,exp,fs},supc++}.la 2>/dev/null || true
        rm -vf $LFS/usr/lib64/lib{stdc++{,exp,fs},supc++}.la 2>/dev/null || true
        cd $SRC && rm -rf gcc-14.2.0
    "
    log_success "Libstdc++ complete"
}

# Execute in order with checkpoint support
checkpoint_run "03" "binutils-pass1"  build_binutils_pass1
checkpoint_run "03" "gcc-pass1"       build_gcc_pass1
checkpoint_run "03" "linux-headers"   build_linux_headers
checkpoint_run "03" "glibc"           build_glibc
checkpoint_run "03" "libstdcxx"       build_libstdcxx

log_success "Phase 3 complete: Cross-compilation toolchain built"
