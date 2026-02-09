# Makefile - Convenience targets for 419Proxy build
#
# Usage:
#   make all        - Full build (all phases)
#   make phase-N    - Run from phase N
#   make clean      - Clear build checkpoints
#   make status     - Show build progress
#   make download   - Download sources only
#   make iso        - Run ISO creation phase only
#   make test       - Boot ISO in QEMU for testing
#   make distclean  - Remove all build artifacts and checkpoints

SHELL := /bin/bash
.DEFAULT_GOAL := all

LFS ?= /mnt/lfs
ISO := output/419proxy.iso

.PHONY: all clean status download iso test distclean host-check help

all:
	@sudo bash build.sh

phase-%:
	@sudo bash build.sh --phase $*

host-check:
	@sudo bash scripts/00-host-check.sh

download:
	@sudo bash build.sh --phase 0
	@sudo bash scripts/01-download.sh

iso:
	@sudo bash build.sh --phase 10

clean:
	@bash build.sh --clean

status:
	@bash build.sh --status

test: $(ISO)
	@echo "Booting ISO in QEMU (Ctrl+C to stop)..."
	qemu-system-x86_64 \
		-cdrom $(ISO) \
		-m 2048 \
		-smp 2 \
		-boot d \
		-enable-kvm \
		-net nic,model=virtio \
		-net user,hostfwd=tcp::8080-:80,hostfwd=tcp::8443-:443,hostfwd=tcp::2222-:22

test-no-kvm: $(ISO)
	@echo "Booting ISO in QEMU without KVM (slow, Ctrl+C to stop)..."
	qemu-system-x86_64 \
		-cdrom $(ISO) \
		-m 2048 \
		-smp 2 \
		-boot d \
		-net nic,model=virtio \
		-net user,hostfwd=tcp::8080-:80,hostfwd=tcp::8443-:443,hostfwd=tcp::2222-:22

distclean: clean
	rm -rf output/*
	rm -rf packages/sources/*
	@echo "All build artifacts removed."

help:
	@echo "419Proxy - Build Targets"
	@echo ""
	@echo "  make all         Full build (all phases)"
	@echo "  make phase-N     Run from phase N (0-10)"
	@echo "  make host-check  Check host prerequisites"
	@echo "  make download    Download source packages"
	@echo "  make iso         Create ISO (phase 10 only)"
	@echo "  make clean       Clear build checkpoints"
	@echo "  make distclean   Remove all build artifacts"
	@echo "  make status      Show build progress"
	@echo "  make test        Boot ISO in QEMU (KVM)"
	@echo "  make test-no-kvm Boot ISO in QEMU (no KVM)"
	@echo "  make help        Show this help"
