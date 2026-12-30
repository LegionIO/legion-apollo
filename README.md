# legion-apollo

Apollo is the LegionIO knowledge client. It gives extensions one API for writing, retrieving, and merging knowledge across the global Apollo service and the node-local SQLite store.

**Version**: 0.5.20

Add `gem 'legion-apollo'` to your Gemfile and run `bundle install`. The client uses `legion-settings` 1.4.5 or later. Start the optional adapters you need before the first request. The local store uses `legion-data` 1.11.12 or later. Remote publication uses `legion-transport` 1.4.32 or later.

## Usage

```ruby
require 'legion/apollo'

Legion::Apollo.start

# Global knowledge store (requires lex-apollo or RabbitMQ)
Legion::Apollo.ingest(content: 'Some knowledge', tags: %w[fact ruby])
results = Legion::Apollo.query(text: 'tell me about ruby', limit: 5)

# Node-local store (SQLite + FTS5, no network required)
Legion::Apollo.ingest(content: 'Local note', scope: :local)
results = Legion::Apollo.query(text: 'local note', scope: :local)

# Query both and merge (deduped by content hash, ranked by confidence)
results = Legion::Apollo.query(text: 'ruby', scope: :all)

# Preserve verbatim source text separately from indexed retrieval content
Legion::Apollo.ingest(
  content: 'Summarized policy note for search',
  raw_content: 'Exact source text from the original record',
  tags: %w[policy source],
  scope: :local
)

# Query the local store as it was valid at a point in time
Legion::Apollo.ingest(
  content: 'Policy version active in Q2',
  tags: %w[policy],
  valid_from: '2026-04-01T00:00:00.000Z',
  valid_to: '2026-06-30T23:59:59.999Z',
  scope: :local
)
results = Legion::Apollo.query(text: 'policy', scope: :local, as_of: '2026-05-01T00:00:00.000Z')
```

## Scopes

| Scope | Route |
|-------|-------|
| `:global` (default) | Co-located lex-apollo or RabbitMQ transport |
| `:local` | `Apollo::Local` SQLite+FTS5 store (node-local) |
| `:all` | Both merged, deduped by `content_hash`, ranked by confidence |

The client checks the current connection state of each optional adapter. Broker requests use the `legion.apollo` exchange and the `legion.apollo.ingest` and `legion.apollo.query` routing keys. A result of `{ success: true, mode: :async }` means the broker accepted the request. Supply `reply_to:` and `correlation_id:` for a query response.

The writeback publisher uses `legion.apollo.writeback.store` for a vectorized document and `legion.apollo.writeback.vectorize` when embedding is needed. The optional `AccessBoost` event retains its original `apollo.access.boost` routing key on the `apollo` exchange. It requires a separate consumer. The standard query handler already records access.

## Local Store

`Legion::Apollo.start` starts the local store when `Legion::Data::Local` is connected and both `apollo.enabled` and `apollo.local.enabled` are true. In a standalone process, require `legion/data/local` and call `Legion::Data::Local.setup(database: path)` first.

Core startup registers Apollo's library-owned migrations through `Legion::Data::Local.register_migrations(name: :apollo_local, path: ...)`. Data applies them to the selected store before Apollo loads its named models; extension discovery is not required. After replacing the SQLite connection, call `Legion::Apollo::Local.start` again before querying or writing.

`Local` keeps the public lifecycle and delegates ingestion, retrieval, history and publication to focused owners. Table operations use the named `Legion::Data::Model::Local::Apollo` models under `lib/legion/data/models/local/apollo/`, with one model per file. The existing `legion/apollo/local/models` loader remains compatible. Each history/publication operation binds its datasets once; after a durable publication head exists, legacy checks inspect only newer knowledge IDs rather than decoding lifetime history again.

Look for `action=gaia_llm_call source=legion-apollo operation=local api=embed` at the `INFO` log level. Apollo writes this marker immediately before asking the LLM to embed text. `input_bytes` measures the normalized text in bytes. Reusing an existing entry, saving a GAIA snapshot or skipping an unavailable provider produces no marker.

Migration 007 adds an index for recent local entries with a source channel and agent.
It lets the local task observer read a bounded history without scanning unrelated
knowledge. Existing content, access scopes and expiration dates are unchanged.

Features:
- Content-hash dedup (MD5 of normalized content)
- `raw_content` preservation for verbatim source text
- `valid_from` / `valid_to` temporal windows with `as_of:` query filtering
- Optional LLM embeddings (1024-dim) with cosine rerank when `Legion::LLM.can_embed?`
- Embedding generation runs outside the local write mutex; persistence and duplicate checks remain serialized
- TTL expiry (default 5-year retention); re-ingesting expired content renews retention without replacing its stored source or ID
- FTS5 full-text search with `ILIKE` fallback
- Confidence, tags, visibility, inference, and history filters run before filling the reranking candidate budget
- Null-byte removal and invalid UTF-8 scrubbing before persistence or backend routing

