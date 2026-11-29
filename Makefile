# =============================================================================
# Makefile for architecture-pattern-mcp
# =============================================================================
# Task ID: TASK-24
# Feature: mcp
# Version: 0.1.0
# Status: in_progress
#
# Build automation targets for MCP server implementation
# Uses uv pip install for dependency management as specified in implementation_guidance
#
# Docker files: Dockerfile, docker/docker-compose.yml
# =============================================================================

.PHONY: help install install-mcps \
	check-lint check-static-typing check-deadcode check-depcheck check-all \
	test-unit test-oracles test-mutations regen-mutmut-baseline test-all \
	verify-fizz verify-fizz-simulation verify-fizz-garden regen-fizz-traces \
	verify-ledger verify-cross-consistency verify-patterns verify-all \
	benchmark-selfcheck benchmark-offline benchmark-sidecars-up benchmark-live \
	benchmark-analyze benchmark-e2e benchmark-draft benchmark-compare \
	client-analyze client-design docker-build docker-build-tei \
	docker-build-tei-embed-gpu docker-build-tei-embed-cpu \
	docker-build-tei-rerank-gpu docker-build-tei-rerank-cpu docker-build-tei-cpu \
	docker-build-all docker-publish docker-publish-all \
	docker-up docker-up-gpu docker-up-cpu docker-down docker-logs docker-logs-follow \
	docker-rm clean

COMPOSE := docker compose -f docker/docker-compose.yml
UV ?= uv

DOCKER_IMAGE    := architecture-pattern-mcp
DOCKER_TAG      := $(shell grep -m 1 '^version' pyproject.toml | sed -E 's/.*"([^"]+)".*/\1/')
DOCKER_HUB_REPO := olkowa/architecture-pattern-mcp
GHCR_REPO       := ghcr.io/olk/architecture-pattern-mcp

# Local TEI image names: the lane is part of the NAME, never the tag. The -gpu
# pair (CUDA) and the -cpu pair (candle) both carry :$(DOCKER_TAG) and :latest;
# the compose files default to :latest. Only the GPU pair is published, under
# the same $(DOCKER_TAG) as the server — into the -gpu repos shared with the
# sibling design-pattern-mcp (identical models, identical TEI tag). The
# un-suffixed olkowa/pattern-tei-* repos hold the retired ORT/ONNX builds.
TEI_EMBED_IMAGE      := architecture-pattern-tei-embed-gpu
TEI_RERANK_IMAGE     := architecture-pattern-tei-rerank-gpu
TEI_EMBED_IMAGE_CPU  := architecture-pattern-tei-embed-cpu
TEI_RERANK_IMAGE_CPU := architecture-pattern-tei-rerank-cpu
TEI_EMBED_HUB_REPO   := olkowa/pattern-tei-embed-gpu
TEI_EMBED_GHCR_REPO  := ghcr.io/olk/pattern-tei-embed-gpu
TEI_RERANK_HUB_REPO  := olkowa/pattern-tei-rerank-gpu
TEI_RERANK_GHCR_REPO := ghcr.io/olk/pattern-tei-rerank-gpu

EMBED_MODEL_REPO   ?= Qwen/Qwen3-Embedding-0.6B
EMBED_POOLING      ?= last-token
EMBED_DTYPE        ?= float32
EMBED_TEI_BASE     ?= ghcr.io/huggingface/text-embeddings-inference:cuda-1.9
EMBED_TEI_BASE_CPU ?= ghcr.io/huggingface/text-embeddings-inference:cpu-1.9
CUDA_COMPUTE_CAP   ?= 61   # minimum arch served by the -gpu pair (sm >= 61 via PTX JIT)

