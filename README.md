# Mistral 5 Nano 95B-A7B on Strigid

Convenience runner for serving **NemoChonk-Nano-95B-A7B-Preview** (Mistral 5 Nano 95B-A7B) with [Strigid](https://github.com/strigid-ai/strigid) `v0.8.0` in Podman on AMD Strix Halo (`gfx1151`).

`run.sh` clones/updates Strigid at the pinned tag, builds the `localhost/strigid:active` image when needed, downloads and quantizes the selected model variant, and starts (or recreates) the `strigid` container.

## Requirements

- AMD Strix Halo host with `/dev/kfd` and `/dev/dri`
- Linux with Podman
- User in the `render` and `video` groups for GPU device access (e.g. `sudo usermod -aG render,video "$USER"`, then log in again)
- `crun` OCI runtime for rootless Podman (`sudo apt install crun`); the script selects `crun` automatically for rootless containers so `--group-add keep-groups` preserves GPU device access. Rootful Podman does not need `crun`.
- `git`, `curl`
- `uvx` (used to download weights from Hugging Face)
- For `-q8` only: `cmake` and a C++ compiler

The model weights are downloaded automatically into `$HOME/models/strigid` (or `STRIGID_MODELS_DIR`) on first run.

## Usage

```bash
./run.sh            # default: Aggressive IQ4_NL mixed-dense + embedded MTP
./run.sh --rebuild  # force an image rebuild from the pinned checkout
./run.sh -q4        # Unsloth UD-Q4_K_XL + Q8_0 MTP sidecar
./run.sh -q8        # Legacy Q8_0 dense conversion via llama-quantize
./run.sh --help
```

| Mode | Model | Notes |
| --- | --- | --- |
| default | `NemoChonk-Nano-95B-A7B-Preview-MXFP4-IQ4NL-Aggressive-MTP.gguf` | Recommended. Downloads the MXFP4 master and quantizes it with `strigid-quantize-dense --preset aggressive`. |
| `-q4` | Unsloth `UD-Q4_K_XL` shards + `mtp-NemoChonk-Nano-95B-A7B-Preview-Q8_0.gguf` | Direct download, no quantization. |
| `-q8` | `NemoChonk-Nano-95B-A7B-Preview-MXFP4-Q8_0-MTP.gguf` | Legacy Q8_0 conversion; builds `llama-quantize` in `$HOME/.cache/strigid-llama.cpp`. |

When the container is created it serves the OpenAI-compatible API at:

```
http://192.168.1.190:8000
```

Health check: `http://192.168.1.190:8000/health`

The served model name is `nemochonk-nano-95b-a7b`. The script waits for `/health` and then follows the container logs.

## Configuration

All settings can be overridden with environment variables:

| Variable | Default | Description |
| --- | --- | --- |
| `STRIGID_REPO` | `/home/ivanrocha/github/strigid` | Local upstream checkout (cloned if missing, detached to `STRIGID_VERSION`). |
| `STRIGID_VERSION` | `v0.8.0` | Pinned upstream tag to build. |
| `STRIGID_REPO_URL` | `https://github.com/strigid-ai/strigid.git` | Upstream clone URL. |
| `STRIGID_MODELS_DIR` | `$HOME/models/strigid` | Weights directory (mounted at `/models`). |
| `STRIGID_IMAGE` | `localhost/strigid:active` | Podman image tag. |
| `STRIGID_CONTAINER` | `strigid` | Container name. |
| `STRIGID_HOST` | `192.168.1.190` | Host IP for the published port. |
| `STRIGID_PORT` | `8000` | Host port. |
| `STRIGID_SESSIONS` | `1` | Concurrent sessions (`--sessions`). |
| `STRIGID_CONTEXT` | `1048576` | Context length (`--context`). |
| `STRIGID_CACHE_RAM_BYTES` | `17179869184` | Host RAM prompt cache (16 GiB). |
| `STRIGID_REBUILD_IMAGE` | `0` | Set to `1` to force an image rebuild. |
| `PODMAN_BIN` | `podman` | Podman executable. |

An existing `localhost/strigid:active` image is rebuilt automatically when it does not report the pinned Strigid version. If the container exists with a different mode variant or an older image, it is recreated.

Rootless containers are created with `--runtime crun --userns=keep-id --group-add keep-groups` so the host `render`/`video` group access is retained. Inside such a container `/dev/kfd` may still appear owned by `nobody:nogroup`; that is expected and does not affect device access.

## License

Licensed under the [MIT + No Claude License (MITNC-1.0)](LICENSE) — see [the-shop/mitnc](https://github.com/the-shop/mitnc) for the license text and background.
