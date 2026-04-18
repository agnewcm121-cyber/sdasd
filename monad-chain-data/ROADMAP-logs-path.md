# Roadmap: logs-path queryX substrate completion

Near-term work to close substrate-side gaps for `eth_queryLogs` and the
adjacent `eth_queryBlocks` surface, up to the boundary where the RPC crate
takes over (transport, tag resolution, field-selection syntax, projection).

## Already shipped (for reference)

- `from`/`to` spec semantics with order-dependent resolution
- `QueryLimits` on the service with `-32005`-shaped errors
- `cursor_block` + reorg metadata (`hash`, `parent_hash`) on every `BlockRef`
  in `QueryLogsResponse`
- Descending traversal end-to-end

## Items

### 1. EVM block header artifact

Persist the full stored EVM header per block.

- New `block_header` table, keyed by `block_num`, with codec
- `FinalizedBlock` ingest envelope gains a header field
- Ingest writes the header alongside `BlockRecord`
- Read accessor on the tables bundle

Today `BlockRecord` only carries `{number, hash, parent_hash, logs_window}`.
Fields like `timestamp`, `gasLimit`, `gasUsed`, `stateRoot` are not stored.
Prerequisite for #3 and #4.

### 2. Block-hash → number index

Point-lookup table keyed by `block_hash` → `block_num`.

- New `block_hash_index` table
- Ingest writes the entry alongside `BlockRecord`
- Accessor on the tables bundle

Unblocks hash-based request bounds and point block-by-hash reads.
Independent of #1; slottable anywhere in the stack.

### 3. Blocks relation on `query_logs`

Substrate-side join for the `blocks` relation.

- `QueryLogsResponse` gains a deduped `blocks: Vec<EvmBlockHeader>`
- Substrate batches by distinct `block_num` from the returned log page
- RPC projects the requested subset of header fields

Substrate owns batching and dedup; RPC owns field projection. Depends on #1.

### 4. `query_blocks` substrate

Finalized range scan over the block-header artifact.

- Same envelope as `query_logs`: spec `from`/`to` semantics, limit,
  block-alignment, `cursor_block` pagination
- No filter (`eth_queryBlocks` spec does not support filtering)

Depends on #1.

## Stacking

Linear stack `#1 → #2 → #3 → #4` works. `#2` is slottable independently.

## Explicit non-goals

- Tx relation on log queries — blocked on txs family (separate slice)
- Hand-rolled log wire / `LogRef` migration — deferred until post-feature settle
- Field selection syntax parsing — RPC-layer concern
- Tag resolution (`latest`, `finalized`, etc.) — RPC-layer concern
