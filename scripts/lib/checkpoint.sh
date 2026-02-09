#!/bin/bash
# checkpoint.sh - Build resume support
# Tracks completed build steps so builds can resume after interruption

CHECKPOINT_DIR="${LFS_PROJECT_ROOT:-.}/output/.checkpoints"

checkpoint_init() {
    mkdir -p "$CHECKPOINT_DIR"
}

# Mark a step as complete
checkpoint_set() {
    local phase="$1"
    local step="$2"
    checkpoint_init
    touch "${CHECKPOINT_DIR}/${phase}_${step}"
    log_success "Checkpoint: ${phase}/${step} complete"
}

# Check if a step is already complete
checkpoint_done() {
    local phase="$1"
    local step="$2"
    [ -f "${CHECKPOINT_DIR}/${phase}_${step}" ]
}

# Skip a step if already done, otherwise run it
checkpoint_run() {
    local phase="$1"
    local step="$2"
    shift 2

    if checkpoint_done "$phase" "$step"; then
        log_info "Skipping (already done): ${phase}/${step}"
        return 0
    fi

    # Run the provided command/function
    "$@"

    checkpoint_set "$phase" "$step"
}

# Clear all checkpoints (for clean rebuild)
checkpoint_clear() {
    rm -rf "$CHECKPOINT_DIR"
    log_info "All checkpoints cleared"
}

# Clear checkpoints for a specific phase
checkpoint_clear_phase() {
    local phase="$1"
    rm -f "${CHECKPOINT_DIR}/${phase}_"*
    log_info "Checkpoints cleared for phase: $phase"
}

# List completed checkpoints
checkpoint_list() {
    checkpoint_init
    log_info "Completed checkpoints:"
    if ls "${CHECKPOINT_DIR}"/* >/dev/null 2>&1; then
        for f in "${CHECKPOINT_DIR}"/*; do
            echo "  $(basename "$f")"
        done
    else
        echo "  (none)"
    fi
}
