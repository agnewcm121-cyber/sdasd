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
    logs::{LogMaterializer, QueryLogsRequest, QueryLogsResponse},
    primitives::range::ResolvedBlockWindow,
    store::{BlobStore, MetaStore},
};

/// Walks blocks in query order, applying `LogFilter` to each block's logs.
pub async fn execute_unfiltered_block_query<M: MetaStore, B: BlobStore>(
    tables: &Tables<M, B>,
    request: &QueryLogsRequest,
    window: ResolvedBlockWindow,
) -> Result<QueryLogsResponse> {
    let materializer = LogMaterializer::new(tables);
    let outcome = execute_unfiltered_block_family_query(
        &materializer,
        &request.filter,
        window,
        request.order,
        request.limit,
    )
    .await?;
    Ok(QueryLogsResponse {
        logs: outcome.records,
        blocks: Vec::new(),
        transactions: Vec::new(),
        from_block: outcome.from_block,
        to_block: outcome.to_block,
        cursor_block: outcome.cursor_block,
    })
}
