#!/bin/bash
# 04-temp-tools.sh - Cross-compile temporary tools (LFS Chapter 6)
# These basic utilities are needed to build the final system inside chroot
# Runs as the lfs user

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/checkpoint.sh"

check_root
log_phase "Phase 4: Temporary Tools (LFS Ch. 6)"

SRC="$LFS/sources"
NPROC=$(nproc_val)

as_lfs() {
    sudo -u lfs env \
        HOME=/home/lfs \
        TERM="$TERM" \
        LFS="$LFS" \
        LFS_TGT="$LFS_TGT" \
        PATH="$LFS/tools/bin:/usr/bin:/bin" \
        MAKEFLAGS="-j$NPROC" \
        bash -e -c "$1"
}

# Generic cross-build helper for simple packages
# Usage: cross_build <tarball> <configure_extra_args>
cross_build() {
    local tarball="$1"
    shift
    local configure_args=("$@")
    local pkg_name="${tarball%.tar.*}"

    as_lfs "
        cd $SRC
        rm -rf $pkg_name
        tar -xf $tarball
        cd $pkg_name
        ./configure --prefix=/usr          \
            --host=$LFS_TGT                \
            --build=\$(./config.guess 2>/dev/null || echo \$(uname -m)-pc-linux-gnu) \
            ${configure_args[*]:-}
        make -j$NPROC
        make DESTDIR=$LFS install
        cd $SRC && rm -rf $pkg_name
    "
}

# ─── 6.2 M4-1.4.19 ───
build_m4() {
    log_step "6.2 M4-1.4.19"
    cross_build "m4-1.4.19.tar.xz"
}

# ─── 6.3 Ncurses-6.5 ───
build_ncurses() {
    log_step "6.3 Ncurses-6.5"
    as_lfs "
        cd $SRC
        rm -rf ncurses-6.5
        tar -xf ncurses-6.5.tar.gz
        cd ncurses-6.5

        # Build tic for the build host first
        mkdir build && cd build
        ../configure
        make -C include
        make -C progs tic
        cd ..

        ./configure --prefix=/usr           \
            --host=$LFS_TGT                 \
            --build=\$(./config.guess)       \
            --mandir=/usr/share/man          \
            --with-manpage-format=normal     \
            --with-shared                    \
            --without-normal                 \
            --with-cxx-shared                \
            --without-debug                  \
            --without-ada                    \
            --disable-stripping              \
            --enable-widec
        make -j$NPROC
        make DESTDIR=$LFS TIC_PATH=\$(pwd)/build/progs/tic install
        ln -sv libncursesw.so $LFS/usr/lib/libncurses.so
        sed -e 's/^#if.*XOPEN.*$/#if 1/' -i $LFS/usr/include/curses.h
        cd $SRC && rm -rf ncurses-6.5
    "
}

# ─── 6.4 Bash-5.2.32 ───
build_bash() {
    log_step "6.4 Bash-5.2.32"
    cross_build "bash-5.2.32.tar.gz" "--without-bash-malloc --disable-nls"
    as_lfs "ln -sv bash $LFS/usr/bin/sh"
}

# ─── 6.5 Coreutils-9.5 ───
build_coreutils() {
    log_step "6.5 Coreutils-9.5"
    as_lfs "
        cd $SRC
        rm -rf coreutils-9.5
        tar -xf coreutils-9.5.tar.xz
        cd coreutils-9.5
        ./configure --prefix=/usr                   \
            --host=$LFS_TGT                         \
            --build=\$(build-aux/config.guess)       \
            --enable-install-program=hostname        \
            --enable-no-install-program=kill,uptime  \
            gl_cv_macro_MB_CUR_MAX_good=y
        make -j$NPROC
        make DESTDIR=$LFS install
        # Move programs to their expected locations
        mv -v $LFS/usr/bin/chroot $LFS/usr/sbin
        mkdir -pv $LFS/usr/share/man/man8
        cd $SRC && rm -rf coreutils-9.5
    "
}

# ─── 6.6 Diffutils-3.10 ───
build_diffutils() {
    log_step "6.6 Diffutils-3.10"
    cross_build "diffutils-3.10.tar.xz"
}

# ─── 6.7 File-5.45 ───
build_file() {
    log_step "6.7 File-5.45"
    as_lfs "
        cd $SRC
        rm -rf file-5.45
        tar -xf file-5.45.tar.gz
        cd file-5.45
        # Build for host first (file uses itself during build)
        mkdir build && cd build
        ../configure --disable-bzlib --disable-libseccomp \
            --disable-xzlib --disable-zlib
        make
        cd ..
        ./configure --prefix=/usr --host=$LFS_TGT --build=\$(./config.guess)
        make FILE_COMPILE=\$(pwd)/build/src/file -j$NPROC
        make DESTDIR=$LFS install
        rm -vf $LFS/usr/lib/libmagic.la $LFS/usr/lib64/libmagic.la 2>/dev/null || true
        cd $SRC && rm -rf file-5.45
    "
}

# ─── 6.8 Findutils-4.10.0 ───
build_findutils() {
    log_step "6.8 Findutils-4.10.0"
    cross_build "findutils-4.10.0.tar.xz" "--localstatedir=/var/lib/locate"
}

# ─── 6.9 Gawk-5.3.0 ───
build_gawk() {
    log_step "6.9 Gawk-5.3.0"
    as_lfs "
        cd $SRC
        rm -rf gawk-5.3.0
        tar -xf gawk-5.3.0.tar.xz
        cd gawk-5.3.0
        sed -i 's/extras//' Makefile.in
        ./configure --prefix=/usr --host=$LFS_TGT --build=\$(build-aux/config.guess)
        make -j$NPROC
        make DESTDIR=$LFS install
        cd $SRC && rm -rf gawk-5.3.0
    "
}