Local graph operations return `{ success: false, error: ... }` when the optional database is unavailable; they do not require callers to rescue missing-connection exceptions.

`Local.upsert` honors explicit `raw_content`, `valid_from`, and `valid_to` updates. Omitted validity bounds and distinct verbatim sources are preserved; derived raw content follows the updated indexed content. Explicit nil validity bounds clear the corresponding restriction.

Public `query`/`retrieve` calls with `tier: :l0` or `tier: :l1` retain the local `summary` and expose it as `content` in both `scope: :local` and `scope: :all` results.

### Source metadata and local history

Queries preserve native `source_agent`, `knowledge_domain` and supplied source context/provider/channel fields when present. Store selection (`source: :local/:global`) does not identify the original publisher. Missing lineage remains unavailable. Local summaries preserve the source of their own bytes. Content-hash deduplication still retains the first stored occurrence, and promotion cannot certify all original occurrences or reconstruct richer lineage.

An explicit `requesting_principal_id: 0` selects global-access rows only, matching the service contract; nil/system and nonzero ownership behavior remain supported.

Local queries apply explicit `exclude_source_agents:` and `tag_match: :all` before ranking; omitted tag matching retains its any-tag behavior. Global queries retain native domain filtering. Local storage has no persisted domain, so its existing `domain:` compatibility behavior remains unchanged; source markers are not converted into invented domains. Native domain metadata is preserved whenever a backend actually supplies it.

The in-process `Local.query_by_tags` also accepts a bounded source-history query:

```ruby
history = Legion::Apollo::Local.query_by_tags(
  tags: [], limit: 100, source_agent: 'technical-observer', source_channel: 'task_outcome', order: :id_desc,
  scope: { access_scope: 'private', latest: true, inferences: false, owner: :none }
)
```

This explicit operation returns newest IDs, original rows and `complete: true` for its requested window. Unavailable, changed, protected or failed storage returns no partial rows and `complete: false`. Optional validated `exclude_situations:` requires `scan_limit:` and applies exclusions after bounding the newest eligible rows. Ordinary omitted/default/zero/nil tag limits keep their earlier behavior.

Conditional technical publication is opt-in through `Local.ingest(publication: { event_id:, task_reference:, predecessor_event_id: }, scope: :local, ...)`. It requires private, unowned, non-inferred `task_outcome` content with matching source, operation, exact task reference and technical outcome. `task_reference` contains a positive integer `task_id`, bounded `attempt_id` and lowercase SHA-256 `scope_sha256`. Event/predecessor IDs are lowercase SHA-256 identifiers. Supply the predecessor observed with this same history query using `publication_target: { runner_class:, function:, scope_sha256:, event_id: }`, `tags: []` and `limit: 1`.

Migration 008 keeps minimal pending/accepted commitments separate from expiring knowledge. Knowledge, FTS and acceptance commit together. Exact replay acknowledges the original row without renewal; a stale frozen predecessor remains unresolved and must be reconciled by its original event. This provides conditional publication, not task completion ordering or a durable Learning update. Missing/ambiguous legacy evidence or missing receipt schema refuses preparation. Rollback must use an additive compatible package retaining every applied migration and supported reader. Restore a compatible consumer first, then revert behavior while keeping the forward-compatible schema and receipts. The current Data migrator rejects applied migration files absent from an older package, so a direct downgrade to 0.5.17 or earlier after migration 008 is blocked. Never truncate the migration ledger or remove receipts to permit a downgrade. These APIs add no route, actor, model call or automatic activation.

### GAIA tracker storage

GAIA uses `Legion::Apollo::Local.write_entry` with `source_channel: 'gaia'` and private or local access for its legacy tracker snapshots. Apollo excludes these records from general searches, tag browsing, version history, source links, embeddings, and promotion. Local promotion accepts only global knowledge. Public and broker writes to reserved GAIA tag families are rejected.

The privacy check also examines nested hashes and arrays in requests, including
reference matches and message content blocks. It rejects cyclic requests and
structures nested more than 100 levels deep. It cannot identify private text
after a caller strips the markers or converts an evidence payload to plain text.

