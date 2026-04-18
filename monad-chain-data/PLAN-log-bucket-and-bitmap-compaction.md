# Log Bucket And Bitmap Compaction Plan

This plan covers the next three commits for the `monad-chain-data` vertical
slice:

1. rename the current 10k directory partitioning from "sub-bucket" to
   "bucket"
2. add compacted directory bucket summaries and summary-first resolution
3. add compacted bitmap pages and page-first query reads

The target is to follow the important read/write shape from
`../roaring-monad/crates/finalized-history-query/` while keeping this slice
smaller where that makes review easier.

## Decisions

- Keep the larger local stream page size for now. Do not align page span with
  upstream in this stack.
- Defer open-page markers and recovery-specific machinery for now. Compaction
  in this stack remains ingest-driven.
- Use hard errors where appropriate instead of silently tolerating missing
  sealed summaries. We want correctness issues to surface during testing.
- Match the upstream compacted directory bucket shape, but prefer derive-based
  encoding/decoding over hand-rolled codecs where practical in
  `monad-chain-data`.

## Upstream References

These are the main upstream files to reference while implementing this stack:

- Directory compaction helpers:
  `../roaring-monad/crates/finalized-history-query/src/kernel/compaction.rs`
- Directory compaction driver:
  `../roaring-monad/crates/finalized-history-query/src/ingest/primary_dir.rs`
- Directory read preference order:
  `../roaring-monad/crates/finalized-history-query/src/core/directory_resolver.rs`
- Directory bucket shape:
  `../roaring-monad/crates/finalized-history-query/src/core/directory.rs`
- Bitmap page compaction:
  `../roaring-monad/crates/finalized-history-query/src/ingest/bitmap_pages.rs`
- Bitmap read preference order:
  `../roaring-monad/crates/finalized-history-query/src/query/bitmap.rs`
- Deferred for now:
  `../roaring-monad/crates/finalized-history-query/src/ingest/open_pages.rs`
  and
  `../roaring-monad/crates/finalized-history-query/src/ingest/indexed_family.rs`

## Commit 1: Rename To Single-Tier 10k Buckets

Goal: remove the old upstream two-tier naming from this local slice before we
start compacting anything.

### Scope

- Rename the current 10k directory unit from `sub_bucket` to `bucket`.
- Keep fragment behavior unchanged.
- Keep the current scannable fragment table behavior unchanged.
- Do not add compaction behavior yet.

### Expected local changes

- `src/kernel/primary_dir.rs`
  - rename `DIRECTORY_SUB_BUCKET_SIZE` to `DIRECTORY_BUCKET_SIZE`
  - rename `sub_bucket_start(...)` to `bucket_start(...)`
  - rename `load_sub_bucket_fragments(...)` to `load_bucket_fragments(...)`
  - update comments to distinguish:
    - bucket fragments: per-block rows in a 10k partition
    - compacted bucket summaries: future point-table summary artifact
- `src/kernel/tables.rs`
  - rename bucket-related APIs to match the new vocabulary
  - optionally add the future compacted bucket table binding now if it keeps the
    diff tidy, but do not read or write it yet
- `src/query/indexed.rs`
  - rename resolver/cache vocabulary to `bucket`
- tests
  - rename test names and constants to the new 10k bucket terminology

### Notes

This commit should stay close to rename-only. The point is to settle the
single-tier vocabulary before behavior changes.

## Commit 2: Add Compacted Directory Buckets

Goal: persist one compacted summary per sealed 10k bucket and make directory
resolution prefer that summary over fragments.

### Target shape

Follow the upstream compacted bucket shape from
`src/core/directory.rs`:

- `start_block: u64`
- `first_primary_ids: Vec<u64>`
- last entry is the sentinel `end_primary_id_exclusive`

In `monad-chain-data`, prefer derive-based encoding/decoding for this type
instead of a hand-written byte codec.

### Write path

On ingest, once `next_log_id` crosses a 10k bucket boundary:

1. load the sealed bucket's fragments
2. compact them into one bucket summary
3. persist the compacted summary

Important behavior:

- retain the fragments after compaction
- compaction is an acceleration artifact, not the only source of truth
- if a sealed bucket cannot be compacted from the expected fragments, return an
  error

### Read path

Directory resolution in `src/query/indexed.rs` should become:

