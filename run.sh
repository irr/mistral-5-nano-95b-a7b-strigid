#!/usr/bin/env bash
set -euo pipefail

REPO="${STRIGID_REPO:-/home/ivanrocha/github/strigid}"
STRIGID_VERSION="${STRIGID_VERSION:-v0.8.0}"
STRIGID_REPO_URL="${STRIGID_REPO_URL:-https://github.com/strigid-ai/strigid.git}"
MODELS_DIR="${STRIGID_MODELS_DIR:-$HOME/models/strigid}"
IMAGE="${STRIGID_IMAGE:-localhost/strigid:active}"
NAME="${STRIGID_CONTAINER:-strigid}"
HOST_IP="${STRIGID_HOST:-192.168.1.190}"
PORT="${STRIGID_PORT:-8000}"
SESSIONS="${STRIGID_SESSIONS:-1}"
CONTEXT="${STRIGID_CONTEXT:-1048576}"
CACHE_RAM_BYTES="${STRIGID_CACHE_RAM_BYTES:-17179869184}"
PODMAN_BIN="${PODMAN_BIN:-podman}"
REBUILD_IMAGE="${STRIGID_REBUILD_IMAGE:-0}"

Q4_REPO="unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
Q4_REVISION="25d0e9572ce7fec24a70273d1b1e745f5f052290"
Q4_MODEL_SHARD_1="UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00001-of-00002.gguf"
Q4_MODEL_SHARD_2="UD-Q4_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q4_K_XL-00002-of-00002.gguf"
Q4_MTP_FILE="mtp-NemoChonk-Nano-95B-A7B-Preview-Q8_0.gguf"
Q4_MMPROJ_FILE="mmproj-BF16.gguf"

MASTER_REPO="Nu0p/NemoChonk-Nano-95B-A7B-Preview-GGUF"
MASTER_REVISION="0d525ba91cf51a674ae7ee58d756006839d42fbb"
MASTER_MODEL="NemoChonk-Nano-95B-A7B-Preview-MXFP4-MTP.gguf"
MASTER_MMPROJ_FILE="mmproj-NemoChonk-Nano-95B-A7B-Preview-BF16.gguf"
MASTER_MODEL_SHA256="a033d2ac3eb7b4a82fd0a6ebc9f93af69e94db5f82da407a18b051b92af5b97b"
MASTER_MMPROJ_SHA256="ebee84979a8702cc1ae89ec99b68bd1e21ae43a39217625f34205e643f7a2872"

IQ4_MODEL="NemoChonk-Nano-95B-A7B-Preview-MXFP4-IQ4NL-Aggressive-MTP.gguf"
Q8_MODEL="NemoChonk-Nano-95B-A7B-Preview-MXFP4-Q8_0-MTP.gguf"

LLAMA_REPO="https://github.com/eauchs/llama.cpp.git"
LLAMA_COMMIT="6bc142277bcdaa27e8a9411185aade071d645871"
LLAMA_DIR="${STRIGID_LLAMA_DIR:-$HOME/.cache/strigid-llama.cpp}"

usage() {
  cat <<EOF
Usage: run.sh [-q4 | -q8] [--rebuild]

  (default)  v0.8.0 Aggressive IQ4_NL mixed-dense (MXFP4 experts + IQ4_NL
             dense/GDP + Q8_0 global-MQA/routers/latents/DSA/LM-head + embedded MTP)
  -q4        Direct-download Unsloth UD-Q4_K_XL model + Q8_0 MTP sidecar
  -q8        Legacy full Q8_0 dense conversion via llama-quantize
  --rebuild  Rebuild localhost/strigid:active from the current checkout first

The upstream checkout ($REPO) is cloned/updated to the pinned
$STRIGID_VERSION tag before building; an existing image is rebuilt when it
does not report that version.
EOF
}

MODE="iq4"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -q4)
      MODE="q4"
      ;;
    -q8)
      MODE="q8"
      ;;
    --rebuild)
      REBUILD_IMAGE=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

