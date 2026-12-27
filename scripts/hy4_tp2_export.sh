#!/bin/bash
# Build the Hy4.1-flash Flare TP=2 core on a rented 2x RTX PRO 6000 host.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential cmake ninja-build pkg-config \
  protobuf-compiler libssl-dev python3-dev python3-venv liburing-dev curl ca-certificates \
  unzip zstd rsync git >/dev/null
curl -LsSf https://astral.sh/uv/install.sh | sh
curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal >/dev/null
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
cd /workspace/recipes
echo "== uv sync =="
uv sync --extra test 2>&1 | tail -3
echo "== patch b12x loader (io_uring is refused in the container) =="
SITE=$(.venv/bin/python -c "import sysconfig; print(sysconfig.get_paths()['purelib'])")
patch -p1 -d "$SITE" < scripts/b12x-bounce-pread.patch
echo "== patch b12x varlen attention (symbolic plan handles) =="
patch -p1 -d "$SITE" < scripts/b12x-varlen-symbolic-handle.patch
echo "== signing identity =="
mkdir -p "$HOME/.config/flare/signing/aexol"
base64 -d /workspace/pub.b64 > "$HOME/.config/flare/signing/aexol/publisher.json"
base64 -d /workspace/key.b64 > "$HOME/.config/flare/signing/aexol/signing-key.pem"
chmod 600 "$HOME/.config/flare/signing/aexol/signing-key.pem"
cat > "$HOME/.config/flare/config.toml" <<TOML
[publishing]
signing_key = "$HOME/.config/flare/signing/aexol/signing-key.pem"
namespace = "aexol"
official_source = "https://huggingface.co/aexol/Hy4.1-flash-NVFP4-FLARE-TP2"
TOML
export HF_HOME=/workspace/hf
echo "== export =="
uv run --no-sync ignition export timbuksu/Hy4.1-flash-NVFP4-FLARE-src@1aa47c201b41311fb0c8af4eb3c8c091347d48c0 \
  --gpus 0,1 --max-concurrency 8 --verbose 2>&1 | tail -80
echo "== done =="