# HF Hub token for authenticated model downloads (higher rate limits, gated repos).
# File holds the raw token only, no key=value. Empty/missing file = anonymous
# download (fine for the pinned public repos, just the huggingface_hub warning).
# Every HF-fetching Dockerfile (tei-embed, tei-rerank) reads it via
# `RUN --mount=type=secret,id=hf_token`; the secret is mounted per-RUN, never baked
# into a layer.
comma := ,
HF_TOKEN_FILE ?= $(HOME)/.cache/hf_token
# Resolve to --secret when the file exists and is non-empty. A missing default
# is fine (anonymous download); but an explicitly-set missing path is a typo,
# so fail instead of silently going anonymous. Recursive (=, not :=) so the
# error fires only when a docker-build recipe expands HF_SECRET_ARG.
HF_SECRET_ARG = $(if $(shell test -s "$(HF_TOKEN_FILE)" && echo yes),--secret id=hf_token$(comma)src=$(HF_TOKEN_FILE),$(if $(filter-out file,$(origin HF_TOKEN_FILE)),$(error HF_TOKEN_FILE="$(HF_TOKEN_FILE)" is missing or empty)))

.DEFAULT_GOAL := help

help: ## Show this help
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-25s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

install: ## Sync dependencies into .venv (dev group included by default)
	$(UV) sync

install-mcps: ## Install reasoning MCP servers globally (local dev; Docker embeds them at build time)
	npm install -g server-shannon-thinking@0.1.1 @mettamatt/code-reasoning@0.8.1

##@ Quality
check-lint: ## Run ruff check
	$(UV) run ruff check .

# mypy strict check on src/. --strict is redundant with [tool.mypy] strict=true —
# kept explicit so the gate survives future config edits.
check-static-typing: install ## Run mypy --strict static type check on src/
	$(UV) run mypy --strict

# Decorators that register callables with a framework (llama-index Workflow,
# pydantic validation, FastMCP resources/prompts): the decorated symbol is
# live even without a static call site. Keep in sync with whitelist.py.
VULTURE_IGNORE_DECORATORS := "@step,@field_validator,@model_validator,@*.resource,@*.prompt"

check-deadcode: ## Run vulture dead-code scan on src/ and examples/
	$(UV) run vulture src examples whitelist.py --min-confidence 80 \
		--ignore-decorators $(VULTURE_IGNORE_DECORATORS)

check-depcheck: ## Run deptry dependency-hygiene scan
	$(UV) run deptry .

# Side-effect-free gate aggregator — auto-fix/format targets must never join:
# a gate must not mutate the working tree. (lint-fix was removed; run
# `uv run ruff check --fix .` / `uv run ruff format .` directly when wanted.)
# Steps echo a banner and run strictly sequentially, fail-fast by cost.
check-all: ## Run every check-* gate (CI entry point)
	@echo "==> [1/4] check-lint";          $(MAKE) --no-print-directory check-lint
	@echo "==> [2/4] check-static-typing"; $(MAKE) --no-print-directory check-static-typing
	@echo "==> [3/4] check-deadcode";      $(MAKE) --no-print-directory check-deadcode
	@echo "==> [4/4] check-depcheck";      $(MAKE) --no-print-directory check-depcheck

##@ Tests
test-unit: install ## Run unit tests with uv (tests/unit/, top-level config + schema suites)
	$(UV) run pytest tests/unit/ tests/test_config.py tests/test_pyproject.py tests/schemas/ -v

test-oracles: install ## Run executable oracles (tests/verification/): L1 canary, L2 PBT oracles, trace replay
	$(UV) run pytest tests/verification/ -v

