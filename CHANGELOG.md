# Changelog

## [0.5.21] - 2026-12-31

### Fixed
- Validate reserved publication tags before normalization can discard tags beyond the configured limit, preserving existing local writer controls.

## [0.5.20] - 2026-12-30

### Changed
- Replace the local-store monolith with focused owners and individual native Data model files, keeping supported public calls and migration history intact.
- Share indexed knowledge/source persistence and remove the conditional source-write mode and connection-forwarding helpers.
- Validate technical event shapes once with compiled identifier patterns and a positive native task ID; retain exact receipt replay and predecessor checks.
- Inspect only knowledge newer than an accepted publication head after durable activation, avoiding repeated lifetime history decoding. Migration 009 indexes existing event-ID receipt lookups without rewriting history.
- Use INFO for local embedding-attempt diagnostics and consolidate tag decoding without changing configured visibility controls or ordinary RAG results.

### Fixed
- Preserve existing comparison semantics for nonnumeric requesting principal IDs.

## [0.5.19] - 2026-12-30

### Changed
- Share native source-metadata normalization between local/global results and normalize local entries individually without changing result fields.
- Verify the published local schema upgrades through public Apollo startup with the existing published Data migration registrar.
- Keep repository specs independent of the host DNS bootstrap cache during concurrent test runs.

## [0.5.18] - 2026-12-30

### Added
- Opt-in bounded source history through local `query_by_tags`, with fixed scope validation, pre-exclusion scan limits and explicit completeness/refusal results.
- Conditional local publication receipts with atomic predecessor checks, durable exact replay and retained pending conflicts; migration 008 adds minimal technical commitments.

### Fixed
- Preserve native publisher/source metadata through query normalization and local tier summaries without inferring missing lineage.
- Honor explicit local source-exclusion and all-tag filters before ranking while preserving the existing local domain behavior.
- Match the native global-only visibility contract for explicit requesting principal zero in local and merged queries.
- Build the development SQLite adapter from source on Ruby 4.1 previews whose prebuilt native extension has an incompatible ABI; stable Ruby resolution is unchanged.
- Preserve a local entry's original source agent when promoting it to the global receiver.

## [0.5.17] - 2026-12-27

### Changed
- Remove the obsolete version and developer-specific parent path from the agent guide.

## [0.5.16] - 2026-12-23

### Added
- Log each local embedding attempt with the normalized input size (current severity: `INFO`). GAIA snapshots and unavailable providers produce no call marker.

### Fixed
- Index local SQLite records by source channel, source agent and inference flag. Reading recent technical outcomes can now skip unrelated knowledge. Migration 007 adds only the index and can be rolled back without rewriting entries.

## [0.5.15] - 2026-12-18

### Added
- Add an in-process approval for one bounded document revision and one verified agent, owner and project scope. No file lookup, indexing, model call, transport or database write is performed.
- Add scoped tracker erasure with an ownership check. Delete the approved records, their source links and full-text index entries in one transaction while retaining lifecycle barriers.

### Changed
- Reserve SQLite's writer before replacing an existing full-text index entry so a concurrent Memory flush can finish before the tracker update.
- Read confidence, similarity, inference visibility, history, graph and excerpt defaults from Apollo settings. Preserve explicit zero scores, false filters and partial overrides. Standalone reference approval leaves host settings untouched.
- Use the released `legion-data` gem for local model checks in CI and security scans.
- Use named local Apollo models on the active SQLite connection for knowledge, full-text search, source links and graph operations. Local storage requires `legion-data` 1.11.12 or later.
- Publish JSON to the `legion.apollo` exchange using the query, ingest and writeback bindings in `lex-apollo`. Require broker confirmation before reporting asynchronous success. Remote publication requires `legion-transport` 1.4.32 or later.
- Register Apollo defaults with `legion-settings` 1.4.5 or later. Follow live adapter readiness and apply `apollo.local.default_query_scope` to the GAIA retrieval runner.
- Use keyword arguments for tag normalization, confidence predicates and vector similarity helpers. Share text normalization between standalone local and full client calls.
- Honor the configured version chain depth and retrieval limits. Add local defaults for tag queries and promotion confidence, and let operators lower the 256 KiB ceiling for new reference approvals.
- Preserve only the operation, error class and local handler location when reporting private failures. Exclude parser data, driver exceptions and nested causes from queued diagnostics.
- Use `Legion::Apollo::Local.write_entry` for exact-tag writes. Existing callers can continue using `Legion::Apollo::Local.upsert`. The four Apollo message publishers take `payload:` as a keyword.
- Propagate programming errors, including frozen-object errors, in local, broker and co-located operations.
- Clear lifecycle state after failed starts and shutdowns. Keep unembedded local writes and keyword search available when the optional provider encounters an operational failure.
- Block wrapped private evidence before routing and merge local defaults when starting the store independently.