# ─── 6.10 Grep-3.11 ───
build_grep() {
    log_step "6.10 Grep-3.11"
    cross_build "grep-3.11.tar.xz" "--disable-nls"
}

# ─── 6.11 Gzip-1.13 ───
build_gzip() {
    log_step "6.11 Gzip-1.13"
    cross_build "gzip-1.13.tar.xz"
}

# ─── 6.12 Make-4.4.1 ───
build_make() {
    log_step "6.12 Make-4.4.1"
    cross_build "make-4.4.1.tar.gz" "--without-guile"
}

# ─── 6.13 Patch-2.7.6 ───
build_patch() {
    log_step "6.13 Patch-2.7.6"
    cross_build "patch-2.7.6.tar.xz"
}

# ─── 6.14 Sed-4.9 ───
build_sed() {
    log_step "6.14 Sed-4.9"
    cross_build "sed-4.9.tar.xz" "--disable-nls"
}

# ─── 6.15 Tar-1.35 ───
build_tar() {
    log_step "6.15 Tar-1.35"
    cross_build "tar-1.35.tar.xz" "--disable-nls"
}

# ─── 6.16 Xz-5.6.2 ───
build_xz() {
    log_step "6.16 Xz-5.6.2"
    cross_build "xz-5.6.2.tar.xz" "--disable-static --docdir=/usr/share/doc/xz-5.6.2"
}

# ─── 6.17 Binutils-2.43.1 - Pass 2 ───
build_binutils_pass2() {
    log_step "6.17 Binutils-2.43.1 - Pass 2"
    as_lfs "
        cd $SRC
        rm -rf binutils-2.43.1
        tar -xf binutils-2.43.1.tar.xz
        cd binutils-2.43.1
        sed '6009s/\$add_dir//' -i ltmain.sh
        mkdir -v build && cd build
        ../configure                  \
            --prefix=/usr             \
            --build=\$(../config.guess) \
            --host=$LFS_TGT           \
            --disable-nls             \
            --enable-shared           \
            --enable-gprofng=no       \
            --disable-werror          \
            --enable-64-bit-bfd       \
            --enable-new-dtags        \
            --enable-default-hash-style=gnu
        make -j$NPROC
        make DESTDIR=$LFS install
        rm -v $LFS/usr/lib/lib{bfd,ctf,ctf-nobfd,opcodes,sframe}.{a,la}
        cd $SRC && rm -rf binutils-2.43.1
    "
}

# ─── 6.18 GCC-14.2.0 - Pass 2 ───
build_gcc_pass2() {
    log_step "6.18 GCC-14.2.0 - Pass 2"
    as_lfs "
        cd $SRC
        rm -rf gcc-14.2.0
        tar -xf gcc-14.2.0.tar.xz
        cd gcc-14.2.0

        tar -xf ../mpfr-4.2.1.tar.xz && mv -v mpfr-4.2.1 mpfr
        tar -xf ../gmp-6.3.0.tar.xz  && mv -v gmp-6.3.0 gmp
        tar -xf ../mpc-1.3.1.tar.gz   && mv -v mpc-1.3.1 mpc

        case \$(uname -m) in
            x86_64)
                sed -e '/m64=/s/lib64/lib/' -i.orig gcc/config/i386/t-linux64
                ;;
        esac

        # Override the building rule of libgcc and libstdc++ headers
        sed '/thread_header =/s/@.*@/gthr-posix.h/' \
            -i libgcc/Makefile.in libstdc++-v3/include/Makefile.in

        mkdir -v build && cd build
        ../configure                                       \
            --build=\$(../config.guess)                     \
            --host=$LFS_TGT                                \
            --target=$LFS_TGT                              \
            LDFLAGS_FOR_TARGET=-L\$PWD/$LFS_TGT/libgcc     \
            --prefix=/usr                                   \
            --with-build-sysroot=$LFS                       \
            --enable-default-pie                            \
            --enable-default-ssp                            \
            --disable-nls                                   \
            --disable-multilib                              \
            --disable-libatomic                             \
            --disable-libgomp                               \
            --disable-libquadmath                           \
            --disable-libsanitizer                          \
            --disable-libssp                                \
            --disable-libvtv                                \
            --enable-languages=c,c++
        make -j$NPROC
        make DESTDIR=$LFS install
        ln -sv gcc $LFS/usr/bin/cc
        cd $SRC && rm -rf gcc-14.2.0
    "
}

# Execute all with checkpoint support
checkpoint_run "04" "m4"              build_m4
checkpoint_run "04" "ncurses"         build_ncurses
checkpoint_run "04" "bash"            build_bash
checkpoint_run "04" "coreutils"       build_coreutils
checkpoint_run "04" "diffutils"       build_diffutils
checkpoint_run "04" "file"            build_file
checkpoint_run "04" "findutils"       build_findutils
checkpoint_run "04" "gawk"            build_gawk
checkpoint_run "04" "grep"            build_grep
checkpoint_run "04" "gzip"            build_gzip
checkpoint_run "04" "make"            build_make
checkpoint_run "04" "patch"           build_patch
checkpoint_run "04" "sed"             build_sed
checkpoint_run "04" "tar"             build_tar
checkpoint_run "04" "xz"             build_xz
checkpoint_run "04" "binutils-pass2"  build_binutils_pass2
checkpoint_run "04" "gcc-pass2"       build_gcc_pass2

log_success "Phase 4 complete: All temporary tools built"
