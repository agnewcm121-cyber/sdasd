# Roadmap: engine generalization

Extract the monotonic-ID + bitmap-index + ID→block reverse-mapping engine
out of the logs domain so transactions, traces, and transfers can be
added as parallel consumers without touching engine code.

## Background

queryX defines four domains that share the same indexing pattern: assign
monotonic IDs to records, build per-value bitmap indexes for one or more
indexed fields, maintain an ID→block reverse mapping for materialization,
seal and compact at block boundaries.

Today only logs is implemented. The kernel is mostly domain-agnostic
already; coupling concentrates in three places:

- field extraction (`stream_entries_for_log` hardcodes `addr` + `topic0..3`)
- the indexed-clause AST (`IndexedLogClause`)
- record codec (`RawLogEntry`)

The rest — bitmap compaction, directory buckets, page sealing, ID
resolution — operates over generic primitives.

Reference impl: `../roaring-monad/crates/finalized-history-query/src/`,
which runs three domains over a shared engine.

## Target shape

Three layers with a sharp boundary:

| Layer | Module | Knows about |
|---|---|---|
| Engine | `src/engine/` | Generic primitives only |
| Per-domain consumer | `src/logs/` (later `src/txs/`, ...) | Field schema, codec, filter, indexed + scan query orchestration |
| Service orchestration | `src/api.rs` | Multi-family fan-out |

`src/engine/` contains submodules `family_tables`, `family`, `clause`,
`bitmap`, `primary_dir`, `ingest`, `query`. The submodules are declared
without `pub mod`, making them invisible outside `engine/`. The external
surface is controlled by a single `pub use` block in `engine/mod.rs`:

```rust
pub use family::Family;
pub use family_tables::{FamilyTables, BlockIngestPlan, /* ... */};
pub use clause::{IndexedClause, IndexedFilter};
```

Module-level privacy does the work; we don't need to litter the engine
internals with `pub(crate)` / `pub(super)`. Everything in `engine/`
internals can be `pub` for cross-submodule sharing without leaking out.

Engine surface is one struct, one trait, one value type:

```rust
// src/kernel/family_tables.rs
pub struct FamilyTables<M, B> { /* dir, streams, open_pages */ }

impl<M: MetaStore, B: BlobStore> FamilyTables<M, B> {
    pub fn new(meta: M, blob: B, family: Family) -> Self;
    pub async fn append_block(&self, plan: BlockIngestPlan) -> Result<...>;
    pub async fn compact_after_seal(&self, ...) -> Result<()>;
    pub async fn load_clause_bitmap(&self, clause: &IndexedClause, ...) -> Result<RoaringBitmap>;
    pub async fn resolve_id_to_block(&self, id: u64) -> Result<(u64, u32)>;
}

// src/kernel/clause.rs
pub struct IndexedClause { pub kind: &'static str, pub values: Vec<Bytes> }

pub trait IndexedFilter {
    type Record;
    fn indexed_clauses(&self) -> Vec<IndexedClause>;
    fn matches(&self, record: &Self::Record) -> bool;
}
```

Storage namespacing: a central `Family` enum with `prefix_str()`. Engine
table IDs are built as `<prefix>_<role>` (e.g. `log_dir_bucket`,
`tx_dir_bucket`). The engine never branches on `Family`; it receives the
prefix at construction.

IDs: `PrimaryId(u64)` underneath, with per-family newtypes (`LogId`,
later `TxId`, ...). No declarative macro until N=3 and the variation is
visible.

## Items

### 0. Reorganize into src/engine/

- Move `src/kernel/*`, `src/ingest/*`, and the engine-portion of
  `src/query/*` (`bitmap.rs`, `directory_resolver.rs`, `window.rs`)
  under `src/engine/`
- Move `src/query/indexed.rs` and `src/query/runner.rs` to `src/logs/`;
  these are per-domain query orchestrators (construct `QueryLogsResponse`,
  use `LogMaterializer`, reference log-specific types), not engine code
- `src/engine/mod.rs` declares submodules without `pub mod` and
  re-exports the focused external surface
- Pure file moves + `mod` / `use` rewrites; no logic changes

After this commit, `engine/` still contains logs-specific leakage
(`stream_entries_for_log` in `engine/bitmap.rs`, `IndexedLogClause` in
`engine/clause.rs`). Subsequent commits clean that out.

### 1. Typed engine substrate

- `PrimaryId(u64)` in primitives; `LogId` becomes a newtype
- `Family` enum (`Log` only) with `prefix_str()`
- Rename + parameterize: `LogTables` → `FamilyTables<M, B>`,
  constructor takes `Family::Log`, builds table IDs via prefix
