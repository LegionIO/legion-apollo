# legion-apollo

Apollo is the LegionIO knowledge client. It gives extensions one API for writing, retrieving, and merging knowledge across the global Apollo service and the node-local SQLite store.

**Version**: 0.5.15

`legion-apollo` provides `query`, `ingest`, and `retrieve` with smart routing: co-located `lex-apollo`, RabbitMQ transport, node-local SQLite, or graceful failure. `Apollo::Local` mirrors the same public API for offline and low-latency retrieval without requiring remote infrastructure.

## Usage

```ruby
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

## Local Store

`Apollo::Local` provides a node-local knowledge store backed by SQLite + FTS5. When started (e.g., via `Legion::Apollo.start`, which calls `Legion::Apollo::Local.start` automatically), it uses `Legion::Data::Local` when available and respects `Settings[:apollo][:local][:enabled]`.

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

### GAIA tracker storage

GAIA uses `Legion::Apollo::Local.write_entry` with `source_channel: 'gaia'` and private or local access for its legacy tracker snapshots. Apollo excludes these records from general searches, tag browsing, version history, source links, embeddings, and promotion. Local promotion accepts only global knowledge. Public and broker writes to reserved GAIA tag families are rejected.

The privacy check also examines nested hashes and arrays in requests, including
reference matches and message content blocks. It rejects cyclic requests and
structures nested more than 100 levels deep. It cannot identify private text
after a caller strips the markers or converts an evidence payload to plain text.

GAIA restores its own records with the in-process `Legion::Apollo::Local.gaia_entries(tags:)` method. Supply the tracker family, one agent tag (`a:` followed by the first 62 lowercase hexadecimal digits of the agent ID's SHA-256 digest), and the owner tag when reading a single owner. The method requires every supplied tag and includes expired lifecycle records so a knowledge retention window cannot remove a revocation barrier. It has no HTTP or transport endpoint.

Legacy snapshots still occupy the SQLite knowledge table and its transactional FTS index. Database access and backups require the same protection as the records themselves. This release does not remove previously shared data.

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
    "versioning": {
      "max_chain_depth": 50
    },
    "local": {
      "enabled": true,
      "retention_years": 5,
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

| Local operation | Setting | Effect |
| --- | --- | --- |
| `query_by_tags` | `apollo.local.tag_query_limit` | Nonnegative number of visible matching rows. Pass `limit: nil` explicitly for all matches. GAIA recovery reads all relevant lifecycle records independently. |
| `promote_to_global` | `apollo.local.promotion_min_confidence` | Minimum confidence for globally shareable rows in a tag query. Override with `min_confidence:`. |
| `version_chain` | `apollo.versioning.max_chain_depth` | Number of revisions to read, including the starting revision. Override with `max_depth:`. Historical queries retain their own filters. |

## License

Apache-2.0
