# Makefile rule reference

A detailed explanation of every `make` rule in this repository. For a quick
overview run `make help`.

> **Authority note:** if anything in this document disagrees with the
> `Makefile`, the `Makefile` is authoritative. This doc is a convenience, not
> a gate.

## Conventions

**Prefix families.** Targets that belong to one purpose share a stem, so
tab completion (`make check-<TAB>`) surfaces them as a unit:

| Family | Purpose | Members |
|---|---|---|
| `check-*` | static analysis quality gates (side-effect free) | `check-lint`, `check-static-typing`, `check-deadcode`, `check-depcheck` |
| `test-*` | runs pytest (unit + executable oracles) or mutmut | `test-unit`, `test-oracles`, `test-mutations` |
| `verify-*` | formal-model / external-tool audits | `verify-fizz`, `verify-fizz-simulation`, `verify-ledger`, `verify-cross-consistency`, `verify-all` |
| `docker-*` | container build / publish / lifecycle | see below |
| `install*`, `client*`, `help`, `clean` | singletons / small pairs, no family | — |

**Aggregators.** Each family has a one-command entry point: `check-all`,
`test-all`, `verify-all` (and `docker-build-all` / `docker-publish-all`).
Aggregators **echo a `==> [n/m] <target>` banner before each step** and run
their members strictly sequentially via recursive `make` — fail-fast by
cost (cheap checks first), and a failing step is identifiable from its
banner. Aggregators are **side-effect free**: `check-lint-fix`-style
auto-fixing targets must never join a gate (a gate must not mutate the
working tree). `test-mutations` is deliberately outside `test-all` — mutmut
is a manual/nightly gate (ephemeral toolchain, long runtime), not a PR-time
one.

**Opt-in gating.** Heavy toolchains self-skip so local environments without
them never break the standard gate set:

No custom environment variables are required for local development.

**Removed targets.** `lint-fix` (and its `check-lint-fix` successor idea) was
removed from the project. To auto-fix, run the tools directly:
`uv run ruff check --fix .` and `uv run ruff format .`.

---

## Setup

### `install`
`uv sync` — syncs the locked dependency set into `.venv` (the `dev` group is
included by default). Implicit prerequisite of every target that needs the
toolchain (`check-static-typing`, `test-unit`, `test-oracles`).

### `install-mcps`
`npm install -g server-shannon-thinking@0.1.1 @mettamatt/code-reasoning@0.8.1`
— installs the two reasoning MCP servers for local development. Docker images
embed them at build time, so this is only needed for local non-container runs.

### `help`
Default goal. Renders the target list grouped by the `##@` section banners.

---

## Quality (`##@ Quality`)

All `check-*` gates are read-only over the working tree. CI runs them on
every push/PR; `make check-all` is the one-liner for local use.

### `check-lint`
`uv run ruff check .` — style and lint rules over the whole repo.

### `check-static-typing`
`uv run mypy --strict` — strict static typing, scoped to `src/` only
(`tests/`, `examples/` currently unchecked). `--strict` is redundant with
`[tool.mypy] strict=true` but kept explicit so the gate survives future
config edits. AGENTS.md: must exit 0 before finishing any task.

### `check-deadcode`
`uv run vulture src examples whitelist.py --min-confidence 80` — dead-code
scan. Decorators that register callables with a framework (llama-index
Workflow `@step`, pydantic `@field_validator`/`@model_validator`, FastMCP
`@*.resource`/`@*.prompt`) are excluded via `VULTURE_IGNORE_DECORATORS`
(the decorated symbol is live without a static call site). `whitelist.py`
holds accepted false positives — keep it in sync.

### `check-depcheck`
`uv run deptry .` — dependency hygiene: declared-but-unused, imported-but-
undeclared (DEP001), and transitive-leak detection. Known intentional
exemptions live in `[tool.deptry.per_rule_ignores]` (pyproject.toml):
`litellm`/`workflows`/`mcp` arrive transitively, `mutmut` is installed
ephemerally by `test-mutations`.

### `check-all`
Aggregator: `check-lint`, `check-static-typing`, `check-deadcode`,
`check-depcheck`. The standard pre-push and CI quality gate.

---

## Tests (`##@ Tests`)

Two sub-families: `test-*` executes the test suite (pytest or mutmut);
`verify-*` runs formal-model tools and external audits.

### `test-unit`
`uv run pytest tests/unit/ tests/test_config.py tests/test_pyproject.py tests/schemas/ -v` — the 900+ unit tests in `tests/unit/` plus the config suites at the `tests/` top level and the schema suites in `tests/schemas/`. This
is the behavioural oracle that defines "no runtime behaviour change" for
every refactor (layer L1 in docs/verification.md).

### `test-oracles`
`uv run pytest tests/verification/ -v` — the executable-oracle suite in
`tests/verification/`: L1 secret canary, L2 Hypothesis property oracles,
L3 bug-garden kill checks, L4 frozen-trace replay, L6
deterministic simulation. Designed to pass regardless of whether the heavy
verification toolchain (fizz) is installed.