- No logic moves; pure rename + parameterize

### 2. Move logs-specific extraction out of the kernel

- `stream_entries_for_log` moves from `src/kernel/bitmap.rs` to
  `src/logs/ingest.rs`
- Engine accepts `(stream_kind, value)` tuples constructed by the
  caller; stops knowing about "address" or "topic"

Smallest commit that severs a real domain coupling.

### 3. Generalize indexed clauses

- `IndexedLogClause` → `IndexedClause { kind, values }` in
  `src/kernel/clause.rs`
- `LogFilter → Vec<IndexedClause>` translation lives in
  `src/logs/materialize.rs`
- Query bitmap-loading code stops referencing log-specific clause types

### 4. IndexedFilter trait

- Defined in `src/kernel/clause.rs` alongside `IndexedClause`
- `LogFilter` implements `indexed_clauses` and `matches`
- Query runner becomes generic over `F: IndexedFilter`

### 5. Consolidate engine API onto FamilyTables methods

- Pull free functions in `src/ingest/bitmap_compaction.rs`,
  `src/ingest/directory_compaction.rs`, `src/query/bitmap.rs`,
  `src/query/directory_resolver.rs` onto `FamilyTables` impl
- Public engine surface after this: `FamilyTables<M, B>` +
  `IndexedClause` + `IndexedFilter`

## Stacking

Linear `#0 → #1 → #2 → #3 → #4 → #5`. Each commit is independently
shippable and tests stay green at every step.

After landing, the next stack introduces transactions ingestion as a
parallel `src/txs/` module.

## Design decisions

**Value-driven engine, not trait-dispatched.** A single `IndexedFamily`
trait that captured every per-family contract was considered and
rejected: we have one consumer and would design seams against guesses,
roaring-monad shipped three domains without it, and async + generic
associated types have real ergonomic costs in Rust. The single trait
concession is `IndexedFilter`, which bundles two query-side functions
into one contract.

**Tighter API surface than roaring-monad.** Roaring-monad's engine is a
collection of free functions consumers call in a specific implicit
sequence. We fold the public surface onto `FamilyTables` methods.
Discoverable, harder to mis-sequence.

**`Family` enum + prefix string, not per-domain table specs.** The
schema across families is identical; per-domain types would imply
divergence in shape that doesn't exist. `Family::prefix_str()` is the
canonical list of valid prefixes.

**Generic `IndexedClause` value, not domain-specific clause AST.**
`{ kind: &'static str, values: Vec<Bytes> }` handles all queryX field
widths (20-byte addresses, 32-byte topics, 4-byte selectors). Boolean
predicates (`isTopLevel`) encode as a single-value index (`0x01`).

**No `T` type parameter on `FamilyTables`.** Roaring-monad parameterizes
over a per-page metadata type but uses the same concrete type for all
families. Drop the parameter; re-introduce when actually needed.

**Generalize now, not after txs lands.** The logs implementation is the
most deeply understood it will ever be at this point, and migration cost
is bounded by one consumer. The constraint "txs lands without touching
the engine" is the forcing function: if we got the engine surface
wrong, it'll surface immediately and we rewrite history.

## Verification

When transactions ingestion lands as the next stack:

| Touched? | Code |
|---|---|
| **No** (engine — must not change) | Anything under `src/engine/` |
| **Yes** (wiring — expected) | Top-level `Tables` bundle, `BlockRecord`, `Family` enum, `api.rs::ingest_block` |
| **Yes** (new code) | `src/txs/*` |

If implementing transactions requires touching the engine row, the
engine surface is wrong; rewrite this stack rather than patch around it.

## Deferred to the txs-intro stack

- `BlockRecord` shape changes from `logs: FamilyWindowRecord` to
  `Option<FamilyWindowRecord>` per family with a flags-byte encoding.
  Lands when there is a second family to populate it. `Option` is
  preferred over plain values because some deployments may omit
  expensive families (traces in particular).
- `Tables` struct grows `tx_streams: FamilyTables<M, B>` etc.
- `api.rs::ingest_block` grows the per-family fan-out.

## Explicit non-goals

- Declarative macro for ID newtypes — defer until N=3
- Per-family deployment toggles (runtime skipping of a family's
  ingest) — `Option<FamilyWindowRecord>` leaves the door open;
  wiring it up is a separate change
- Generic materialize layer — per-domain record codecs stay in their
  own modules; cost outweighs benefit
- `eth_queryBlocks` — no indexed fields, doesn't need the engine