# Hypothesis isolation: the gate re-runs the same tests under many executors;
# a per-run database keeps the shared repo database free of foreign executors
# (the normal suite's differing_executors health check stays meaningful).
#
# mutmut is version-pinned (mutmut==3.7.*) in lockstep with the source-string
# guards in verify/mutmut/mutmut_compat.py (TCB discipline): the shim fails
# loudly when the guarded upstream code changes, so a version bump must update
# the shim and this pin in the same change. Config-key support was verified
# against 3.7.0's Config dataclass (timeout_constant / timeout_multiplier).
#
# Cleanup hygiene: the whole recipe is one shell with an EXIT trap, so the
# per-run Hypothesis database is removed even when a gate step fails (make
# would otherwise abort before the old standalone rm line ever ran).
#
# Pytest tmp isolation: every pytest process under this gate (stats, clean,
# forced-fail, per-mutant runs) pins its own per-PID --basetemp under
# MUTMUT_PYTEST_TMP (consumed by verify/mutmut/mutmut_compat.py's
# pytest_configure; same EXIT-trap lifecycle as HYPO_DIR). Without it the
# parallel children share /tmp/pytest-of-<user>/ and race on the
# pytest-current symlink at teardown: FileNotFoundError inside
# cleanup_dead_symlinks kills children whose nonzero exit
# scripts/mutmut_baseline.py then records as "killed" — silent kill-ratio
# inflation (observed on every run before this fix).
#
# Enforcement: `mutmut run` exits 0 even with survivors, so the gate only
# means something because of the final step — scripts/mutmut_baseline.py
# distills mutants/ (gitignored scratch) into verify/mutmut-baseline.json and
# FAILS on a survivor/kill-ratio regression against the committed baseline
# (ratchet: refresh deliberately via `make regen-mutmut-baseline`).
MUTMUT_PIN := 'mutmut==3.7.*'
test-mutations: ## L3: mutmut over Tier A/B/C + gardens (manual/nightly; ephemeral install via uv)
	@bash -o pipefail -c '\
	HYPO_DIR=$$(mktemp -d); \
	export HYPOTHESIS_STORAGE_DIRECTORY="$$HYPO_DIR"; \
	export MUTMUT_PYTEST_TMP="$$HYPO_DIR/pytest-tmp"; \
	mkdir -p "$$MUTMUT_PYTEST_TMP"; \
	trap '"'"'rm -rf "$$HYPO_DIR"'"'"' EXIT; \
	$(UV) run --with $(MUTMUT_PIN) python -c "import verify.mutmut.mutmut_compat as compat; compat.apply(); from mutmut.__main__ import cli; raise SystemExit(cli())" run || exit 1; \
	$(UV) run --with $(MUTMUT_PIN) mutmut results || exit 1; \
	$(UV) run python scripts/mutmut_baseline.py --gate'

# Deliberate baseline refresh: records the CURRENT mutation run as the new
# ratchet floor. Only run after inspecting the survivor list — a new survivor
# is either a test-suite gap to fix or a documented equivalent
# (verify/mutmut-equivalents.md) to acknowledge.
regen-mutmut-baseline: ## L3: rewrite verify/mutmut-baseline.json from the last test-mutations run
	$(UV) run python scripts/mutmut_baseline.py --write verify/mutmut-baseline.json

# Fast-path aggregator: unit + oracles only. test-mutations is deliberately
# outside — mutmut is a manual/nightly gate (ephemeral toolchain, long runtime).
test-all: ## Run the fast test gates (PR-time; test-mutations is nightly-only)
	@echo "==> [1/2] test-unit";    $(MAKE) --no-print-directory test-unit
	@echo "==> [2/2] test-oracles"; $(MAKE) --no-print-directory test-oracles

# fizz v0.5.3 exits 0 even on invariant failure (only panics exit non-zero),
# so `|| exit 1` alone is a vacuous gate — every run must also print the
# PASSED line. Both conditions are checked per spec.
#
# Isolation: each spec runs through scripts/fizz-check.sh, which copies the
# spec directory into a private temp dir (compiled .json ASTs and out/ graphs
# are written there and discarded), so concurrent gate runs can never clobber
# each other's compiled artifacts and an aborted run can never leave stale
# state behind.
FIZZ ?= fizz
FIZZ_CHECK := scripts/fizz-check.sh
SPEC_DIR := verify/fizz

