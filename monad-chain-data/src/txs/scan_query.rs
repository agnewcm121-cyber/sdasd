// Copyright (C) 2025 Category Labs, Inc.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

use crate::{
    engine::{query::family_runner::execute_unfiltered_block_family_query, tables::Tables},
    error::Result,
    primitives::range::ResolvedBlockWindow,
    store::{BlobStore, MetaStore},
    txs::{QueryTransactionsRequest, QueryTransactionsResponse, TxMaterializer},
};

/// Walks blocks in query order, applying `TxFilter` to each block's txs.
pub(crate) async fn execute_unfiltered_block_tx_query<M: MetaStore, B: BlobStore>(
    tables: &Tables<M, B>,
    request: &QueryTransactionsRequest,
    window: ResolvedBlockWindow,
) -> Result<QueryTransactionsResponse> {
    let materializer = TxMaterializer::new(tables);
    let outcome = execute_unfiltered_block_family_query(
        &materializer,
        &request.filter,
        window,
        request.order,
        request.limit,
    )
    .await?;
    Ok(QueryTransactionsResponse {
        txs: outcome.records,
        blocks: Vec::new(),
        from_block: outcome.from_block,
        to_block: outcome.to_block,
        cursor_block: outcome.cursor_block,
    })
}