ensure_repo() {
  command -v git >/dev/null 2>&1 || { echo "Error: git not found in PATH" >&2; exit 1; }
  if [ ! -d "$REPO" ]; then
    echo "Cloning $STRIGID_REPO_URL into $REPO..."
    mkdir -p "$(dirname "$REPO")"
    git clone "$STRIGID_REPO_URL" "$REPO"
  fi
  [ -d "$REPO/.git" ] || { echo "Error: $REPO exists but is not a git clone" >&2; exit 1; }
  if [ -n "$(git -C "$REPO" status --porcelain)" ]; then
    echo "Error: $REPO has uncommitted changes; clean it before updating to $STRIGID_VERSION" >&2
    exit 1
  fi
  echo "Fetching tags for $REPO from origin..."
  if ! GIT_TERMINAL_PROMPT=0 git -C "$REPO" fetch --tags --force origin; then
    echo "Warning: could not fetch tags from origin; trying local refs..." >&2
  fi
  echo "Resolving $STRIGID_VERSION in $REPO..."
  local target
  target="$(git -C "$REPO" rev-parse --verify "refs/tags/${STRIGID_VERSION}^{commit}" 2>/dev/null || true)"
  if [ -z "$target" ]; then
    target="$(git -C "$REPO" rev-parse --verify "${STRIGID_VERSION}^{commit}" 2>/dev/null || true)"
  fi
  [ -n "$target" ] || { echo "Error: ref '$STRIGID_VERSION' not found in $REPO" >&2; exit 1; }
  if [ "$(git -C "$REPO" rev-parse HEAD)" != "$target" ]; then
    echo "Checking out $STRIGID_VERSION in $REPO..."
    git -C "$REPO" checkout --detach "$target"
  fi
}

require_uvx() {
  command -v uvx >/dev/null 2>&1 || { echo "Error: uvx not found in PATH" >&2; exit 1; }
}

hf_download() {
  local repo="$1" revision="$2"
  shift 2
  require_uvx
  mkdir -p "$MODELS_DIR"
  uvx --from "huggingface_hub[cli]" hf download "$repo" \
    --revision "$revision" "$@" --local-dir "$MODELS_DIR"
}

verify_sha256() {
  local file="$1" expected="$2" actual path stamp_file stamp_key
  command -v sha256sum >/dev/null 2>&1 || { echo "Error: sha256sum not found in PATH" >&2; exit 1; }
  path="$MODELS_DIR/$file"
  [ -f "$path" ] || { echo "Error: missing $path" >&2; exit 1; }
  stamp_file="$MODELS_DIR/.strigid-verified-sha256"
  stamp_key="$file|$expected|$(stat -c '%s:%Y' "$path")"
  if [ -f "$stamp_file" ] && grep -Fxq "$stamp_key" "$stamp_file" 2>/dev/null; then
    return 0
  fi
  actual="$(sha256sum "$path" | awk '{print $1}')"
  if [ "$actual" != "$expected" ]; then
    echo "Error: SHA-256 mismatch for $path" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    exit 1
  fi
  printf '%s\n' "$stamp_key" >> "$stamp_file"
}

verify_checksums_file() {
  local sums="$MODELS_DIR/SHA256SUMS" expected name
  [ -f "$sums" ] || return 0
  while read -r expected name; do
    [ -n "$expected" ] || continue
    case "$expected" in \#*) continue ;; esac
    [ -n "$name" ] || continue
    verify_sha256 "$name" "$expected"
  done < "$sums"
}

podman_is_rootless() {
  [ "$("$PODMAN_BIN" info --format '{{.Host.Security.Rootless}}' 2>/dev/null || echo false)" = "true" ]
}

image_matches_version() {
  local version_output
  version_output="$("$PODMAN_BIN" run --rm --entrypoint /usr/local/bin/strigid "$IMAGE" --version 2>/dev/null || true)"
  printf '%s\n' "$version_output" | grep -Fq "strigid-${STRIGID_VERSION#v}"
}