GAIA restores its own records with the in-process `Legion::Apollo::Local.gaia_entries(tags:)` method. Supply the tracker family, one agent tag (`a:` followed by the first 62 lowercase hexadecimal digits of the agent ID's SHA-256 digest), and the owner tag when reading a single owner. The method requires every supplied tag and includes expired lifecycle records so a knowledge retention window cannot remove a revocation barrier. It has no HTTP or transport endpoint.

Legacy snapshots still occupy the SQLite knowledge table and its transactional FTS index. Database access and backups require the same protection as the records themselves. This release does not remove previously shared data.

To erase tracker records, the trusted host calls `Legion::Apollo::Local.delete_gaia_entries(tags: [agent_tag, owner_tag])` with a block. The block receives each matching row as a hash and validates its family and encoded ownership before returning true. Apollo skips lifecycle barriers and deletes the selected records, source links and FTS entries atomically. Check `success:` and `count:` on the result. This operation has no HTTP or broker endpoint.

### Operator-approved reference documents

`Legion::Apollo::Local.approve_reference(scope:, content:, sha256:, approved:)`
accepts explicit approval of up to 256 KiB of UTF-8 text. The trusted host
supplies the lowercase SHA-256 digest of the exact content and a separate
SHA-256 scope binding the active agent, verified human and project.
A mismatch returns `nil`. The result is a frozen in-process reference.
Its `read(scope:)` method returns the approved bytes only in the same scope.

Set `apollo.local.reference_max_bytes` to lower the limit for new approvals.
The limit counts UTF-8 bytes and cannot exceed 262,144 bytes. A nonpositive
or malformed limit rejects new approvals. Existing grants remain valid until
the host revokes them. Standalone approval works without starting Apollo or
loading settings and always enforces the fixed 256 KiB ceiling.

The host retains and revokes these references. They are never registered as
searchable knowledge and have no HTTP or broker endpoint. Give a reference
only to trusted in-process consumers. Plain Ruby code with process access
can already read the application's memory.

## Configuration

```json
{
  "apollo": {
    "enabled": true,
    "default_limit": 5,
    "min_confidence": 0.3,
    "max_tags": 20,
    "confidence": {
      "missing": 0.5,
      "write_gate": 0.3,
      "high": 0.8
    },
    "similarity": {
      "exact": 0.95,
      "high": 0.85,
      "corroboration": 0.75,
      "related": 0.5
    },
    "versioning": {
      "max_chain_depth": 50
    },
    "local": {
      "enabled": true,
      "retention_years": 5,
      "default_confidence": 1.0,
      "inference_confidence": 0.35,
      "default_relevance_score": 1.0,
      "default_query_scope": "all",
      "include_inferences": true,
      "include_history": false,
      "graph": {
        "default_depth": 3,
        "entity_limit": 50
      },
      "summary_length": {
        "l0": 200,
        "l1": 1000
      },
      "default_limit": 5,
      "tag_query_limit": 50,
      "promotion_min_confidence": 0.6,
      "reference_max_bytes": 262144,
      "min_confidence": 0.3,
      "fts_candidate_multiplier": 3
    }
  }
}
```

`Legion::Apollo.retrieve` uses the same `apollo.default_limit` as
`Legion::Apollo.query` for every scope. Calls directly to `Legion::Apollo::Local`
use `apollo.local.default_limit` for text queries and retrieval. An explicit
`limit:` takes precedence.

`Legion::Apollo::Runners::Request.retrieve` uses `apollo.local.default_query_scope` unless the caller provides a scope. The public client defaults to `:global`.

Partial overrides retain the other defaults. Apollo reads the current settings
for each operation. `confidence.missing` supplies a missing score when normalizing
results. The `write_gate` and `high` thresholds control the confidence predicates.
The similarity thresholds are inclusive lower bounds in descending order.
An operator can lower `max_tags` from the fixed ceiling of 20. Tracker ownership
tags must remain complete regardless of the public tag limit.

| Local operation | Setting | Effect |
| --- | --- | --- |
| Ingest | `apollo.local.default_confidence`, `inference_confidence`, `default_relevance_score` | Initial scores for ordinary entries, inferred entries and source links. Caller-supplied scores take precedence. |
| Query | `apollo.local.include_inferences`, `include_history` | Include inferred knowledge or prior revisions unless the request specifies a value. |
| Tier projection | `apollo.local.summary_length.l0`, `l1` | Character counts for excerpts when the stored summary is absent. |
| Graph | `apollo.local.graph.default_depth`, `entity_limit` | Traversal hops and maximum results per name or type lookup. Zero hops returns the starting entity. Traversal stops at ten hops. |
| `query_by_tags` | `apollo.local.tag_query_limit` | Nonnegative number of visible matching rows. Pass `limit: nil` explicitly for all matches. GAIA recovery reads all relevant lifecycle records independently. |
| `promote_to_global` | `apollo.local.promotion_min_confidence` | Minimum confidence for globally shareable rows in a tag query. Override with `min_confidence:`. |
| `version_chain` | `apollo.versioning.max_chain_depth` | Number of revisions to read, including the starting revision. Override with `max_depth:`. Historical queries retain their own filters. |

## License

Apache-2.0
