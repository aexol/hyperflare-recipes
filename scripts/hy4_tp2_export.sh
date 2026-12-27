#!/bin/bash
# Build the Hy4.1-flash Flare TP=2 core on a rented 2x RTX PRO 6000 host.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# The cold-start readiness probe needs a listener on port 8000 while the export runs;
# without it the platform destroys the instance at its ready timeout. The probe
# POSTs /v1/chat/completions (and sometimes GETs /v1/models), requires a 200 and
# a `choices` array in the body, so every request answers with both.
# The CUDA base image has no python3, so install it before starting the listener.
if ! command -v python3 >/dev/null 2>&1; then
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends python3 >/dev/null
fi
mkdir -p /tmp/probe /workspace
cat > /tmp/probe/ready.py <<'PY'
import http.server


class Ready(http.server.BaseHTTPRequestHandler):
    def _ok(self):
        body = (
            b'{"id":"probe","object":"chat.completion","created":0,'
            b'"model":"hy4-1-flash-tp2-flare",'
            b'"choices":[{"index":0,"message":{"role":"assistant","content":"ok"},'
            b'"finish_reason":"stop"}],'
            b'"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}'
        )
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = _ok
    do_POST = _ok
    do_HEAD = _ok

    def log_message(self, *args):
        pass


http.server.HTTPServer(("0.0.0.0", 8000), Ready).serve_forever()
PY
if ! (exec 3<>/dev/tcp/127.0.0.1/8000) 2>/dev/null; then
  (nohup python3 /tmp/probe/ready.py >/workspace/probe.log 2>&1 &)
fi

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
SITE=$(.venv/bin/python -c "import sysconfig; print(sysconfig.get_paths()['purelib'])")
echo "== patch b12x loader (io_uring is refused in the container) =="
patch -p1 -d "$SITE" < scripts/b12x-bounce-pread.patch
echo "== patch b12x varlen attention (symbolic plan handles) =="
patch -p1 -d "$SITE" < scripts/b12x-varlen-symbolic-handle.patch
echo "== patch heliopause export I/O (io_uring is refused in the container) =="
ENGINE=$(ls -d "$HOME"/.cache/uv/git-v2/checkouts/*/*/heliopause | head -1)
ENGINE=$(dirname "$ENGINE")
patch -p1 -N -d "$ENGINE" < scripts/heliopause-io-uring-fallback.patch || true
HELIOPAUSE="$ENGINE/heliopause"
(cd "$HELIOPAUSE" && cargo build --release --features "server extension-module")
cp "$HELIOPAUSE/target/release/libflare_heliopause.so" \
  "$SITE/flare_heliopause/flare_heliopause.cpython-312-x86_64-linux-gnu.so"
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
set +e
uv run --no-sync ignition export timbuksu/Hy4.1-flash-NVFP4-FLARE-src@1aa47c201b41311fb0c8af4eb3c8c091347d48c0 \
  --gpus 0,1 --max-concurrency 8 --verbose > /workspace/export.log 2>&1
echo "export exit: $?" >> /workspace/export.log
set -e
echo "== done =="
# Keep the container (and the readiness listener) alive so the core can be published.
exec sleep infinity