verify-fizz: ## L4: exhaustive FizzBee model checks over verify/fizz/
	@if ! command -v $(FIZZ) >/dev/null 2>&1; then \
		echo "fizz binary not found: brew install fizzbee, or set FIZZ=scripts/fizz-docker.sh"; exit 1; \
	fi
	@set -e; for spec in $(SPEC_DIR)/*.fizz; do \
		echo ">> $$(date +%H:%M:%S) exhaustive check: $$spec"; \
		FIZZ_BIN=$(FIZZ) $(FIZZ_CHECK) "$$spec" exhaustive; \
	done; \
	echo "verify-fizz: all specs green (exhaustive, bounds per fizz.yaml)"

verify-fizz-simulation: ## L4: seeded parallel FizzBee simulation (nightly relief valve)
	@if ! command -v $(FIZZ) >/dev/null 2>&1; then \
		echo "fizz binary not found: brew install fizzbee, or set FIZZ=scripts/fizz-docker.sh"; exit 1; \
	fi
	@set -e; seed=$$(date +%s); workers=$$(nproc); \
	echo ">> seeded simulation seed=$$seed workers=$$workers"; \
	for spec in $(SPEC_DIR)/*.fizz; do \
		echo ">> $$(date +%H:%M:%S) simulation: $$spec"; \
		FIZZ_BIN=$(FIZZ) $(FIZZ_CHECK) "$$spec" simulation -x --seed $$seed --parallel $$workers; \
	done

# Mechanical revalidation of the .fizz spec garden (verify/fizz/garden.toml
# <-> the README garden table): every FG-* mutation is applied to a hermetic
# temp copy and must produce its documented outcome — an expect-fail mutant
# that survives is a vacuous assertion, a budget-stopped run is inconclusive
# (both fail the gate). Mutations never touch the working tree. The
# toolchain-free subset (consistency, AGENTS.md assertion coverage, anchor
# health, dialect rule, classifier) rides every `make test-oracles` pass via
# tests/verification/test_fizz_garden.py.
verify-fizz-garden: ## L3/L4: re-run the FG-* spec garden against the fizz toolchain
	@if ! command -v $(FIZZ) >/dev/null 2>&1; then \
		echo "fizz binary not found: brew install fizzbee, or set FIZZ=scripts/fizz-docker.sh"; exit 1; \
	fi
	@$(UV) run python scripts/fizz_garden.py --specs $(SPEC_DIR) --fizz-bin $(FIZZ)

# Specs covered by the L4 conformance corpus (tests/verification/fizz_corpus/).
# A spec change must regenerate its corpus in the same PR; the conformance
# tests fail on a stale corpus (edge-coverage assertion) rather than silently
# replaying an outdated graph.
CONFORMANCE_SPECS := jobs_protocol tei_fallback retrieval_fusion

regen-fizz-traces: ## L4: regenerate the conformance corpora (requires the fizz toolchain)
	@if ! command -v $(FIZZ) >/dev/null 2>&1; then \
		echo "fizz binary not found: brew install fizzbee, or set FIZZ=scripts/fizz-docker.sh"; exit 1; \
	fi
	@set -e; for spec in $(CONFORMANCE_SPECS); do \
		echo ">> extracting state graph: $$spec"; \
		$(UV) run python scripts/fizz_traces.py $(SPEC_DIR)/$$spec.fizz \
			--out tests/verification/fizz_corpus/$$spec.json --fizz-bin $(FIZZ); \
	done; \
	echo "regen-fizz-traces: corpora up to date"

verify-ledger: ## L8: property-ID ledger consistency (verify/fizz/README.md <-> artifacts)
	@$(UV) run python scripts/verify_ledger.py

# Advisory NL-Doc cross-consistency gate (mechanical subset; the LLM
# comparison activates via ARCH_CONSISTENCY_MODEL, checker identity pinned
# per run — E3). Findings are leads to triage, not failures.
verify-cross-consistency: ## L8: NL-Doc/docstring consistency over the decision modules (advisory)
	@$(UV) run python scripts/cross_consistency.py

# ajv-cli is an npm toolchain (not uv-managed): needs `npm install -g ajv-cli`.
verify-patterns: ## Verify pattern/*.json against docs/pattern-schema.json via ajv-cli
	bash scripts/verify-patterns.sh

# Nightly aggregator over the formal/audit verify-* targets. verify-fizz /
# verify-fizz-simulation / verify-fizz-garden self-skip when their toolchain
# is missing — safe on toolchain-less boxes. test-oracles is a test-*, not a
# verify-*.
verify-all: ## Run every verify-* target (nightly entry point)
	@echo "==> [1/5] verify-fizz";              $(MAKE) --no-print-directory verify-fizz
	@echo "==> [2/5] verify-fizz-simulation";   $(MAKE) --no-print-directory verify-fizz-simulation
	@echo "==> [3/5] verify-fizz-garden";       $(MAKE) --no-print-directory verify-fizz-garden
	@echo "==> [4/5] verify-ledger";            $(MAKE) --no-print-directory verify-ledger
	@echo "==> [5/5] verify-cross-consistency"; $(MAKE) --no-print-directory verify-cross-consistency
	@echo "==> [6/6] verify-patterns";          $(MAKE) --no-print-directory verify-patterns

##@ Demo
client-analyze: ## Run the analyze_architecture MCP client demo (synchronous)
	@ARCHITECTURE_CLIENT_URL=http://localhost:8820/mcp uv run python examples/architecture_client.py --tool analyze

client-design: ## Run the design_architecture MCP client demo (synchronous, long-running)
	@ARCHITECTURE_CLIENT_URL=http://localhost:8820/mcp uv run python examples/architecture_client.py --tool design

client-async: ## Run the async job trio demo (submit_architecture_design_job + get_architecture_design_status)
	@ARCHITECTURE_CLIENT_URL=http://localhost:8820/mcp uv run python examples/architecture_client_async.py

##@ Docker
docker-build: ## Build MCP server Docker image with dev dependencies
	docker build --target production -f Dockerfile -t $(DOCKER_IMAGE):$(DOCKER_TAG) .
	docker build --target production -f Dockerfile -t $(DOCKER_IMAGE):latest .

docker-build-tei-embed-gpu: ## Build the GPU TEI embed sidecar image (architecture-pattern-tei-embed-gpu)
	docker build -f docker/Dockerfile.tei-embed-gpu $(HF_SECRET_ARG) \
		--build-arg EMBED_MODEL_REPO=$(EMBED_MODEL_REPO) \
		--build-arg EMBED_POOLING=$(EMBED_POOLING) \
		--build-arg EMBED_DTYPE=$(EMBED_DTYPE) \
		--build-arg TEI_BASE_IMAGE=$(EMBED_TEI_BASE) \
		--build-arg CUDA_COMPUTE_CAP=$(CUDA_COMPUTE_CAP) \
		-t $(TEI_EMBED_IMAGE):$(DOCKER_TAG) -t $(TEI_EMBED_IMAGE):latest .

docker-build-tei-embed-cpu: ## Build the CPU TEI embed sidecar image (architecture-pattern-tei-embed-cpu; same model repo, shared cache)
	docker build -f docker/Dockerfile.tei-embed-cpu $(HF_SECRET_ARG) \
		--build-arg EMBED_MODEL_REPO=$(EMBED_MODEL_REPO) \
		--build-arg EMBED_POOLING=$(EMBED_POOLING) \
		--build-arg EMBED_DTYPE=$(EMBED_DTYPE) \
		--build-arg TEI_BASE_IMAGE=$(EMBED_TEI_BASE_CPU) \
		-t $(TEI_EMBED_IMAGE_CPU):$(DOCKER_TAG) -t $(TEI_EMBED_IMAGE_CPU):latest .

docker-build-tei-rerank-gpu: ## Build the GPU TEI rerank sidecar image (architecture-pattern-tei-rerank-gpu)
	docker build -f docker/Dockerfile.tei-rerank-gpu $(HF_SECRET_ARG) \
		--build-arg TEI_BASE_IMAGE=$(EMBED_TEI_BASE) \
		--build-arg CUDA_COMPUTE_CAP=$(CUDA_COMPUTE_CAP) \
		-t $(TEI_RERANK_IMAGE):$(DOCKER_TAG) -t $(TEI_RERANK_IMAGE):latest .

docker-build-tei-rerank-cpu: ## Build the CPU TEI rerank sidecar image (architecture-pattern-tei-rerank-cpu)
	docker build -f docker/Dockerfile.tei-rerank-cpu $(HF_SECRET_ARG) \
		--build-arg TEI_BASE_IMAGE=$(EMBED_TEI_BASE_CPU) \
		-t $(TEI_RERANK_IMAGE_CPU):$(DOCKER_TAG) -t $(TEI_RERANK_IMAGE_CPU):latest .

docker-build-tei: docker-build-tei-embed-gpu docker-build-tei-rerank-gpu ## Build both TEI sidecar images (CUDA pair, the default)

docker-build-tei-cpu: docker-build-tei-embed-cpu docker-build-tei-rerank-cpu ## Build both CPU TEI sidecar images (architecture-pattern-tei-embed-cpu, architecture-pattern-tei-rerank-cpu)

docker-build-all: ## Build all Docker images (server + GPU + CPU TEI pairs)
	@echo "==> [1/3] docker-build (MCP server)"; $(MAKE) --no-print-directory docker-build
	@echo "==> [2/3] docker-build-tei (GPU pair)"; $(MAKE) --no-print-directory docker-build-tei
	@echo "==> [3/3] docker-build-tei-cpu";      $(MAKE) --no-print-directory docker-build-tei-cpu

# Tag and push a local image to both Docker Hub and GHCR.
# Args: local_image hub_repo ghcr_repo
# Usage: $(call publish-image,$(DOCKER_IMAGE),$(DOCKER_HUB_REPO),$(GHCR_REPO))
publish-image = \
	docker tag $(1):$(DOCKER_TAG) $(2):$(DOCKER_TAG) && \
	docker tag $(1):latest $(2):latest && \
	docker tag $(1):$(DOCKER_TAG) $(3):$(DOCKER_TAG) && \
	docker tag $(1):latest $(3):latest && \
	docker push $(2):$(DOCKER_TAG) && \
	docker push $(2):latest && \
	docker push $(3):$(DOCKER_TAG) && \
	docker push $(3):latest

docker-publish: docker-build ## Push MCP server image to Docker Hub + GHCR + git tag v$(DOCKER_TAG)
	@if [ -n "$$(git status --porcelain)" ]; then \
		echo "ERROR: uncommitted changes - commit before publishing:"; \
		git status --short; exit 1; \
	fi
	docker login -u olkowa
	docker login ghcr.io -u olk
	$(call publish-image,$(DOCKER_IMAGE),$(DOCKER_HUB_REPO),$(GHCR_REPO))
	@echo "MCP image published. Logging out of ghcr.io."
	docker logout ghcr.io
	@if git rev-parse -q --verify "refs/tags/v$(DOCKER_TAG)" >/dev/null; then \
		echo "git tag v$(DOCKER_TAG) already exists - skipping creation"; \
	else \
		echo "Creating annotated git tag v$(DOCKER_TAG)"; \
		git tag -a "v$(DOCKER_TAG)" -m "Release v$(DOCKER_TAG)"; \
	fi
	git push origin "v$(DOCKER_TAG)"
	mcp-publisher validate server.json
	mcp-publisher login github
	mcp-publisher publish

docker-publish-all: docker-publish ## Build and push all three images

docker-up-gpu: ## Start the dev stack on the GPU pair (requires make docker-build-all once)
	$(COMPOSE) up -d --build

docker-up: docker-up-gpu ## Start the dev stack (GPU lane; alias of docker-up-gpu)

docker-up-cpu: ## Start the dev stack on the CPU pair (-cpu images, no GPU needed)
	$(COMPOSE) -f docker/docker-compose.cpu.yml up -d --build

docker-down: ## Stop services with docker compose
	$(COMPOSE) down

docker-logs: ## Show docker compose logs (one-time)
	$(COMPOSE) logs architecture-pattern-mcp

docker-logs-follow: ## Show and follow docker compose logs
	$(COMPOSE) logs -f

docker-rm: ## Remove Docker image
	docker rmi $(DOCKER_IMAGE):$(DOCKER_TAG)

##@ Benchmark (Stage-0 selection instrument)
# The harness lives in tests/benchmark/ (no pytest collection) and never edits src/: the pipeline
# is constructor-injected, so the runners wrap the seams they hand in. See tests/benchmark/README.md
# for the mode matrix, the metric definitions and the pre-registered A/B decision rule.
BENCH_RUNS         ?= data/benchmark-runs
BENCH_SCENARIOS    ?= tests/benchmark/scenarios/seed.json
BENCH_COMPOSE      := docker compose -f docker/docker-compose.yml -f docker/docker-compose.benchmark.yml
# Extra compose file(s) for the benchmark sidecars (e.g. the CPU lane on
# GPU-less hosts):
#   make benchmark-sidecars-up BENCH_OVERLAY="-f docker/docker-compose.cpu.yml"
BENCH_OVERLAY      ?=
BENCH_EMBED_URL    ?= http://127.0.0.1:18081/v1
BENCH_RERANK_URL   ?= http://127.0.0.1:18082
BENCH_MODE         ?= live
BENCH_RUN_ARGS     := $(if $(OUT),--out $(OUT),) $(if $(RUN_ID),--run-id $(RUN_ID),) \
	$(if $(LIMIT),--limit $(LIMIT),) $(if $(SPLIT),--split $(SPLIT),) $(if $(REPEAT),--repeat $(REPEAT),) \
	$(if $(NO_WARMUP),--no-warmup,) $(if $(FAIL_FAST),--fail-fast,) $(if $(FORCE),--force,) \
	$(if $(LOG_LEVEL),--log-level $(LOG_LEVEL),)

benchmark-selfcheck: ## Benchmark: hand-computed anchors for every metric formula (no network)
	$(UV) run python -m tests.benchmark.harness.selfcheck

benchmark-offline: ## Benchmark: deterministic offline plumbing run (FLIP=<scenario_id> = flip arm)
	$(UV) run python -m tests.benchmark.harness.main --mode offline \
		--scenarios $(BENCH_SCENARIOS) $(if $(FLIP),--flip $(FLIP),) $(BENCH_RUN_ARGS)

# Needs the TEI sidecars reachable on loopback (benchmark-sidecars-up) plus a warm dense cache and
# the generator key (OPENCODE_API_KEY in the environment); the runner refuses to start against a
# cold cache.
benchmark-sidecars-up: ## Benchmark: publish the TEI sidecars on loopback (additive compose override)
	$(BENCH_COMPOSE) $(BENCH_OVERLAY) up -d pattern-tei-embed pattern-tei-rerank

# Provider defaults: Muse Spark 1.3 Contributor via the OpenCode Go gateway
# (OpenAI-compatible chat completions; key from OPENCODE_API_KEY, session header from
# GENERATOR_SESSION_ID) — the same default the compose stacks ship. History: MiniMax
# suffered repeated malformed-JSON generation faults during live Stage-0 arms
# (2026-09-27: three ArchitectureDesignResponse faults inside one 6-scenario window).
# Structured output runs through llama-index function calling, so the prompts ask for
# the response-schema function call by name — plain-text-JSON replies cost self-healing
# retries (~20-30 s each). Any GENERATOR_* value already in the environment wins.
# CONFIG_PATH pins the repo config.
#
# Reasoning servers: the config default points at the Docker-embedded entry points, which do not
# exist on a workstation, so the recipe points REASONING_*_CMD at the globally installed npm
# packages when they are present. Without them the pipeline degrades per call (visible as
# reasoning_health in the run manifest). The discovery runs inside the recipe's shell, so no
# other make invocation pays for `npm root -g`.
benchmark-live: ## Benchmark: in-process live run with full stage attribution
	@sh -c 'root=$$(npm root -g 2>/dev/null); \
		if [ -n "$$root" ] && [ -f "$$root/server-shannon-thinking/dist/index.js" ]; then \
			export REASONING_SHANNONTHINKING_CMD="[\"node\", \"$$root/server-shannon-thinking/dist/index.js\"]"; \
		fi; \
		if [ -n "$$root" ] && [ -f "$$root/@mettamatt/code-reasoning/dist/index.js" ]; then \
			export REASONING_CODE_REASONING_CMD="[\"node\", \"$$root/@mettamatt/code-reasoning/dist/index.js\"]"; \
		fi; \
		export CONFIG_PATH="$(CURDIR)/config/config.json"; \
		export GENERATOR_PROVIDER="$${GENERATOR_PROVIDER:-openai}"; \
		export GENERATOR_MODEL="$${GENERATOR_MODEL:-openai/muse-spark-1.3-contributor}"; \
		export GENERATOR_BASE_URL="$${GENERATOR_BASE_URL:-https://opencode.ai/zen/go/v1}"; \
		export GENERATOR_API_KEY="$${GENERATOR_API_KEY:-$${OPENCODE_API_KEY:-}}"; \
		export GENERATOR_SESSION_ID="$${GENERATOR_SESSION_ID:-architecture-pattern-mcp}"; \
		export EMBEDDER_BASE_URL="$(BENCH_EMBED_URL)"; \
		export EMBEDDER_API_KEY="$${EMBEDDER_API_KEY:-tei-noauth}"; \
		export RERANKER_BASE_URL="$(BENCH_RERANK_URL)"; \
		exec $(UV) run python -m tests.benchmark.harness.main --mode $(BENCH_MODE) \
			--scenarios $(BENCH_SCENARIOS) $(BENCH_RUN_ARGS)'

benchmark-analyze: ## Benchmark: analyze-only live run (hit/recall vs the full arm)
	$(MAKE) --no-print-directory benchmark-live BENCH_MODE=analyze

benchmark-e2e: ## Benchmark: black-box run against the running compose stack
	$(UV) run python -m tests.benchmark.harness.e2e \
		--scenarios $(BENCH_SCENARIOS) $(BENCH_RUN_ARGS) \
		$(if $(CLIENT_URL),--url $(CLIENT_URL),) \
		$(if $(CALL_TIMEOUT),--call-timeout-seconds $(CALL_TIMEOUT),)

# User-gated corpus expansion: drafts scenario candidates from the catalog records and writes
# data/benchmark-runs/drafts/full.draft.json for review — never committed, and the reviewed
# scenarios are hand-copied into tests/benchmark/scenarios/full.json. DRY_RUN=1 prints the prompt.
benchmark-draft: ## Benchmark: draft full.json scenario candidates from the catalog (user review gate)
	$(UV) run python -m tests.benchmark.harness.draft $(if $(DRY_RUN),--dry-run,) \
		$(if $(PER_FAMILY),--per-family $(PER_FAMILY),) $(if $(FAMILIES),--families '$(FAMILIES)',) \
		$(if $(DRAFT_OUT),--out $(DRAFT_OUT),)

# Exits 1 on a candidate-loss verdict (pre-registered rule in tests/benchmark/README.md).
benchmark-compare: ## Benchmark: compare two run dirs (A=<baseline> B=<candidate>)
	@[ -n "$(A)" ] && [ -n "$(B)" ] || { echo "usage: make benchmark-compare A=<baseline-dir> B=<candidate-dir>"; exit 2; }
	$(UV) run python -m tests.benchmark.harness.compare $(A) $(B) $(if $(ALLOW_MISMATCH),--allow-mismatch,)

##@ Maintenance
clean: ## Remove caches and build artifacts
	rm -rf .pytest_cache .ruff_cache dist build
	find . -type d -name __pycache__ -not -path "./.venv/*" -exec rm -rf {} +