1. try compacted bucket summary
2. if absent, fall back to bucket fragments

This follows the upstream preference order from
`src/core/directory_resolver.rs`, simplified for our single-tier model.

### Expected local changes

- `src/kernel/primary_dir.rs`
  - add compacted bucket summary type
  - add bucket compaction helper(s)
- `src/kernel/tables.rs`
  - add point-table binding for compacted bucket summaries
  - add `get_bucket(...)` and `put_bucket(...)` style APIs
- `src/api.rs`
  - ingest should trigger directory compaction after writing the current
    block's fragment(s)
  - compaction should use previous `next_log_id` and new `next_log_id`
    boundaries
- `src/query/indexed.rs`
  - resolver tries compacted bucket first, then fragments

### Tests

- compacts a sealed bucket once the ingest frontier crosses the 10k boundary
- resolves `log_id -> (block, local_ordinal)` from compacted bucket summaries
- falls back to fragments for the live frontier
- errors if a bucket expected to be sealed is internally inconsistent
- handles blocks spanning bucket boundaries correctly

## Commit 3: Add Compacted Bitmap Pages

Goal: persist compacted page blobs/meta for sealed stream pages and make query
bitmap loads prefer page summaries over per-block fragments.

### Target shape

Follow the upstream page split:

- page meta in metastore
- page bitmap blob in blob store
- per-block bitmap fragments retained for frontier fallback

We are intentionally not adding open-page marker tracking in this stack yet.

### Write path

On ingest:

1. keep writing per-block bitmap fragments as we do today
2. detect newly sealed pages from `from_next_log_id -> next_log_id`
3. compact each newly sealed page by merging all fragments for that page
4. write page meta and page blob

Because we are deferring open-page markers, the compaction trigger should be
derived from the current ingest transition plus pages touched during that
ingest. This is a deliberate divergence from upstream's more recovery-aware
approach.

### Read path

Bitmap loading in `src/query/bitmap.rs` should become:

1. if compacted page meta exists, load the page blob and use it
2. otherwise fall back to per-block bitmap fragments

For this stack, treat missing page blob after existing meta as a hard error.
This is stricter than a rollout-friendly fallback and is intentional for test
coverage.

### Expected local changes

- `src/kernel/bitmap.rs`
  - keep current page span constant
  - add any helpers needed for page compaction and page keying
- `src/kernel/tables.rs`
  - add page meta and page blob table bindings
  - add load/store APIs for compacted pages
- `src/api.rs`
  - ingest triggers page compaction after fragment writes
- `src/query/bitmap.rs`
  - prefer compacted page reads, then fragment fallback

### Tests

- compacts a page once the local ingest frontier crosses the page boundary
- query loads a compacted page when present
- query falls back to fragments for an unsealed frontier page
- hard error if page meta exists but page blob is missing
- cross-page indexed queries continue to work

## Design Tensions And Current Answers

### Why defer open-page markers?

Upstream uses open-page markers so sealed pages can be discovered and repaired
across crashes or ownership changes. That logic lives primarily in:

- `src/ingest/open_pages.rs`
- `src/ingest/indexed_family.rs`

`monad-chain-data` does not yet have the lease/publication/recovery envelope
that makes those markers necessary. Pulling them in now would make the stack
heavier without proving a new core data-model idea.

Current answer: defer markers and recovery here; revisit when the publication
and ownership slice lands.

### Why hard errors on missing sealed summaries?

The usual rollout-safe approach is:

- prefer summary
- if missing, fall back to fragments

That is useful for mixed-version deployments, but this local stack is being
used to expose correctness problems quickly.

Current answer:

- directory reads may fall back when the bucket is still frontier/unsealed
- once we believe a summary should exist for a sealed region, missing or
  inconsistent summary state should surface as an error in tests
- bitmap page meta without a corresponding page blob is an error

### Why keep fragments after compaction?

This matches the upstream artifact model: summaries are acceleration artifacts,
not replacements for source fragments. Retaining fragments keeps compaction
idempotent and makes later recovery work easier to layer in.

## Verification Expectations

Run verification after each commit for `monad-chain-data`:

- tests for `-p monad-chain-data`
- fmt
- clippy for `-p monad-chain-data`

Add targeted tests for each commit before relying on the end-to-end query path
as the only signal.