## [0.5.14] - 2026-12-18

### Fixed
- Exclude GAIA relationship and lifecycle snapshots from general retrieval, public ingestion, publication, embedding, and promotion. Allow promotion only for global knowledge.
- Restore private snapshots through a local, agent-scoped tag lookup. Preserve all scope tags and distinguish identical content belonging to different partitions.

## [0.5.13] - 2026-10-29

### Fixed
- Preserve L0/L1 summaries when normalizing public local and merged retrieval results, exposing the projected text as content instead of nil.

## [0.5.12] - 2026-10-29

### Fixed
- Honor raw source and temporal-window updates during upsert. Refresh derived raw content when indexed content changes, preserve omitted explicit sources/windows, and allow explicit nil windows to clear validity bounds.
- Remove old FTS5 terms before changing their external content row, preventing index corruption during upsert while preserving transactional rollback.

## [0.5.11] - 2026-10-29

### Fixed
- Renew expired content on duplicate ingestion while preserving its ID, source, tags, and deduplicated response; active duplicates retain their original expiration.

## [0.5.10] - 2026-10-29

### Fixed
- Apply local eligibility filters before filling the candidate budget, streaming full-text, blank, and fallback searches so rejected rows cannot hide later matching knowledge.

## [0.5.9] - 2026-10-29

### Fixed
- Return logged failure results from local graph operations when the optional database is absent, disconnected, or has no usable connection, instead of leaking lifecycle exceptions.

## [0.5.8] - 2026-10-29

### Fixed
- Generate local ingest/upsert embeddings outside the write mutex so slow providers do not serialize unrelated writes; retain atomic duplicate checks and persistence.

## [0.5.7] - 2026-07-15
### Removed
- Remove .md self-knowledge seed pipeline (bonds must be earned, not implanted)

## [0.5.5] - 2026-05-15

### Added
- `Legion::Apollo.ingest` and `Legion::Apollo::Local.ingest`/`upsert` now auto-inject `access_scope` (default `'global'`), `identity_canonical_name`, `identity_principal_id`, and `identity_id` from `Legion::Identity::Process` — zero call-site changes required; guarded by `defined?` so nodes without Identity loaded are unaffected
- Migration 006 adds the four identity/scope columns to `local_knowledge` with `access_scope` defaulting to `'global'` to match the Phase 1 Postgres schema

### Fixed
- `query_merged` now forwards `requesting_principal_id` to `Apollo::Local.query` so the access-scope filter is honoured in merged results
- `Apollo::Local.query` accepts `requesting_principal_id:` and suppresses `private` entries whose `identity_principal_id` does not match the requesting principal (`nil` principal = system/background caller, all entries visible)

## [0.5.4] - 2026-05-07

### Fixed
- Preserve distinct merged query results when local or global Apollo entries arrive without a `content_hash`.
- Detect co-located Apollo reader and writer runners by module presence so in-process routing is not skipped.

## [0.5.3] - 2026-04-27

### Fixed
- Preserve temporal validity windows when promoting local knowledge to global Apollo.
- Treat nil or blank `raw_content` as absent so indexed content remains the raw-content fallback.
- Ignore unparseable temporal inputs instead of storing arbitrary strings that break lexical validity comparisons.

## [0.5.2] - 2026-04-27

