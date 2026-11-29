# Pattern catalog — architecture-pattern MCP server

128 patterns, one `*-architecture.json` file each in the server's pattern
directory (the loader reads `*-architecture.json` only). Generated from the
implementation: names equal `ArchitectureStyle` enum values and are the exact
strings for `style` / `override_style` / `selected_patterns` /
`get_architecture_pattern(name)` / `overview.style`.

## Where names come from

The JSON `name` field is authoritative — the server looks patterns up by
content name, and filenames do not derive reliably: 8 of the 128 files
break a strip-the-suffix rule in both directions
(`saga-pattern-architecture.json` holds `saga`;
`kappa-architecture.json`, `lambda-architecture.json`,
`reactive-architecture.json`, `reflection-architecture.json`,
`service-oriented-architecture.json`, `task-control-architecture.json` and
`zero-trust-architecture.json` each hold a longer `-architecture` name).
Never guess a name from a filename — copy it from the catalog below or
from `list_architecture_patterns`.

Eight names end in `-architecture` (marked with `*` below) —
pass them exactly as listed.

## Categories

10 `PatternCategory` values; the count is the `list_architecture_patterns`
result size when filtering by that category. The largest category (23) fits
OMP's device-output cap; the unfiltered catalog (128, ~22 KB) does not —
always filter.

### messaging (9)

`actor-based`, `broker`, `ccip-messaging`, `enterprise-service-bus`,
`event-driven`, `flashbots-protect`, `layerzero-omnichain`,
`reactive-architecture` *, `wormhole-messaging`

### structural (22)

`background-sync`, `clean-architecture` *, `client-server`, `edge-computing`,
`hexagonal`, `layered-monolith`, `microkernel-plugin`, `microservices`,
`microservices-sprawl`, `model-view-controller`, `modular-monolith`,
`monolithic`, `mtls`, `offline-first`, `optimistic-rollup`, `plasma`,
`secretless-connector`, `sidecar`, `sidechain-validator`, `validium`,
`zero-trust-architecture` *, `zk-rollup`

### cloud (12)

`auto-scaling`, `container-pattern`, `device-lifecycle`, `device-shadow`,
`external-configuration-store`, `hybrid-cloud`, `multi-cloud`,
`operator-pattern`, `rollup-as-a-service`, `secrets-management`,
`serverless`, `static-content-hosting`

### data (23)

`command-query-responsibility-segregation`, `compactor`, `data-mesh`,
`data-timestamping`, `database-per-service`, `database-sharding`,
`dataset-tracker`, `eip4844-blobs`, `event-sourcing`,
`flow-interruption-detector`, `lag-detector`, `lambda-architecture` *,
`late-data-detector`, `on-chain-aggregation`, `shared-database`,
`skew-detector`, `space-based`, `stateful-processing`, `static-joiner`,
`time-series-iot`, `vertical-partitioner`, `vertical-partitioner-removal`,
`write-ahead-log`

### ai_cognitive (5)

`aiml-centric`, `blackboard`, `feature-engineering-pipeline`,
`reflection-architecture` *, `rule-based-system`

### specialized (12)

`blue-green-deployment`, `canary-deployment`, `carbon-credit-tokenization`,
`chaos-engineering`, `fault-tolerance`, `green-blockchain-patterns`,
`liquid-restaking-lrt`, `load-balancing`, `multi-stage-deployment`,
`sla-misses-detector`, `strangler-fig`, `tokenization`

### api_gateway (4)

`api-gateway`, `backend-for-frontend`, `request-batch`, `valet-key`

### coordination (20)

`blockchain-based`, `burn-mint-bridge`, `failover`, `half-sync-half-async`,
`light-client-bridge`, `lock-mint-bridge`, `master-slave`,
`mev-boost-pattern`, `mev-share-pattern`, `multi-signature`,
`native-restaking-eigenlayer`, `optimistic-bridge`, `oracle-pattern`,
`pos-energy-efficiency`, `saga`, `service-mesh`,
`service-oriented-architecture` *, `smart-contract-pattern`, `state-channel`,
`task-control-architecture` *

### dataflow (17)

`batch-integration`, `batch-processing`, `change-data-capture`,
`dynamic-joiner`, `dynamic-late-data-integrator`, `event-time-processing`,
`full-loader`, `incremental-loader`, `kappa-architecture` *,
`passthrough-replicator`, `pattern-matching-cep`, `pipe-and-filter`,
`stateful-sessionizer`, `stream-bridging`, `streaming-processing`,
`watermark-pattern`, `windowing-pattern`

### presentation (4)

`micro-frontend`, `presentation-abstraction-control`, `progressive-web-app`,
`responsive-design`

## Companion vocabularies

- **Styles:** the 128 names above ARE the `ArchitectureStyle` enum —
  no separate style list exists.
- **Domains:** 372 `ArchitectureDomain` slugs (problem-space tags such as
  `data-processing`, `e-commerce-platforms`, `iot-data-processing`) drive
  retrieval; they are free-form input strings, not a closed list the skill
  needs to enumerate. `list_architecture_patterns(domain=...)` matches
  against each pattern's `suitable_domains`.