ensure_image() {
  local need_build=0
  echo "Checking image $IMAGE for strigid-${STRIGID_VERSION#v}..."
  if [ "$REBUILD_IMAGE" = "1" ]; then
    need_build=1
  elif ! "$PODMAN_BIN" image exists "$IMAGE" >/dev/null 2>&1; then
    echo "Image $IMAGE not found; building $STRIGID_VERSION..."
    need_build=1
  elif ! image_matches_version; then
    echo "Image $IMAGE does not match $STRIGID_VERSION; rebuilding..."
    need_build=1
  elif ! "$PODMAN_BIN" run --rm --entrypoint /bin/sh "$IMAGE" \
      -c 'test -x /usr/local/bin/strigid-quantize-dense' >/dev/null 2>&1; then
    echo "Image $IMAGE lacks the bundled $STRIGID_VERSION strigid-quantize-dense tool; rebuilding..."
    need_build=1
  fi
  if [ "$need_build" -eq 1 ]; then
    "$PODMAN_BIN" build --network=host --memory=32g -t "$IMAGE" -f deploy/strix-halo/Containerfile .
    if ! image_matches_version; then
      echo "Error: built image $IMAGE does not report strigid-${STRIGID_VERSION#v}" >&2
      exit 1
    fi
  fi
}

ensure_q4_models() {
  local files=("$Q4_MODEL_SHARD_1" "$Q4_MODEL_SHARD_2" "$Q4_MTP_FILE" "$Q4_MMPROJ_FILE")
  local need_download=0 f
  for f in "${files[@]}"; do
    [ -f "$MODELS_DIR/$f" ] || need_download=1
  done
  if [ "$need_download" -eq 1 ]; then
    echo "Q4 models missing in $MODELS_DIR; downloading from $Q4_REPO..."
    hf_download "$Q4_REPO" "$Q4_REVISION" "${files[@]}"
  fi
  for f in "${files[@]}"; do
    [ -f "$MODELS_DIR/$f" ] || { echo "Error: missing $MODELS_DIR/$f after download" >&2; exit 1; }
  done
}

iq4_model_ready() {
  [ -f "$MODELS_DIR/$IQ4_MODEL" ] || return 1
  local bytes
  bytes="$(stat -c %s "$MODELS_DIR/$IQ4_MODEL" 2>/dev/null || echo 0)"
  [ "$bytes" -ge $((50 * 1024 * 1024 * 1024)) ]
}

ensure_iq4_source() {
  local files=("$MASTER_MODEL" "$MASTER_MMPROJ_FILE" "SHA256SUMS" "LICENSE.md")
  local need_download=0 f
  for f in "${files[@]}"; do
    [ -f "$MODELS_DIR/$f" ] || need_download=1
  done
  if [ "$need_download" -eq 1 ]; then
    echo "IQ4_NL source weights missing in $MODELS_DIR; downloading from $MASTER_REPO..."
    hf_download "$MASTER_REPO" "$MASTER_REVISION" "${files[@]}"
  fi
  echo "Verifying IQ4_NL source checksums (this can take a while)..."
  verify_sha256 "$MASTER_MODEL" "$MASTER_MODEL_SHA256"
  verify_sha256 "$MASTER_MMPROJ_FILE" "$MASTER_MMPROJ_SHA256"
  verify_checksums_file
}