### `test-mutations`
L3 mutation testing via mutmut over the Tier A/B/C modules, plus the
planted-bug gardens (the vacuity authority). Runs mutmut ephemerally
(`uv run --with mutmut` — deliberately not a project dependency) through
`verify/mutmut/mutmut_compat.py`, which patches mutmut 3.x for this repo's
`src.*` package layout. **Manual/nightly only** — heavy; CI runs it as a
separate advisory job (`.github/workflows/verification.yml#mutmut-sweep`).

### `test-all`
Aggregator: `test-unit` + `test-oracles`. The PR-time test entry point.
`test-mutations` stays outside on purpose (see Conventions).

### `verify-fizz` — L4
Runs `fizz` exhaustively over every `verify/fizz/*.fizz` model (bounds per
`fizz.yaml`). Requires the `fizz` binary (or
`FIZZ=scripts/fizz-docker.sh`). CI-authoritative for control-flow claims
(J-1/J-2/J-3/J-4, P-1, FP-2..FP-5, FC-1/FC-2, RUN-1/RUN-3/RUN-4/C-1,
E5F-1..E5F-4, TEI-1/RET-1, FUS-1..FUS-3, DL-2..DL-5 — see
`verify/fizz/README.md`). fizz v0.5.3 exits 0 even on invariant failure
(only panics exit non-zero), so the gate captures each run's output and
requires the `PASSED: Model checker completed successfully` verdict line
in addition to a zero exit — `|| exit 1` alone would be vacuous. Verified
non-vacuous: the FG-01 `GUARDED=False` flip fails the gate (first
provisioning run, 2026-09-10; the flip's kill authority now lives in
`jobs_runner.fizz`, where the W0-1 terminal-write race is the genuine
second-write path — re-validated 2026-09-10).

**Isolation:** each spec runs through `scripts/fizz-check.sh`, which copies
`verify/fizz/` (specs + `fizz.yaml`) into a private temp dir
(`verify/fizz/.fizz-run-XXXXXX`, removed on exit) and runs the checker
there. The compiled `.json` ASTs and `out/` graphs are therefore per-run
ephemera — concurrent gate runs cannot clobber each other's compiled
artifacts, and an aborted run cannot leave stale state behind. A broken
spec fails the gate with an explicit `verify-fizz: FAILED: <spec> (exit N)`
line (verified: the `jobs_runner.fizz` `GUARDED=False` flip trips it).

### `verify-fizz-simulation` — L4
Seeded parallel FizzBee simulation (`fizz -x --seed $(date +%s) --parallel
$(nproc)`) over all specs — the nightly statistical relief valve for the
exhaustive checks, with the same per-spec temp-dir isolation via
`scripts/fizz-check.sh`. Simulation mode prints no PASSED verdict on
success, so the gate fails on any `FAILED` line or non-zero exit; a lucky
seed can miss a violation (statistical by design — the exhaustive target is
the authority).

### Deductive-verification target — L5 (removed)

The L5 deductive-verification target over the annotated decision cores was
removed in September 2026 together with the contract-vocabulary stub package
and the coverage-report script.  The decision-module properties formerly
verified there are pinned by the L1/L2 oracles instead (docs/verification.md
L5).

### `verify-import-inventory` — L7 (script, not a make target)
`scripts/import_inventory.py --check tests/verification/snapshots/import_inventory.txt`
— slopsquatting defence: diffs the actual third-party import roots against a
checked-in snapshot; a new package name fails the build until a human
reviews and updates the snapshot. The drift gate is planned but not yet
wired as a make target.

### `verify-ledger` — L8
`scripts/verify_ledger.py` — property-ID ledger consistency: every property
ID referenced in an artifact must have a `verify/fizz/README.md` ledger row,
and every row must reference an existing artifact or be explicitly deferred.

### `verify-cross-consistency` — L8
`scripts/cross_consistency.py` — NL-Doc/docstring cross-consistency over
the decision modules (`SCOPE_FILES`: `src/text_validation.py`,
`src/design_normalization.py`; mechanical subset always on; the LLM
comparison activates via `ARCH_CONSISTENCY_MODEL`, checker identity pinned
per run). Advisory; findings are leads to triage, not failures.

### `verify-patterns`
`scripts/verify-patterns.sh` — validates every `pattern/*.json` against
`docs/pattern-schema.json` via ajv-cli (`ajv validate -s <schema> -d
"pattern/*.json" --all-errors`; the glob stays quoted so ajv expands it).
Requires the npm toolchain (`npm install -g ajv-cli`); exits non-zero on
the first schema violation.

### `verify-all`
Aggregator over the four `verify-*` targets. Nightly entry point — safe on
toolchain-less boxes because the gated members self-skip (see Conventions).

---

## Demo (`##@ Demo`)

### `client-analyze`
Runs the pipes-and-filters analyze-only client demo
(examples/architecture_client.py --tool analyze) against
`http://localhost:8820/mcp` — synchronous `analyze_architecture`
(recommended style, selected patterns, matched domains; generate/evaluate are
skipped). Direct client, so it has no client-side idle timeout; use
`client-design` for the full design artifact or `client-async` when the host
imposes its own timeout.