### Added
- Store `raw_content` alongside indexed `content` in Apollo Local so callers can preserve verbatim source text separately from retrieval text (#25, #26)
- Add `valid_from`/`valid_to` temporal windows and `as_of:` query filtering for local knowledge entries (#27)

### Fixed
- Sanitize Apollo ingest and query text by scrubbing invalid UTF-8 and removing null bytes before routing to local or global backends (#29)

## [0.5.1] - 2026-04-27

### Fixed
- Guard Apollo Local tag queries and promotion against nil, shutdown, or unavailable local DB connections before SQL and Ruby fallback paths (#30)

## [0.5.0] - 2026-04-18

### Added
- Migration 004: versioning, tiers, inference, expiry metadata, and source linkage columns on `local_knowledge`; `local_source_links` table (#6-#11)
- Inference tagging: `is_inference` flag on ingest, `include_inferences:` filter on query, `INITIAL_INFERENCE_CONFIDENCE` (0.35) for LLM-derived entries (#9)
- Temporal expiry metadata: `forget_reason` and custom `expires_at` on ingest (#8)
- Versioned knowledge: `parent_knowledge_id`/`is_latest`/`supersession_type` on ingest, automatic parent supersession, `version_chain` traversal, `include_history:` query filter (#7)
- L0/L1/L2 tiered retrieval: `tier:` parameter on query with summary projection and truncation fallback (#6)
- Source-to-fact linkage: `source_uri`/`source_hash`/`relevance_score`/`extraction_method` on ingest, `source_links_for` query method, `local_source_links` table (#10)
- `SUPERSEDES` relation type in `Local::Graph` (#11)
- Versioning and expiry settings defaults

### Fixed
- FTS5 search crashes on punctuation (`.`, `:`, `-`, `+`, etc.) by tokenizing input into quoted alphanumeric terms with implicit AND semantics; ILIKE fallback now escapes `%` and `_` wildcards (#22)
- Apollo query returns HTTP 500 on non-Postgres backends: `direct_query` exceptions normalized to `:backend_query_failed` symbol, `apollo_status_code` maps known unavailability symbols to 503 (#23)

## [0.4.0] - 2026-04-02

### Changed
- Adopt `Legion::Logging::Helper` across the Apollo core, local store, graph layer, message publishers, and helper modules
- Require `legion-logging >= 1.5.0` for structured helper-based logging support
- Remove unused top-level Apollo defaults for transport mode and timeout settings

### Fixed
- Start addressing Apollo local lifecycle, merged routing, hydration contract, and route/runtime drift for the 0.4.x line
- `Apollo.shutdown` now shuts down `Apollo::Local`, and `Apollo::Local.upsert` refreshes expiry and embedding metadata for updated rows
- `Apollo::Local.hydrate_from_global` now accepts Apollo's `entries` response shape, and `query(scope: :all)` falls back to async global transport when no synchronous backends are available
- `apollo.enabled` now gates startup, `Apollo::Local.query_by_tags` filters in SQLite before applying limits, and message publish behavior has direct spec coverage
- Blank local queries now bypass invalid FTS `MATCH ''` calls while still supporting tag-filtered lookups
- REST query and ingest routes now delegate to `Legion::Apollo`, return `202` for async transport fallback, and stop reporting failed ingests as `201 Created`
- Apollo and Apollo::Local lifecycle, seeding, and hydration flows are now serialized, while local ingest/upsert keeps base rows and FTS updates inside the same transaction and treats duplicate content races as deterministic deduplication
- Apollo and Apollo::Local now normalize tag inputs consistently for direct Ruby callers, so ingest, query, and upsert semantics match the route-layer tag contract
- Apollo graph relationships now reject invalid relation types, deduplicate duplicate semantic edges with a unique index, delete entities transactionally, and traverse larger graphs with batched frontier expansion

## [0.3.7] - 2026-03-31

### Added
- `Apollo::Local.promote_to_global(tags:, min_confidence:)` — promotes local entries to Apollo Global
- `Apollo::Local.query_by_tags(tags:, limit:)` — tag-only query (bypasses FTS5)
- `Apollo::Local.hydrate_from_global` — boots local store from global partner data with 0.9 confidence discount
- Boot hook: auto-hydrates partner data from global on first start

## [0.3.6] - 2026-03-31

### Added
- `Apollo::Local#upsert` — tag-based update-or-insert for tracker persistence; sorts tags for deterministic matching, rebuilds FTS5 on update
- Partner seed file (`data/self-knowledge/11-my-partner.md`) — declares bond type and identity keys for GAIA self-knowledge

## [0.3.5] - 2026-03-28

### Fixed
- use `Legion::LLM.embed` instead of `Legion::LLM::Embeddings.generate` in Local store — the Embeddings module is autoloaded and not available until `embed` or `embed_direct` is called through the public API

## [0.3.4] - 2026-03-28

### Added
- `Legion::Apollo::Local::Graph` — entity-relationship graph layer backed by local SQLite tables
  - `create_entity`, `find_entity`, `find_entities_by_type`, `find_entities_by_name`, `update_entity`, `delete_entity` — full entity CRUD
  - `create_relationship`, `find_relationships`, `delete_relationship` — directional typed edge CRUD
  - `traverse(entity_id:, relation_type:, depth:, direction:)` — iterative BFS graph traversal with depth limiting (max 10), relation-type and direction (:outbound/:inbound) filtering, cycle-safe visited set, no duplicate nodes or edges in result
  - `delete_entity` cascades and removes associated relationships
  - `find_relationships` supports `direction: :both` via SQLite UNION
- Migration `002_create_graph_tables` — `local_entities` and `local_relationships` tables with indexes and foreign keys
- `Legion::Apollo::Local.graph` accessor returning `Legion::Apollo::Local::Graph`
- `Legion::Apollo.graph_query(entity_id:, relation_type:, depth:, direction:)` — public API delegating to `Local::Graph.traverse`; returns `:local_not_started` when Local store is unavailable

## [0.3.3] - 2026-03-28

### Added
- `Legion::Apollo::Routes` Sinatra extension module (`lib/legion/apollo/routes.rb`): all `/api/apollo/*` route definitions extracted from `LegionIO/lib/legion/api/apollo.rb`. Self-registers with `Legion::API.register_library_routes('apollo', Legion::Apollo::Routes)` during `Legion::Apollo.start`, immediately after `@started` is set (before `Local.start` / `seed_self_knowledge`).
- `register_routes` private method on `Legion::Apollo` module.

### Changed
- `Legion::Apollo.start` now calls `register_routes` after setting `@started = true`.

## [0.3.2] - 2026-03-26

### Added
- Self-knowledge seed system: 10 markdown documents covering LegionIO identity, architecture, extensions, security, LLM pipeline, Apollo, CLI, cognitive layer, Teams integration, and deployment
- `Apollo::Local.seed_self_knowledge` auto-ingests self-knowledge docs on boot (local + global)
- `Apollo::Local.seeded?` query method
- `data/**/*` included in gemspec so self-knowledge ships with the gem

### Changed
- Refactored `seed_self_knowledge` into smaller helpers (`self_knowledge_files`, `seed_files`, `seed_single_file`) to satisfy rubocop complexity

## [0.3.1] - 2026-03-26

### Added
- `scope:` param on `query`/`retrieve`/`ingest` — `:global` (default), `:local` (SQLite only), `:all` (merged global + local)
- `Legion::Apollo::Runners::Request` shim — GAIA `knowledge_retrieval` phase now resolves to merged retrieval without any changes to `legion-gaia`
- Merge helpers: `query_merged`, `normalize_local_entries`, `normalize_global_entries`, `dedup_and_rank`
- Ingest routing: `ingest_local` and `ingest_all` private helpers

## [0.3.0] - 2026-03-25

### Added
- `Legion::Apollo::Local` — node-local knowledge store backed by SQLite + FTS5
- Local settings defaults (retention_years, default_query_scope, fts_candidate_multiplier)
- SQLite migration with FTS5 virtual table for full-text search
- Ingest with content hash dedup, optional LLM embedding, configurable TTL (5-year default)
- Query with FTS5 keyword search, tag filtering, confidence gating, cosine rerank
- `embedded_at` column for future embedding backfill identification
- `.local` accessor on `Legion::Apollo` module

## [0.2.1] - 2026-03-25

### Added
- Initial gem scaffold: `Legion::Apollo` public API (`start`, `shutdown`, `query`, `ingest`, `retrieve`)
- `Legion::Apollo::Settings` with default configuration values
- Transport message envelope classes: `Ingest`, `Query`, `Writeback`, `AccessBoost`
- Helper modules: `Confidence` constants, `Similarity` math, `TagNormalizer`
- Smart routing: co-located lex-apollo service, RabbitMQ transport, graceful failure