ensure_iq4_model() {
  if iq4_model_ready; then
    return
  fi
  if [ -f "$MODELS_DIR/$IQ4_MODEL" ]; then
    echo "Removing incomplete $IQ4_MODEL from an earlier failed quantization..."
    rm -f "$MODELS_DIR/$IQ4_MODEL"
  fi

  local tmp_name="${IQ4_MODEL}.partial.$$"
  local tmp_model="$MODELS_DIR/$tmp_name"
  local user_args=()
  if podman_is_rootless; then
    user_args=(--userns=keep-id --user "$(id -u):$(id -g)")
  else
    user_args=(--user "$(id -u):$(id -g)")
  fi

  rm -f "$tmp_model" "${tmp_model}.part"
  echo "Quantizing $MASTER_MODEL to Aggressive IQ4_NL mixed-dense (this can take a while)..."
  if ! "$PODMAN_BIN" run --rm --memory=32g \
    "${user_args[@]}" \
    -e HOME=/tmp \
    -v "${MODELS_DIR}:/models" \
    --entrypoint /usr/local/bin/strigid-quantize-dense \
    "$IMAGE" \
    --preset aggressive \
    --in "/models/$MASTER_MODEL" \
    --out "/models/$tmp_name"; then
    rm -f "$tmp_model" "${tmp_model}.part"
    echo "Error: strigid-quantize-dense failed" >&2
    exit 1
  fi
  mv -f "$tmp_model" "$MODELS_DIR/$IQ4_MODEL"
}

ensure_llama_quantize() {
  local bin="$LLAMA_DIR/build/bin/llama-quantize"
  if [ -x "$bin" ]; then
    return
  fi

  local tool
  for tool in git cmake c++; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Error: $tool is required to build llama-quantize" >&2; exit 1; }
  done

  if [ -d "$LLAMA_DIR" ] && [ ! -d "$LLAMA_DIR/.git" ]; then
    echo "Error: $LLAMA_DIR exists but is not a git clone" >&2
    exit 1
  fi
  if [ ! -d "$LLAMA_DIR/.git" ]; then
    echo "Cloning llama.cpp for llama-quantize into $LLAMA_DIR..."
    mkdir -p "$(dirname "$LLAMA_DIR")"
    git clone "$LLAMA_REPO" "$LLAMA_DIR"
  fi

  git -C "$LLAMA_DIR" checkout "$LLAMA_COMMIT"
  cmake -S "$LLAMA_DIR" -B "$LLAMA_DIR/build" -DCMAKE_BUILD_TYPE=Release
  cmake --build "$LLAMA_DIR/build" --target llama-quantize -j"$(nproc)"
  [ -x "$bin" ] || { echo "Error: llama-quantize was not built at $bin" >&2; exit 1; }
}

q8_model_ready() {
  [ -f "$MODELS_DIR/$Q8_MODEL" ] || return 1
  local bytes
  bytes="$(stat -c %s "$MODELS_DIR/$Q8_MODEL" 2>/dev/null || echo 0)"
  [ "$bytes" -ge $((50 * 1024 * 1024 * 1024)) ]
}