### `client-design`
Runs the full design client demo (examples/architecture_client.py --tool
design) against `http://localhost:8820/mcp` — synchronous
`design_architecture` (analyze → generate → evaluate → refine, 5–10 min).
Direct client, so it has no client-side idle timeout; `client-async` is the
production-safe pattern for hosts that impose one.

### `client-async`
Runs the async job trio demo (`examples/architecture_client_async.py`) —
`submit_architecture_design_job` + `get_architecture_design_status`
polling, the production-safe pattern for long requests.

---

## Docker (`##@ Docker`)

Images: the MCP server (`architecture-pattern-mcp`) plus the TEI sidecars —
a `-gpu` CUDA pair (`architecture-pattern-tei-embed-gpu`,
`architecture-pattern-tei-rerank-gpu`, sm_61 minimum) and a `-cpu` candle
pair (`architecture-pattern-tei-*-cpu`) serving the same safetensors repos.
Version tag is derived from `pyproject.toml`. Registries: Docker Hub
(`olkowa/*`) and GHCR (`ghcr.io/olk/*`); only the `-gpu` pair is published
(shared `-gpu` repos with the sibling `design-pattern-mcp`).

### `docker-build`
Builds the MCP server image (production target), tagged with the project
version and `latest`.

### `docker-build-tei-*`
Per-image builds: `docker-build-tei-embed-gpu`, `docker-build-tei-embed-cpu`,
`docker-build-tei-rerank-gpu`, `docker-build-tei-rerank-cpu`. The embed builds
forward `EMBED_MODEL_REPO` / `EMBED_POOLING` / `EMBED_DTYPE`; the `-gpu`
builds also forward `CUDA_COMPUTE_CAP` (default 61). All four read the HF
token from `~/.cache/hf_token` via a BuildKit secret when present.

### `docker-build-tei` / `docker-build-tei-cpu`
Aggregators: the CUDA pair (the default) / the CPU pair.

### `docker-build-all`
Aggregator: `docker-build` + `docker-build-tei` + `docker-build-tei-cpu`.

### `docker-publish`
`docker-build`, then refuses on a dirty git tree, pushes the server image to
Docker Hub + GHCR (version + latest tags), creates annotated git tag
`v<version>` if absent, and pushes the tag.

### `docker-publish-tei`
`docker-build-tei`, then pushes the GPU pair to both registries.

### `docker-publish-all`
Aggregator: `docker-publish` + `docker-publish-tei`. Re-running after a
failed push is safe — already-uploaded layers are cache hits.

### `docker-up` / `docker-up-gpu` / `docker-up-cpu` / `docker-down`
Start (`up -d --build`) / stop the compose stack
(`docker/docker-compose.yml`); serves on :8820. `docker-up` is an alias of
`docker-up-gpu` (the GPU lane, the default); `docker-up-cpu` merges
`docker/docker-compose.cpu.yml` for GPU-less hosts.

### `docker-logs` / `docker-logs-follow`
One-time / following logs of the MCP server service.

### `docker-rm`
Removes the local server image (version tag).

---

## Maintenance (`##@ Maintenance`)

### `clean`
Removes `.pytest_cache`, `.ruff_cache`, `dist/`, `build/`, and all
`__pycache__/` outside `.venv/`. (Does not remove `mutants/` — that is
regenerated wholesale by `test-mutations` and gitignored.)

---

## CI matrix

| Target(s) | Workflow | When |
|---|---|---|
| `check-lint` (as `uv run ruff check .`), `check-static-typing` (as `uv run mypy --strict`) | `ci.yml` #Lint & Type Check | every push/PR |
| `check-deadcode`, `check-depcheck` | `ci.yml` #Dead Code & Dependency Hygiene | every push/PR |
| `test-unit` (as `make test-unit`) | `ci.yml` #Unit Tests | every push/PR |
| `test-unit` | `verification.yml` #unit-suite | nightly + manual dispatch |
| oracle suite (as `make test-oracles`), `verify-ledger`, `verify-cross-consistency` | `verification.yml` #bug-gardens | nightly + manual dispatch |
| `test-mutations` | `verification.yml` #mutmut-sweep | nightly (advisory, 180-min cap) |
| `verify-fizz` | `verification.yml` #verify-fizz | nightly (advisory) |
| `check-all`, `test-all`, `verify-all`, demo/docker targets | — | local / release use |

---

## Local workflow cheat sheet

```bash
make install                    # first time
make check-lint                 # while iterating (fast)
make check-all                  # before pushing (lint + types + dead code + deps)
make test-unit                  # every commit
make test-oracles               # pre-push
make test-mutations             # occasionally / before risky merges (slow)
make verify-fizz                # after control-flow changes (needs fizz)
make docker-build-all           # before first docker-up or after dep changes
make docker-up                  # serve on :8820
make docker-logs-follow         # tail logs
make docker-down                # stop
make clean                      # clear caches
```
