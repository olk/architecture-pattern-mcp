# INSTALL — deployment runbook for AI agents

Step-by-step instructions for an AI agent (Claude Code, Codex, OpenCode, …)
to install **architecture-pattern-mcp** on the Linux host the agent runs on.
All steps are non-interactive: files are written with heredocs, every step has
a verification command with its expected output. Run commands from the repo
root unless noted. Scope: a pre-provisioned Linux host — this runbook verifies
but does not install system packages (Docker Engine + Compose plugin, NVIDIA
driver + Container Toolkit for the GPU lane). A bare host stops at section 0
with the exact missing piece named.

```bash
# Bootstrap: clone the repo (skip when this file is already on disk).
command -v git >/dev/null || { echo "ERROR: missing required tool: git — install it first"; exit 1; }
git clone https://github.com/olk/architecture-pattern-mcp
cd architecture-pattern-mcp
test -f INSTALL.md && echo "repo clone: OK"
```

Human-oriented background: [README.md](README.md) (configuration reference,
MCP client setup) and [systemd/README.md](systemd/README.md) (systemd
deep-dive, troubleshooting).

## What gets installed

| Component | Image (Docker Hub — public registry) | Role |
|---|---|---|
| MCP server | `olkowa/architecture-pattern-mcp` | Tool server, streamable-http on container port 8050 |
| TEI embedder | `olkowa/pattern-tei-embed-gpu` | Qwen3-Embedding-0.6B sidecar; required for retrieval (CUDA, sm_61 minimum) |
| TEI reranker | `olkowa/pattern-tei-rerank-gpu` | Reranker sidecar (`gte-reranker-modernbert-base`); required for retrieval (CUDA, sm_61 minimum) |

Tags: `latest` plus a pinned release tag per image — the same version tag for
all three (the release process pushes the `-gpu` TEI pair with the MCP
version; A1/B0/B1 resolve it from `pyproject.toml`, falling back to `latest`).
Only `-gpu` is published; the `-cpu` pair is a local build
(`make docker-build-tei-cpu`). `-gpu` needs an NVIDIA GPU with sm_61 minimum
(sm_60 and below unsupported; sm_61 is the only hardware tested). GHCR mirrors
of these images are not anonymously pullable — use Docker Hub. Images are
**linux/amd64 only** (section 0 checks `uname -m`); on arm64 hosts build
locally instead: `make docker-build-all`.

Pick exactly ONE path:

| | Path A — Compose stack | Path B — systemd stack |
|---|---|---|
| Use when | evaluating / developing; no sudo available | persistent host service, starts at boot |
| Needs root | no (Docker group membership only) | yes (`sudo`) |
| Host port | 8820 | 8810 |
| TEI sidecars | own copies inside the compose project | shared `pattern-tei-infra` stack |
| Survives reboot | no (manual `up -d`) | yes (systemd unit) |

Both paths can run concurrently (distinct container names and ports).

## 0. Preconditions (both paths)

```bash
test -f docker/docker-compose.yml && echo "repo clone: OK"   # run from the repo root (see Bootstrap above)
test "$(uname -m)" = x86_64 && echo "arch amd64: OK" || echo "WARN: $(uname -m) is not amd64 — published images are linux/amd64 only; build locally (make docker-build-all)"
for cmd in docker git curl python3 make timeout; do command -v "$cmd" >/dev/null || { echo "ERROR: missing required tool: $cmd — install it first"; exit 1; }; done && echo "tools: OK"
docker compose version --short | awk -F. '{ exit !(($1 > 2) || ($1 == 2 && $2 >= 20)) }' && echo "compose >= 2.20: OK" || { echo "ERROR: docker compose >= v2.20 required"; exit 1; }
id -nG | tr ' ' '\n' | grep -qx docker && echo "docker group: OK" || { echo "ERROR: user $(id -un) not in docker group (fix: sudo usermod -aG docker $(id -un), then re-login)"; exit 1; }
DOCKER_ROOT=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo /var/lib/docker)
test "$(df --output=avail -B1G "$DOCKER_ROOT" 2>/dev/null | tail -1 | tr -cd '0-9')" -ge 15 && echo "disk >= 15 GB: OK" || { echo "ERROR: need >= 15 GB free under $DOCKER_ROOT (MCP ~0.3 GB, TEI ~14 GB)"; exit 1; }
# Lane selection: the GPU pair needs max compute_cap >= 6.1 AND the CDI spec;
# anything else routes to the CPU lane (build the -cpu pair; overlay / COMPOSE_FILE).
LANE=cpu
if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then
  nvidia-smi --query-gpu=name,compute_cap --format=csv
  if nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | awk -F. '{v=$1*10+$2} v>m{m=v} END{exit !(m>=61)}' \
     && test -f /var/run/cdi/nvidia.yaml; then
    LANE=gpu && echo "CDI: OK"
  else
    echo "GPU present but unusable here (need max compute_cap >= 6.1 AND /var/run/cdi/nvidia.yaml from the NVIDIA Container Toolkit in CDI mode)"
  fi
fi
echo "lane: $LANE"
test "$LANE" = gpu || echo "follow the CPU-only notes in Path A/B"
test -n "${OPENCODE_API_KEY:-}" && echo "OPENCODE_API_KEY: set" || echo "WARN: OPENCODE_API_KEY not exported — A2/B2 refuse placeholders, so export the real key first"
```