ensure_q8_models() {
  local downloaded=0 tmp_model
  if ! q8_model_ready; then
    if [ -f "$MODELS_DIR/$Q8_MODEL" ]; then
      echo "Removing incomplete $Q8_MODEL from an earlier failed quantization..."
      rm -f "$MODELS_DIR/$Q8_MODEL"
    fi
    if [ ! -f "$MODELS_DIR/$MASTER_MODEL" ]; then
      echo "Q8 source model missing in $MODELS_DIR; downloading from $MASTER_REPO..."
      hf_download "$MASTER_REPO" "$MASTER_REVISION" "$MASTER_MODEL" "SHA256SUMS" "LICENSE.md"
      downloaded=1
    fi
    if [ ! -f "$MODELS_DIR/$MASTER_MMPROJ_FILE" ]; then
      echo "Q8 mmproj missing in $MODELS_DIR; downloading from $MASTER_REPO..."
      hf_download "$MASTER_REPO" "$MASTER_REVISION" "$MASTER_MMPROJ_FILE" "SHA256SUMS" "LICENSE.md"
      downloaded=1
    fi

    verify_sha256 "$MASTER_MODEL" "$MASTER_MODEL_SHA256"
    verify_sha256 "$MASTER_MMPROJ_FILE" "$MASTER_MMPROJ_SHA256"
    if [ "$downloaded" -eq 1 ]; then
      verify_checksums_file
    fi
    ensure_llama_quantize
    tmp_model="$MODELS_DIR/${Q8_MODEL}.partial.$$"
    rm -f "$tmp_model"
    echo "Quantizing $MASTER_MODEL to Q8_0 dense/shared/MTP, keeping MXFP4 experts (this can take a while)..."
    if ! "$LLAMA_DIR/build/bin/llama-quantize" \
      --tensor-type 'exps\.weight=mxfp4' \
      --tensor-type 'hc_.*_mix\.weight=f32' \
      --tensor-type 'indexer\.proj\.weight=f32' \
      "$MODELS_DIR/$MASTER_MODEL" \
      "$tmp_model" \
      Q8_0; then
      rm -f "$tmp_model"
      echo "Error: llama-quantize failed" >&2
      exit 1
    fi
    mv -f "$tmp_model" "$MODELS_DIR/$Q8_MODEL"
  elif [ ! -f "$MODELS_DIR/$MASTER_MMPROJ_FILE" ]; then
    echo "Q8 mmproj missing in $MODELS_DIR; downloading from $MASTER_REPO..."
    hf_download "$MASTER_REPO" "$MASTER_REVISION" "$MASTER_MMPROJ_FILE" "SHA256SUMS" "LICENSE.md"
    verify_sha256 "$MASTER_MMPROJ_FILE" "$MASTER_MMPROJ_SHA256"
    verify_checksums_file
  fi

  q8_model_ready || { echo "Error: missing or incomplete $MODELS_DIR/$Q8_MODEL after quantization" >&2; exit 1; }
  [ -f "$MODELS_DIR/$MASTER_MMPROJ_FILE" ] || { echo "Error: missing $MODELS_DIR/$MASTER_MMPROJ_FILE" >&2; exit 1; }
}

ensure_repo
cd "$REPO"

case "$MODE" in
  iq4)
    ensure_iq4_source
    ensure_image
    ensure_iq4_model
    iq4_model_ready || { echo "Error: missing or incomplete $MODELS_DIR/$IQ4_MODEL after quantization" >&2; exit 1; }
    [ -f "$MODELS_DIR/$MASTER_MMPROJ_FILE" ] || { echo "Error: missing $MODELS_DIR/$MASTER_MMPROJ_FILE" >&2; exit 1; }
    MODEL_ARGS=(
      --model "/models/$IQ4_MODEL"
      --mmproj "/models/$MASTER_MMPROJ_FILE"
    )
    ;;
  q4)
    ensure_q4_models
    ensure_image
    MODEL_ARGS=(
      --model "/models/$Q4_MODEL_SHARD_1"
      --mtp-model "/models/$Q4_MTP_FILE"
      --mmproj "/models/$Q4_MMPROJ_FILE"
    )
    ;;
  q8)
    ensure_q8_models
    ensure_image
    MODEL_ARGS=(
      --model "/models/$Q8_MODEL"
      --mmproj "/models/$MASTER_MMPROJ_FILE"
    )
    ;;
esac

LATEST_IMAGE_ID="$("$PODMAN_BIN" image inspect -f '{{.Id}}' "$IMAGE")"

if "$PODMAN_BIN" container exists "$NAME"; then
  CURRENT_VARIANT="$("$PODMAN_BIN" inspect -f '{{index .Config.Labels "strigid.variant"}}' "$NAME" 2>/dev/null || true)"
  CURRENT_IMAGE_ID="$("$PODMAN_BIN" inspect -f '{{.Image}}' "$NAME" 2>/dev/null || true)"
  RUNNING="$("$PODMAN_BIN" inspect -f '{{.State.Running}}' "$NAME")"
  if [ "$CURRENT_VARIANT" != "$MODE" ]; then
    echo "Container $NAME uses variant '${CURRENT_VARIANT:-unknown}'; recreating for '$MODE'..."
    "$PODMAN_BIN" rm -f "$NAME" >/dev/null
  elif [ "$CURRENT_IMAGE_ID" != "$LATEST_IMAGE_ID" ]; then
    echo "Container $NAME uses an older image; recreating with the current $IMAGE..."
    "$PODMAN_BIN" rm -f "$NAME" >/dev/null
  elif [ "$RUNNING" != "true" ]; then
    echo "Removing stopped container $NAME so it is recreated with the current settings..."
    "$PODMAN_BIN" rm "$NAME" >/dev/null
  fi
