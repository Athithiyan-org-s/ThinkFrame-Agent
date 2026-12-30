#!/bin/sh
set -eu
: "${THINKFRAME_LOCAL_MODEL_SHA256:?Provision a trusted model digest}"
# llama-server accepts multiple keys from one file. Admit exactly one.
# Keep the key out of shell variables, process arguments and diagnostics.
/usr/bin/python3 -I -c '
import re
with open("/run/secrets/local-model-token", "rb") as token:
    if not re.fullmatch(rb"[A-Za-z0-9_-]{32,256}\n?", token.read(258)):
        raise SystemExit("Invalid local authorization configuration")
'
if [ -n "${THINKFRAME_GGUF_POOL:-}" ]; then exec /usr/bin/python3 -E -s /opt/thinkframe/llama_pool.py; fi
/opt/thinkframe/gguf-guard "$THINKFRAME_LOCAL_MODEL_SHA256"
layers="${THINKFRAME_LOCAL_GPU_LAYERS:-0}"
case "$layers" in ''|*[!0-9]*) exit 2 ;; esac
test "${#layers}" -le 3
if [ "$layers" -gt 0 ]; then
  # Require the same container-visible devices for admission and env -i serving.
  unset CUDA_VISIBLE_DEVICES CUDA_DEVICE_ORDER
  : "${THINKFRAME_LOCAL_GPU_MEMORY_MIB:?Specify the approved GPU memory admission budget}"
  if [ "${THINKFRAME_BIND_ARTIFACT:-false}" = true ]; then
    : "${THINKFRAME_GPU_UUID:?Supply the approved CUDA device UUID}"
    : "${THINKFRAME_GPU_LOCK_FILE:?Supply the shared GPU lease file}"
  fi
  if [ -n "${THINKFRAME_GPU_LOCK_FILE:-}" ]; then
    test -f "$THINKFRAME_GPU_LOCK_FILE"
    exec 9<"$THINKFRAME_GPU_LOCK_FILE"
    flock --exclusive --nonblock 9 || { echo "GPU slot unavailable" >&2; exit 75; }
  fi
  /opt/thinkframe/gpu-tools/gpu-guard "$THINKFRAME_LOCAL_GPU_MEMORY_MIB"
fi
slots="${THINKFRAME_LOCAL_INFERENCE_SLOTS:-1}"
case "$slots" in 1|2) ;; *) exit 2 ;; esac
alias_name=thinkframe-local
if [ "${THINKFRAME_BIND_ARTIFACT:-false}" = true ]; then
  test "$THINKFRAME_REGISTRY_ENGINE" = "llama.cpp"
  test "$THINKFRAME_REGISTRY_ARTIFACT" = "$THINKFRAME_LOCAL_MODEL_SHA256"
  if [ "$layers" -gt 0 ]; then
    test "$THINKFRAME_REGISTRY_DEVICE" = cuda
  else
    test "$THINKFRAME_REGISTRY_DEVICE" = cpu
  fi
  identity=cpu
  if [ "$layers" -gt 0 ]; then identity="$THINKFRAME_GPU_UUID"; fi
  alias_name="thinkframe-local-$THINKFRAME_LOCAL_MODEL_SHA256-llama-$identity"
fi
context_size=$((4096 * slots))
# Clear inherited LLAMA_ARG_* and provider keys. Fixed local file, no download,
# no tools or browser UI. Runtime GPU visibility is controlled by the operator.
exec env -i PATH=/usr/bin:/bin LD_LIBRARY_PATH=/opt/llama/bin:/usr/local/cuda/lib64 \
  /opt/llama/bin/llama-server --model /models/model.gguf --alias "$alias_name" \
  --host 127.0.0.1 --port 8040 --ctx-size "$context_size" --no-context-shift --parallel "$slots" --threads 4 \
  --n-gpu-layers "$layers" --api-key-file /run/secrets/local-model-token --offline --no-webui --no-slots --no-cache-prompt --cache-ram 0 --log-disable
