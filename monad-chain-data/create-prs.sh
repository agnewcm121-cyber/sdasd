#!/usr/bin/env bash
# Creates the 5 stacked PRs for the monad-chain-data logs-path roadmap
# slice. Each PR's base is the previous branch in the stack.
set -euo pipefail

gh pr create \
  --base master \
  --head jhow/chain-data/block-header-artifact \
  --title "Persist EVM block header artifact per block" \
  --body "$(cat <<'EOF'
Stack position: 1/5 — base: `master`

Adds a new point-table `block_header` keyed by `<block_num>` that stores
the full stored EVM header for each finalized block. This is the shared
header artifact that upcoming surfaces (`block_header` relation on
`query_logs`, `query_blocks`) depend on; today `BlockRecord` only carries
`{number, hash, parent_hash, logs_window}`, so fields like `timestamp`,
`gasLimit`, `gasUsed`, `stateRoot` are not addressable.

`FinalizedBlock` gains an owned `header: EvmBlockHeader`; `ingest_block`
writes the header through `BlockTables::store_header` before any log
family artifacts, matching the shared-first ordering in
roaring-monad/docs/storage-model.md. Ingest also validates that
`header.number == block_number` and `header.parent_hash == parent_hash`,
rejecting malformed envelopes so readers can trust `header.number`.

`EvmBlockHeader` is a re-export of `alloy_consensus::Header`. Its
handwritten RLP Encodable/Decodable impls are canonical and interop with
external EVM tooling (`keccak256(rlp(header)) == block_hash`).
Persistence uses `alloy_rlp::encode` for writes and
`<alloy_consensus::Header as alloy_rlp::Decodable>::decode` for reads.
`BlockRecord` remains the source of truth for block identity
(block_hash, parent_hash); the header artifact carries the remaining EVM
fields.
EOF
)"

gh pr create \
  --base jhow/chain-data/block-header-artifact \
  --head jhow/chain-data/block-hash-index \
  --title "Index block_hash to block_number on ingest" \
  --body "$(cat <<'EOF'
Stack position: 2/5 — base: `jhow/chain-data/block-header-artifact`

Adds a point-lookup table keyed by block hash so callers can resolve a
hash to its block number without scanning. Wired into BlockTables and
written from ingest_block alongside the block record. Unblocks
hash-based request bounds and point block-by-hash reads.
EOF
)"

gh pr create \
  --base jhow/chain-data/block-hash-index \
  --head jhow/chain-data/query-logs-blocks-relation \
  --title "Join blocks onto query_logs pages" \
  --body "$(cat <<'EOF'
Stack position: 3/5 — base: `jhow/chain-data/block-hash-index`

Adds the blocks relation to query_logs: when the caller sets
relations.blocks on the request, the response carries a deduped,
ascending-by-number vec of `Block { hash, header }` entries for the
blocks that contributed logs in this page. Hash comes from the
BlockRecord since `alloy_consensus::Header` does not carry the hash.

Relations are packaged in a dedicated `LogsRelations` struct so adding
the next relation (transactions, traces) extends the shape without
churning the request envelope. Block-side types and helpers live in a
new `src/blocks.rs` module — the natural home for cross-family
block-query machinery.
EOF
)"

gh pr create \
  --base jhow/chain-data/query-logs-blocks-relation \
  --head jhow/chain-data/hoist-query-envelope \
  --title "Hoist shared query envelope primitives" \
  --body "$(cat <<'EOF'
Stack position: 4/5 — base: `jhow/chain-data/query-logs-blocks-relation`

Extracts three primitives now shared by query_logs (and, in the next
commit, query_blocks):

- `ResolvedBlockWindow::resolve` takes the (from, to, order) fields
  directly instead of a `QueryLogsRequest` reference, removing the
  coupling between a primitive and a specific query type
- `ResolvedBlockWindow::iter(order)` hoists the local `block_range`
  helper from `query/runner.rs`
- `QueryLimits::check_limit` encapsulates the `limit == 0` and
  `limit > max_limit` checks previously inlined in query_logs

No behavior change: the query_logs path is the only caller and its
semantics are unchanged.
EOF
)"

gh pr create \
  --base jhow/chain-data/hoist-query-envelope \
  --head jhow/chain-data/query-blocks \
  --title "Add query_blocks substrate over the block-header artifact" \
  --body "$(cat <<'EOF'
Stack position: 5/5 — base: `jhow/chain-data/hoist-query-envelope`

Adds a finalized range-scan query for block headers mirroring the
envelope of query_logs: queryX spec from/to semantics, limit, and
cursor_block pagination. The spec does not define filters or relations
for `eth_queryBlocks`, so the request carries only the range envelope.

Types and executor live in `src/blocks.rs` alongside the block-relation
helper from the previous commit.
EOF
)"