fi

if ! "$PODMAN_BIN" container exists "$NAME"; then
  GROUP_ARGS=()
  RUNTIME_ARGS=()
  if podman_is_rootless; then
    command -v crun >/dev/null 2>&1 || {
      echo "Error: crun is required for rootless GPU access (--group-add keep-groups)" >&2
      exit 1
    }
    GROUP_ARGS=(--userns=keep-id --group-add keep-groups)
    RUNTIME_ARGS=(--runtime crun)
  else
    RENDER_GID="$(getent group render 2>/dev/null | cut -d: -f3 || true)"
    VIDEO_GID="$(getent group video 2>/dev/null | cut -d: -f3 || true)"
    if [ -n "$RENDER_GID" ]; then
      GROUP_ARGS+=(--group-add "$RENDER_GID")
    fi
    if [ -n "$VIDEO_GID" ]; then
      GROUP_ARGS+=(--group-add "$VIDEO_GID")
    fi
  fi

  ENV_ARGS=(
    -e HOME=/tmp
    -e STRIGID_ACCEPT_ANY_MODEL=1
    -e STRIGID_THINKING_ANSWER_ROOM=1024
    -e STRIGID_NEMOCHONK_MEDIUM_EFFORT=low
    -e STRIGID_NEMOCHONK_DEFAULT_EFFORT=low
  )
  if [ -f "$MODELS_DIR/nemochonk.sngram" ]; then
    ENV_ARGS+=(-e STRIGID_NGRAM_PATH=/models/nemochonk.sngram)
  fi

  "$PODMAN_BIN" create --name "$NAME" \
    --label "strigid.variant=$MODE" \
    --device /dev/kfd --device /dev/dri --ipc=host --ulimit memlock=-1:-1 \
    "${RUNTIME_ARGS[@]}" \
    "${GROUP_ARGS[@]}" \
    -p "${HOST_IP}:${PORT}:8000" \
    -v "${MODELS_DIR}:/models:ro" \
    "${ENV_ARGS[@]}" \
    "$IMAGE" \
    serve --host 0.0.0.0 --port 8000 --sessions "$SESSIONS" --max-request-bytes 33554432 \
    llm "${MODEL_ARGS[@]}" \
        --served-model-name nemochonk-nano-95b-a7b \
        --accept-any-model --context "$CONTEXT" --max-tokens 32768 \
        --reasoning-budget 2048 --thinking-answer-room 1024 \
        --cache-ram-bytes "$CACHE_RAM_BYTES" --speculative mtp
fi

if [ "$("$PODMAN_BIN" inspect -f '{{.State.Running}}' "$NAME")" != "true" ]; then
  "$PODMAN_BIN" start "$NAME" >/dev/null
fi

echo "Waiting for Strigid at http://${HOST_IP}:${PORT} (variant $MODE) ..."
ready=0
for _ in $(seq 1 120); do
  if [ "$("$PODMAN_BIN" inspect -f '{{.State.Running}}' "$NAME")" != "true" ]; then
    echo "Error: container $NAME exited during startup. Last logs:" >&2
    "$PODMAN_BIN" logs --tail 80 "$NAME" >&2 || true
    exit 1
  fi
  if curl -fsS --max-time 2 "http://${HOST_IP}:${PORT}/health" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
if [ "$ready" -ne 1 ]; then
  echo "Error: Strigid did not become healthy in time. Last logs:" >&2
  "$PODMAN_BIN" logs --tail 80 "$NAME" >&2 || true
  exit 1
fi

echo "Strigid is running at http://${HOST_IP}:${PORT} (model nemochonk-nano-95b-a7b, variant $MODE)"
echo "Following container logs (Ctrl-C detaches; the container keeps running)..."
"$PODMAN_BIN" logs -f "$NAME"
