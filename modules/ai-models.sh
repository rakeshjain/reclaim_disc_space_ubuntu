#!/usr/bin/env bash
#
# modules/ai-models.sh — AI / machine learning storage module
#
# Read-only discovery of Hugging Face, Ollama, PyTorch, TensorFlow, CUDA,
# ONNX, GGUF, safetensors, checkpoints. Never deletes models automatically.
# Never directly deletes shared model-cache blobs. Reports approximate
# redownload requirements.

set -uo pipefail

if [[ -z "${SCRIPT_NAME:-}" ]]; then
    source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
fi
source "$(dirname "${BASH_SOURCE[0]}")/../lib/safety.sh"

ai_models_discover() {
    step "AI/ML: discovering model storage..."

    declare -A dirs=(
        [huggingface]="~/.cache/huggingface"
        [transformers]="~/.cache/huggingface/hub"
        [ollama]="~/.ollama"
        [torch]="~/.cache/torch"
        [tensorflow]="~/.cache/tensorflow"
        [cuda]="~/.nv/ComputeCache"
        [comfyui]="~/ComfyUI/models"
    )

    local key dir bytes
    for key in "${!dirs[@]}"; do
        dir="$(eval echo "${dirs[$key]}")"
        if [[ -d "$dir" ]]; then
            bytes="$(dir_size "$dir")"
            info "  ${key} (${dir}): $(human_readable "$bytes")"
            add_action "ai-models" "ai_model_report" "$dir" "$bytes" \
                "L4" "manual" \
                "Report ${key} model storage. Never auto-deleted." \
                "Models may be expensive to re-download; user-trained data is irreplaceable." \
                "no" "unknown" "$(path_filesystem "$dir" 2>/dev/null || echo unknown)"
        else
            info "  ${key}: not present"
        fi
    done

    # Look for GGUF/safetensors/onnx model files (report only)
    local model_files
    model_files="$(find ~ -maxdepth 5 \( -name '*.gguf' -o -name '*.safetensors' -o -name '*.onnx' \) -type f 2>/dev/null | head -n 30)"
    if [[ -n "$model_files" ]]; then
        info "  Model weight files found (report-only):"
        echo "$model_files" | sed 's/^/    /'
    fi

    success "AI/ML discovery complete."
}

ai_models_execute() {
    local op="$1" target="$2"
    case "$op" in
        ai_model_report)
            # Report-only: never delete
            info "AI model storage at ${target} is report-only; no action taken."
            ;;
        *)
            error "Unknown ai-models operation: ${op}"; return 1
            ;;
    esac
}

MODULE_AI_MODELS_DISCOVER="ai_models_discover"
MODULE_AI_MODELS_EXECUTE="ai_models_execute"