For Path B additionally (non-interactive sudo + systemd required):

```bash
sudo -n true 2>/dev/null && echo "sudo non-interactive: OK" || { echo "ERROR: Path B needs passwordless sudo (sudo -n true failed)"; exit 1; }
systemctl is-system-running | grep -Eq '^(running|degraded)$' && echo "systemd: OK" || { echo "ERROR: systemd not running — Path B needs a systemd host"; exit 1; }
```

The deployed stack defaults to **Muse Spark 1.3 Contributor** via the OpenCode Go
gateway (OpenAI-compatible chat completions): export the key the gateway issued
(`OPENCODE_API_KEY=sk-...`) before A2/B2. To use another provider (OpenAI,
DeepSeek, Ollama, …) see
[Switching the generator LLM](#switching-the-generator-llm) — the install steps below stay the same.

## Path A — Compose stack (repo clone, no build, no root)

`docker/docker-compose.yml` pulls Hub images (no `build:` sections). Images are
parameterized (`MCP_IMAGE`, `TEI_IMAGE`, `TEI_RERANK_IMAGE`; the CPU overlay
adds `TEI_IMAGE_CPU`, `TEI_RERANK_IMAGE_CPU`) and secrets come from an env file.

```bash
# A1. Resolve the MCP release version and pull the images. The TEI images
#     carry the same version tag as the MCP server.
VERSION=$(grep -m 1 '^version' pyproject.toml | sed -E 's/.*"([^"]+)".*/\1/')
test -n "${VERSION:-}" || { echo "ERROR: could not parse version from pyproject.toml"; exit 1; }
PULL_TAG="${VERSION}"
for img in olkowa/architecture-pattern-mcp olkowa/pattern-tei-embed-gpu olkowa/pattern-tei-rerank-gpu; do
  docker pull "${img}:${PULL_TAG}" || PULL_FAILED=1
done
if [ "${PULL_FAILED:-0}" = 1 ]; then   # tag not published yet → retry with latest
  echo "tag ${VERSION} missing on the Hub; retrying with latest"
  PULL_TAG="latest"
  for img in olkowa/architecture-pattern-mcp olkowa/pattern-tei-embed-gpu olkowa/pattern-tei-rerank-gpu; do
    docker pull "${img}:${PULL_TAG}" || { echo "ERROR: Hub has no usable tag for ${img}; build locally (make docker-build-all) — A2 auto-detects the local tags"; exit 1; }
  done
fi
echo "pulled tag: ${PULL_TAG}"

# A2. Write the env file next to the compose file (compose interpolation source).
#     Resolves Hub refs (A1's pull) or local-build refs (make docker-build-all)
#     by inspecting what is actually present — no cross-step shell state needed.
#     Fails fast when the key is missing — a placeholder key would deploy a stack
#     whose design calls fail with 401 while the A6 probe still passes.
: "${OPENCODE_API_KEY:?ERROR: export OPENCODE_API_KEY='sk-...' (the OpenCode Go gateway key) before running A2}"
VERSION=$(grep -m 1 '^version' pyproject.toml | sed -E 's/.*"([^"]+)".*/\1/')
TAG=""
for cand in "${PULL_TAG:-$VERSION}" latest; do
  docker image inspect "olkowa/architecture-pattern-mcp:${cand}" >/dev/null 2>&1 && { TAG="$cand"; break; }
done
if [ -n "$TAG" ]; then
  echo "A2 tag source: Hub (${TAG})"
  MCP_IMAGE="olkowa/architecture-pattern-mcp:${TAG}"; TEI_IMAGE="olkowa/pattern-tei-embed-gpu:${TAG}"; TEI_RERANK_IMAGE="olkowa/pattern-tei-rerank-gpu:${TAG}"
elif docker image inspect architecture-pattern-mcp:latest >/dev/null 2>&1 \
  && docker image inspect architecture-pattern-tei-embed-gpu:latest >/dev/null 2>&1 \
  && docker image inspect architecture-pattern-tei-rerank-gpu:latest >/dev/null 2>&1; then
  echo "A2 tag source: local build"
  MCP_IMAGE="architecture-pattern-mcp:latest"; TEI_IMAGE="architecture-pattern-tei-embed-gpu:latest"; TEI_RERANK_IMAGE="architecture-pattern-tei-rerank-gpu:latest"
else
  echo "ERROR: no Hub pull (A1) and no complete local build (make docker-build-all)"; exit 1
fi
cat > docker/.env <<EOF
MCP_IMAGE=${MCP_IMAGE}
TEI_IMAGE=${TEI_IMAGE}
TEI_RERANK_IMAGE=${TEI_RERANK_IMAGE}
OPENCODE_API_KEY=${OPENCODE_API_KEY}
EOF
chmod 600 docker/.env
test "$(grep -c . docker/.env)" = 4 && echo "docker/.env: OK (4 lines, 600)"

# A3. Sanity check: interpolation resolved (expect 3 image: lines — Hub refs,
#     or local-build refs when A1 fell back to make docker-build-all).
docker compose --env-file docker/.env -f docker/docker-compose.yml config | grep 'image:'
test "$(docker compose --env-file docker/.env -f docker/docker-compose.yml config | grep -c 'image:')" = 3 && echo "A3 images: OK"

# A4. Start (fails fast when host port 8820 is already bound). TEI sidecars
#     cold-start model weights; first start takes ~2 min. --wait gates on
#     all three healthchecks instead of a blind sleep.
ss -ltn 2>/dev/null | grep -q ':8820 ' && { echo "ERROR: host port 8820 already bound"; exit 1; } || echo "port 8820: free"
# GPU-lane guard (section 0 selected the lane; re-checked here — sm_60 or CDI-less
# hosts must run the CPU-lane block below instead of this up command).
nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | awk -F. '{v=$1*10+$2} v>m{m=v} END{exit !(m>=61)}' \
  && test -f /var/run/cdi/nvidia.yaml \
  || { echo "ERROR: GPU lane needs max compute_cap >= 6.1 AND /var/run/cdi/nvidia.yaml — run the CPU-lane block instead"; exit 1; }
docker compose --env-file docker/.env -f docker/docker-compose.yml up -d --wait --wait-timeout 300 && echo "A4 up: OK (all healthy)"

# A5. Confirm all three report "healthy" (up --wait already gated on this;
#     re-check directly so a flapping container is caught).
docker inspect -f '{{.Name}} {{.State.Health.Status}}' \
  architecture-pattern-tei-embed-dev architecture-pattern-tei-rerank-dev architecture-pattern-mcp-dev

# A6. Probe the MCP endpoint — must print 200 then OK.
#     (GET /health is 404 by design; the JSON-RPC initialize POST is the probe.
#     This does NOT touch the generator LLM — a wrong key still returns 200 here
#     and fails later at design time; prove the key with the B4 smoke test,
#     pointed at this path's port: ARCHITECTURE_CLIENT_URL=http://localhost:8820/mcp
#     uv run python examples/architecture_client.py --tool analyze)
test "$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://localhost:8820/mcp" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"probe","version":"0.0.0"}},"id":1}')" = 200 && echo "A6 endpoint: 200 OK"
```

CPU-only hosts (lane selected in section 0): build the `-cpu` pair once, then
run A2–A4 with the CPU overlay. The overlay switches the TEI images to
`TEI_IMAGE_CPU`/`TEI_RERANK_IMAGE_CPU` (defaults are the local `-cpu` build
tags) and drops the CDI GPU reservation — same models, shared
embedding-index cache:

```bash
make docker-build-tei-cpu   # once; ~14 GB, several minutes
# A2 additions for the CPU lane (run AFTER A2; appends to the env file A2 created):
cat >> docker/.env <<EOF
TEI_IMAGE_CPU=architecture-pattern-tei-embed-cpu:latest
TEI_RERANK_IMAGE_CPU=architecture-pattern-tei-rerank-cpu:latest
EOF
# A3/A4 with the overlay merged (TEI cold start on CPU is slower):
docker compose --env-file docker/.env -f docker/docker-compose.yml -f docker/docker-compose.cpu.yml config | grep 'image:'
docker compose --env-file docker/.env -f docker/docker-compose.yml -f docker/docker-compose.cpu.yml up -d --wait --wait-timeout 600 && echo "A4 up: OK (all healthy)"
```

Installed endpoint: `http://localhost:8820/mcp` (streamable-http).

Stop / remove the stack (append `-f docker/docker-compose.cpu.yml` after the
base `-f` when on the CPU lane):

```bash
docker compose --env-file docker/.env -f docker/docker-compose.yml down
# Keep docker/.env (holds OPENCODE_API_KEY); re-run A4 to restart.
```

Config in Path A is the repo file `config/config.json` (mounted at
`/app/config`). After editing it, validate and restart the server container:

```bash
python3 -m json.tool config/config.json > /dev/null && echo "config JSON: OK"
docker compose --env-file docker/.env -f docker/docker-compose.yml restart architecture-pattern-mcp
```

## Path B — systemd stack (persistent, sudo required)

Layout on the host:

| Path | Content |
|---|---|
| `/etc/pattern-tei-infra/` | TEI compose (from the `pattern-tei-infra` repo) |
| `/etc/systemd/system/pattern-tei-infra.service` | TEI stack unit |
| `/etc/architecture-pattern-mcp/` | MCP compose + `.env` |
| `/etc/architecture-pattern-mcp/config/config.json` | MCP configuration |
| `/etc/systemd/system/architecture-pattern-mcp.service` | MCP stack unit |

Run all steps as the user that will own the services (must be in the `docker`
group; never as root — the `SVC_USER` definition below resolves the invoking
user even when a step is prefixed with `sudo`). Both unit templates hardcode
`User=graemer` (the author's username) — the `sed` below substitutes the
invoking user and the `grep` after it verifies the substitution.

### B0 — shared TEI infra (prerequisite, once)

```bash
# Idempotency gate: a healthy shared infra needs no reinstall (this stack is
# shared with the sibling agent/design/blockchain-pattern-mcp servers).
if [ "$(docker inspect -f '{{.State.Health.Status}}' pattern-tei-embed pattern-tei-rerank 2>/dev/null | grep -c healthy)" = 2 ]; then
  echo "B0: shared TEI infra already healthy — skipping to B1."
else
VERSION=$(grep -m 1 '^version' pyproject.toml | sed -E 's/.*"([^"]+)".*/\1/')   # TEI images carry the MCP release tag
test -n "${VERSION:-}" || { echo "ERROR: could not parse version from pyproject.toml"; exit 1; }
SVC_USER="${SUDO_USER:-${USER:-$(id -un)}}"
rm -rf /tmp/pattern-tei-infra   # idempotent re-clone (a retry must not fail on an existing dir)
# The infra repo has no tags (only branch main): pin the branch explicitly and
# record the exact commit SHA into the install for provenance.
git clone --depth 1 --branch main https://github.com/olk/pattern-tei-infra /tmp/pattern-tei-infra
git -C /tmp/pattern-tei-infra rev-parse HEAD
test -f /tmp/pattern-tei-infra/docker-compose.yml || { echo "ERROR: infra repo has no docker-compose.yml at its root"; exit 1; }
test -f /tmp/pattern-tei-infra/pattern-tei-infra.service || { echo "ERROR: infra repo has no pattern-tei-infra.service at its root"; exit 1; }
grep -q '^User=graemer$' /tmp/pattern-tei-infra/pattern-tei-infra.service || { echo "ERROR: infra unit template no longer contains User=graemer; inspect before sed"; exit 1; }

# Pull Hub images (VERSION, else latest) and retag to the local names the infra
# compose expects (pattern-tei-embed:latest / pattern-tei-rerank:latest).
# GPU-lane guard (section 0 selected the lane; re-checked here — sm_60 or CDI-less
# hosts must run the B0 CPU block below instead of these pulls).
nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | awk -F. '{v=$1*10+$2} v>m{m=v} END{exit !(m>=61)}' \
  && test -f /var/run/cdi/nvidia.yaml \
  || { echo "ERROR: GPU lane needs max compute_cap >= 6.1 AND /var/run/cdi/nvidia.yaml — run the B0 CPU block instead"; exit 1; }
PULL_TAG="${VERSION}"
docker pull "olkowa/pattern-tei-embed-gpu:${PULL_TAG}" || PULL_FAILED=1
docker pull "olkowa/pattern-tei-rerank-gpu:${PULL_TAG}" || PULL_FAILED=1
if [ "${PULL_FAILED:-0}" = 1 ]; then
  echo "tag ${VERSION} missing on the Hub; retrying with latest"
  PULL_TAG="latest"
  docker pull "olkowa/pattern-tei-embed-gpu:${PULL_TAG}" || { echo "ERROR: Hub has no usable embed tag; run: make docker-build-tei-embed-gpu && docker tag architecture-pattern-tei-embed-gpu:latest pattern-tei-embed:latest"; exit 1; }
  docker pull "olkowa/pattern-tei-rerank-gpu:${PULL_TAG}" || { echo "ERROR: Hub has no usable rerank tag; run: make docker-build-tei-rerank-gpu && docker tag architecture-pattern-tei-rerank-gpu:latest pattern-tei-rerank:latest"; exit 1; }
fi
docker tag "olkowa/pattern-tei-embed-gpu:${PULL_TAG}" pattern-tei-embed:latest
docker tag "olkowa/pattern-tei-rerank-gpu:${PULL_TAG}" pattern-tei-rerank:latest

sudo install -d /etc/pattern-tei-infra
git -C /tmp/pattern-tei-infra rev-parse HEAD | sudo tee /etc/pattern-tei-infra/SOURCE_SHA > /dev/null && echo "infra SHA recorded: $(cat /etc/pattern-tei-infra/SOURCE_SHA)"
sudo install -m 644 /tmp/pattern-tei-infra/docker-compose.yml /etc/pattern-tei-infra/
sed "s/^User=graemer\$/User=${SVC_USER}/" /tmp/pattern-tei-infra/pattern-tei-infra.service \
  | sudo tee /etc/systemd/system/pattern-tei-infra.service > /dev/null
sudo chmod 644 /etc/systemd/system/pattern-tei-infra.service
grep "^User=${SVC_USER}\$" /etc/systemd/system/pattern-tei-infra.service && echo "infra unit User: OK"
sudo systemctl daemon-reload
sudo systemctl enable --now pattern-tei-infra.service

# Verify: both containers must reach "healthy" (cold start up to ~2 min).
timeout 300 bash -c 'until [ "$(docker inspect -f "{{.State.Health.Status}}" pattern-tei-embed 2>/dev/null)" = healthy ] && [ "$(docker inspect -f "{{.State.Health.Status}}" pattern-tei-rerank 2>/dev/null)" = healthy ]; do sleep 5; done' \
  && echo "B0 TEI: healthy" || { echo "ERROR: TEI infra not healthy after 300 s"; exit 1; }
fi
```

Note: this stack is shared with the sibling `agent-pattern-mcp`,
`design-pattern-mcp`, and `blockchain-pattern-mcp` servers — the gate above
skips the reinstall when it is already healthy.

CPU-only infra host: build the `-cpu` pair and retag it onto the names the
infra compose expects (instead of the B0 pulls), then restart infra. In B2
additionally install this stack's CPU overlay and its `COMPOSE_FILE` line
(the overlay only lowers `EMBEDDER_BATCH_SIZE` to 4 for candle-on-CPU).
Same models, shared embedding-index cache:

```bash
make docker-build-tei-cpu   # once; ~14 GB, several minutes
docker tag architecture-pattern-tei-embed-cpu:latest pattern-tei-embed:latest
docker tag architecture-pattern-tei-rerank-cpu:latest pattern-tei-rerank:latest
sudo systemctl restart pattern-tei-infra.service
# ...then in B2 also run:
sudo install -m 644 systemd/docker-compose.cpu.yml /etc/architecture-pattern-mcp/
# ...and AFTER B2 has written /etc/architecture-pattern-mcp/.env, enable the overlay
# (guarded append: safe to re-run):
grep -q '^COMPOSE_FILE=' /etc/architecture-pattern-mcp/.env 2>/dev/null \
  || echo 'COMPOSE_FILE=docker-compose.yml:docker-compose.cpu.yml' | sudo tee -a /etc/architecture-pattern-mcp/.env > /dev/null
```

### B1 — MCP image under the local name the unit checks

```bash
VERSION=$(grep -m 1 '^version' pyproject.toml | sed -E 's/.*"([^"]+)".*/\1/')
test -n "${VERSION:-}" || { echo "ERROR: could not parse version from pyproject.toml"; exit 1; }
PULL_TAG="${VERSION}"
docker pull "olkowa/architecture-pattern-mcp:${PULL_TAG}" || {
  echo "tag ${VERSION} missing on the Hub; retrying with latest"
  PULL_TAG="latest"
  docker pull "olkowa/architecture-pattern-mcp:${PULL_TAG}" || { echo "ERROR: Hub has no usable MCP tag; build locally (make docker-build produces architecture-pattern-mcp:latest) then re-run the inspect line below"; exit 1; }
}
docker tag "olkowa/architecture-pattern-mcp:${PULL_TAG}" architecture-pattern-mcp:latest
docker image inspect architecture-pattern-mcp:latest >/dev/null && echo "B1 image: OK"
```

(`architecture-pattern-mcp.service` runs `ExecStartPre=docker image inspect
architecture-pattern-mcp:latest` — the retag is what makes that pass.)

### B2 — configuration files under `/etc/architecture-pattern-mcp/`

```bash
: "${OPENCODE_API_KEY:?ERROR: export OPENCODE_API_KEY='sk-...' (the OpenCode Go gateway key) before running B2}"
SVC_USER="${SUDO_USER:-${USER:-$(id -un)}}"
python3 -m json.tool config/config.json > /dev/null && echo "config JSON: OK"
# Back up any previous install before overwriting (re-runs are safe).
if [ -e /etc/architecture-pattern-mcp ]; then sudo cp -a /etc/architecture-pattern-mcp "/etc/architecture-pattern-mcp.bak.$(date +%Y%m%d%H%M%S)" && echo "previous install backed up"; fi
sudo install -d /etc/architecture-pattern-mcp/config
sudo install -m 644 systemd/docker-compose.yml /etc/architecture-pattern-mcp/
# The repo config is the canonical template ({env:VAR:-default} expansion;
# compose-provided env vars override it).
sudo install -m 644 config/config.json /etc/architecture-pattern-mcp/config/
# CPU lane: when B0 runs the -cpu pair, ALSO install the overlay here, and AFTER
# the .env block below append the COMPOSE_FILE line (exact commands: B0 CPU block).

# .env — read by the unit (EnvironmentFile) and by compose interpolation.
# root:docker 640: the service runs as a non-root docker-group user, which
# must be able to read the file; the docker group is effectively privileged.
sudo tee /etc/architecture-pattern-mcp/.env > /dev/null <<EOF
OPENCODE_API_KEY=${OPENCODE_API_KEY}
COMPOSE_PROJECT_NAME=apmcp-systemd
EOF
sudo chown root:docker /etc/architecture-pattern-mcp/.env
sudo chmod 640 /etc/architecture-pattern-mcp/.env
sudo -u "$SVC_USER" test -r /etc/architecture-pattern-mcp/.env && echo ".env readable by $SVC_USER: OK"
```

### B3 — install and enable the unit

```bash
SVC_USER="${SUDO_USER:-${USER:-$(id -un)}}"
# Fails fast when host port 8810 is already bound (e.g. a second install attempt).
ss -ltn 2>/dev/null | grep -q ':8810 ' && { echo "ERROR: host port 8810 already bound"; exit 1; } || echo "port 8810: free"
grep -q '^User=graemer$' systemd/architecture-pattern-mcp.service || { echo "ERROR: unit template no longer contains User=graemer; inspect before sed"; exit 1; }
sed "s/^User=graemer\$/User=${SVC_USER}/" systemd/architecture-pattern-mcp.service \
  | sudo tee /etc/systemd/system/architecture-pattern-mcp.service > /dev/null
sudo chmod 644 /etc/systemd/system/architecture-pattern-mcp.service
grep "^User=${SVC_USER}\$" /etc/systemd/system/architecture-pattern-mcp.service && echo "unit User: OK"
sudo systemctl daemon-reload
sudo systemctl enable --now architecture-pattern-mcp.service
```

### B4 — verify

```bash
systemctl show architecture-pattern-mcp -p ActiveState -p SubState   # expect ActiveState=active + SubState=exited (Type=oneshot, RemainAfterExit=yes)
timeout 120 bash -c 'until [ "$(docker inspect -f "{{.State.Health.Status}}" architecture-pattern-mcp 2>/dev/null)" = healthy ]; do sleep 5; done' \
  && echo "B4 MCP: healthy" || { echo "ERROR: MCP not healthy after 120 s"; journalctl -u architecture-pattern-mcp -n 50 --no-pager; exit 1; }
test "$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://localhost:8810/mcp" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"probe","version":"0.0.0"}},"id":1}')" = 200 && echo "B4 endpoint: 200 OK"
timeout 30 docker exec architecture-pattern-mcp python -c "import urllib.request; print(urllib.request.urlopen('http://pattern-tei-embed:8080/health', timeout=10).status)"   # expect 200 = TEI reachable
# Optional (recommended): the probes above never touch the generator LLM, so a
# wrong key still passes them. This smoke test costs one LLM call and proves the
# key works — expect an analysis summary on stdout, exit 0 (needs uv; skip when absent):
ARCHITECTURE_CLIENT_URL=http://localhost:8810/mcp uv run python examples/architecture_client.py --tool analyze
```

Installed endpoint: `http://localhost:8810/mcp` (streamable-http).

### B5 — day-2 operations

```bash
sudo systemctl stop     architecture-pattern-mcp   # compose down
sudo systemctl start    architecture-pattern-mcp   # compose up -d
sudo systemctl reload   architecture-pattern-mcp   # recreate containers after editing
                                                 # /etc/architecture-pattern-mcp/ compose or .env
sudo systemctl restart  architecture-pattern-mcp   # full stop + start (heavier; reload suffices for compose/.env edits)
# Update to a newer release: re-run B1 pull+retag, then
sudo systemctl reload architecture-pattern-mcp
# Logs (never follow with -f in scripts — it never returns)
journalctl -u architecture-pattern-mcp -n 50 --no-pager
docker compose -p apmcp-systemd -f /etc/architecture-pattern-mcp/docker-compose.yml logs --tail 50
```

## Switching the generator LLM

Both compose files ship the Muse Spark generator env block (provider/model/base URL
default to the OpenCode Go gateway; the key falls back to `OPENCODE_API_KEY`). To
use another LiteLLM provider, edit the `GENERATOR_*` lines in the installed compose
file — Path A: `docker/docker-compose.yml`; Path B:
`/etc/architecture-pattern-mcp/docker-compose.yml` — e.g. for OpenAI:

```yaml
      - GENERATOR_PROVIDER=openai
      - GENERATOR_MODEL=openai/gpt-4o-mini      # LiteLLM syntax: provider/model
      - GENERATOR_BASE_URL=https://api.openai.com/v1
      - GENERATOR_API_KEY=${OPENAI_API_KEY}
      - GENERATOR_SESSION_ID=                   # gateway-only header; empty = none
```

then put `OPENAI_API_KEY=sk-...` in the env file (`docker/.env` resp.
`/etc/architecture-pattern-mcp/.env`), verify the interpolation, and recreate
(Path A from the repo root; Path B against the installed dir):

```bash
# Path A
docker compose --env-file docker/.env -f docker/docker-compose.yml config | grep 'GENERATOR_'
docker compose --env-file docker/.env -f docker/docker-compose.yml down
docker compose --env-file docker/.env -f docker/docker-compose.yml up -d --wait --wait-timeout 120
# Path B
docker compose -f /etc/architecture-pattern-mcp/docker-compose.yml config | grep 'GENERATOR_'
sudo systemctl reload architecture-pattern-mcp   # recreates containers for compose/.env edits (restart also works, heavier)
```

Full provider list: [LiteLLM providers](https://docs.litellm.ai/docs/providers).

## Troubleshooting

| Symptom | Cause → fix |
|---|---|
| `GET /health` returns 404 | Expected — FastMCP streamable-http exposes no GET /health. Probe `POST /mcp` (A6/B4). |
| `/var/cache/architecture-pattern-mcp` missing on the host although the log shows a cache hit | Expected — the logged path is the *in-container* view of the named volume. Host data lives at `docker volume inspect --format '{{.Mountpoint}}' architecture-pattern-mcp-dev-embedding-index` (or `-systemd-`); list it without sudo via `docker exec <container> ls /var/cache/architecture-pattern-mcp/embedding-index`. Verify the mount with `docker inspect -f '{{json .Mounts}}' <container>`. |
| `docker image inspect architecture-pattern-mcp:latest` failed (unit start) | B1 retag step missed or used a different tag. |
| `network pattern-tei-shared not found` | TEI infra not running: `sudo systemctl start pattern-tei-infra.service`. |
| MCP container unhealthy; logs show TEI connection errors | TEI still cold-starting (start_period 120 s) — recheck health after ~2 min; if persistent, verify B0. |
| Container healthy but design tool calls fail with 401/502 | Generator API key wrong/missing in the env file, or provider env block mismatched — see generator section. |
| Unit fails reading environment file | `/etc/architecture-pattern-mcp/.env` missing or unreadable: recreate per B2 (`root:docker 640`, user in `docker` group). |
| `start request repeated too quickly` | Earlier start failed; inspect `journalctl -u architecture-pattern-mcp -n 50`, fix, then `systemctl reset-failed architecture-pattern-mcp` and start again. |
| Image pull fails for `${VERSION}` | Tag not published; A1/B0/B1 already retry with `latest`, else print the local-build command. |
| `sudo -n true` fails | Path B needs passwordless sudo for the installing user; configure a NOPASSWD rule or run Path A. |
| CDI file missing (`/var/run/cdi/nvidia.yaml`) | NVIDIA Container Toolkit not in CDI mode — GPU lane fails at create time; install/configure the toolkit or use the CPU lane. |

## Uninstall

```bash
# Detect other consumers of the shared TEI network BEFORE touching infra.
docker network inspect pattern-tei-shared --format '{{range $k,$v := .Containers}}{{.Name}} {{end}}' 2>/dev/null || echo "(shared TEI network absent)"
systemctl list-units --all '*-pattern-mcp.service' 'pattern-tei-infra.service' --no-pager 2>/dev/null || true
# Only run the TEI removal below when no other *-pattern-mcp stack is active.

# Path B
sudo systemctl disable --now architecture-pattern-mcp.service
sudo rm /etc/systemd/system/architecture-pattern-mcp.service
sudo rm -rf /etc/architecture-pattern-mcp
# TEI infra — ONLY if no other pattern MCP server on this host uses it
# (stop MCP stacks first: removing it breaks their TEI connectivity)
sudo systemctl disable --now pattern-tei-infra.service
sudo rm /etc/systemd/system/pattern-tei-infra.service
sudo rm -rf /etc/pattern-tei-infra
docker network rm pattern-tei-shared 2>/dev/null || true
sudo systemctl daemon-reload

# Path A (append -f docker/docker-compose.cpu.yml after the base -f on the CPU lane)
docker compose --env-file docker/.env -f docker/docker-compose.yml down
# Keep docker/.env when a later restart is planned (holds OPENCODE_API_KEY);
# delete it only to forget the key: rm docker/.env
```

## Embedding-index cache

The server embeds every catalogue domain slug once at startup (`_build_retrievers`:
one text per unique slug through the configured embedder). It now snapshots that
dense index to disk and reloads it on the next start, so a restart costs one probe
embedding instead of a full corpus embedding pass.

- **Path**: `EMBEDDING_CACHE`. The image bakes the default
  `/var/cache/architecture-pattern-mcp/embedding-index` (host runs use
  `~/.config/architecture-pattern-mcp/embedding-index`); `0` (or
  `false`/`off`/`no`) disables the cache entirely and restores the
  embed-every-start behaviour.
- **Contents**: `manifest.json` (commit marker) plus `docstore.json`,
  `index_store.json`, `default__vector_store.json` and two empty placeholders.
  A directory without `manifest.json` is ignored and rebuilt.
- **Survives image upgrades**: both compose files mount a NAMED volume
  (`architecture-pattern-mcp-dev-embedding-index` /
  `architecture-pattern-mcp-systemd-embedding-index`) at that path, so a rebuilt
  or re-pulled image, `docker compose down`/`up`, and a `docker compose down -v`
  of any other stack all keep the snapshot. It is deliberately not inside the
  config mount: `git clean` / a fresh clone / a config re-install can no longer
  take it with them.
  `docker compose down -v` (or `docker volume rm <name>`) is the explicit reset —
  the next start re-embeds the corpus.
  A bare `docker run` gets no volume: pass
  `-v apmcp-embedding-index:/var/cache/architecture-pattern-mcp/embedding-index`
  if you want the cache to outlive that container.
- **Invalidated automatically** by a changed embedding function (provider,
  `base_url`, resolved model name, query/text instruction prefixes), a changed slug
  corpus, or a probe-vector mismatch (a redeployed TEI sidecar serving a different
  model behind an unchanged config). Log lines: `Embedding index cache hit: N slugs,
  0 corpus embed calls (snapshot <cache-dir>)`, `Embedding index cache miss
  (<reason>); embedding corpus`, `Embedding index snapshot written: N slugs (path
  <cache-dir>)` (emitted immediately after the embedding pass, before any other
  startup step) and `Embedding index cache disabled; embedding corpus` when the
  cache is switched off — that case is never reported as a miss.
- **Writability**: the image creates the directory as `1000:1000` before
  `USER 1000:1000`, and Docker copies that ownership into a fresh volume — so a
  new named volume is writable without a chown step. A root-owned read-only
  directory instead logs `Embedding index cache write failed (...)` and the
  server runs cacheless — never failing the start.
- **Single writer**: no locking; run one server process per cache directory
  (the deployment model here — dev and systemd stacks use separate paths).
- **Upgrading from a pre-cache image**: an older container image has no snapshot
  support at all — it re-embeds the corpus every start and logs neither line.
  Re-run B1 to fetch the release image (pull + retag), or `make docker-build`
  if you build the MCP image from source — do NOT `make docker-build-all`
  unless you also want to rebuild both TEI images. Then re-install the compose
  file for your path (B2 for systemd — the volume mount lives there, so skipping
  B2 leaves the new image on a container-layer cache), then recreate the
  container (`docker compose up -d` / `sudo systemctl reload architecture-pattern-mcp`).
  The first start re-embeds the corpus once and writes the snapshot; later
  restarts are warm.
