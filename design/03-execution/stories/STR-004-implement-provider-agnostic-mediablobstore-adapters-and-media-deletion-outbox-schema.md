---
id: STR-004
type: str
title: "Implement Provider-Agnostic MediaBlobStore Adapters and Media Deletion Outbox Schema"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-22
repos: [home-bar-app]
links:
  parent: [EPC-001]
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-004, ADR-001, ADR-003]
  verified_by: [VER-001]
  informed_by: [RFC-001]
---

# STR-004: Implement Provider-Agnostic MediaBlobStore Adapters and Media Deletion Outbox Schema

## Goal
Implement the provider-agnostic `MediaBlobStore` interface (`put`, `getStream`, `delete`, `listPrefix`) with private Cloudflare R2 (`@aws-sdk/client-s3`) and local filesystem adapters, together with the PostgreSQL `media_deletion_outbox` Drizzle schema and SQL migration so `EPC-003` can store WebP derivatives and execute transactional blob cleanup with zero provider lock-in.

## Scope
**In Scope:**

- `src/lib/media/blob-store.ts`: `MediaBlobStore` interface, strict immutable media key/prefix validation, `R2MediaBlobStore` (`@aws-sdk/client-s3` private-bucket-only adapter), `LocalFsMediaBlobStore` (atomic temp-write + rename adapter for local dev/test/self-hosting), and `getMediaBlobStore()` / `createMediaBlobStore()` factories.
- `src/db/schema/media-outbox.ts`: Drizzle PostgreSQL schema for `media_deletion_outbox` (`id`, `object_key`, `created_at`, `attempts`, `last_error`, `next_retry_at`) plus due-retry index, exported via `src/db/schema/index.ts`.
- Drizzle SQL migration (Drizzle Kit's next sequential filename at merge time, plus journal metadata) establishing `media_deletion_outbox` in PostgreSQL 16.

**Out of Scope:**

- `sharp` photo pipeline (`processAndUploadCocktailPhoto`) and SSRF-safe Google avatar ingestion (`ingestGoogleAvatar`) (`EPC-003` `STR-013`, `STR-014`).
- `enqueueMediaDeletions(tx, keys)`, `triggerOutboxDrain()`, retry worker, and 24-hour orphan sweeper (`EPC-003` `STR-015`).
- Same-origin gated `/api/v1/media/*` streaming routes and `POST /api/v1/admin/export` (`EPC-003` `STR-016`, `STR-017`).

## Target Files / Modules
- `home-bar-app:src/lib/media/blob-store.ts`
- `home-bar-app:src/db/schema/media-outbox.ts`
- `home-bar-app:src/db/schema/index.ts` *(adds the `media-outbox` export)*
- `home-bar-app:drizzle/<next>_media_deletion_outbox.sql` *(next sequential Drizzle Kit name at merge time)*

## Implementation Details
1. **`MediaBlobStore` Interface & Key Validation (`src/lib/media/blob-store.ts`):**
   - Define exact provider-agnostic contract matching `ADR-003` §1 and `CMP-005` §1:
     ```ts
     import type { Readable } from "node:stream";

     export interface MediaBlobPutInput {
       key: string;
       body: Buffer | Uint8Array | Readable;
       contentType: string;
     }

     export interface MediaBlobGetResult {
       stream: Readable;
       contentLength: number | null;
       contentType: string | null;
     }

     export interface MediaBlobListItem {
       key: string;
       lastModified: Date;
       sizeBytes: number;
     }

     export interface MediaBlobStore {
       put(input: MediaBlobPutInput): Promise<void>;
       getStream(key: string): Promise<MediaBlobGetResult | null>;
       delete(key: string): Promise<void>;
       listPrefix(prefix: string): AsyncIterable<MediaBlobListItem>;
     }
     ```
   - Implement `assertValidMediaKey(key: string): void` and `assertValidMediaPrefix(prefix: string): void`:
     - Keys MUST match one of Home Bar's two immutable WebP key patterns (`ADR-003` §1, `CMP-005` §1):
       - Cocktail Photo derivative: `^cocktails/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/(thumb|detail|display)\.webp$`
       - Reviewer avatar copy: `^avatars/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{16}\.webp$`
     - Reject leading `/`, `..`, `\`, null bytes, or arbitrary bucket paths with `InvalidMediaKeyError`.
     - `assertValidMediaPrefix(prefix)` allows only `""`, `"cocktails/"`, `"avatars/"`, or safe sub-prefixes under `cocktails/` or `avatars/` containing only `[a-z0-9/_-]` with zero `..` segments.
2. **Cloudflare R2 / S3-Compatible Adapter (`R2MediaBlobStore`):**
   - Backed by `@aws-sdk/client-s3` (`S3Client` configured with `region: config.region` defaulting `"auto"`, `endpoint: config.endpoint`, `credentials: { accessKeyId, secretAccessKey }`, and bounded request timeouts).
   - `put({ key, body, contentType })`: calls `assertValidMediaKey(key)` and sends `PutObjectCommand({ Bucket, Key: key, Body: body, ContentType: contentType })`. **NEVER** passes public `ACL` headers (`NFR-001`, `ADR-003`). A `Readable` body is collected into a `Buffer` first, because S3 needs a known length and Home Bar objects are small derivatives.
   - `getStream(key)`: calls `assertValidMediaKey(key)` and sends `GetObjectCommand({ Bucket, Key: key })`. Returns `null` when S3 responds with `NoSuchKey` or HTTP `404`. Returns `{ stream, contentLength, contentType }` streaming directly from the SDK `Body` (`Readable.fromWeb` when Web stream or passthrough `Readable`) without buffering the entire file in container RAM (`ADR-003` §4).
   - `delete(key)`: calls `assertValidMediaKey(key)` and sends `DeleteObjectCommand({ Bucket, Key: key })`. Strictly idempotent: missing keys (`NoSuchKey` / `404`) resolve cleanly without throwing (`ADR-003` §5.2).
   - `listPrefix(prefix)`: calls `assertValidMediaPrefix(prefix)` and implements an `async function*` paginating `ListObjectsV2Command({ Bucket, Prefix: prefix, ContinuationToken })`, yielding `{ key, lastModified, sizeBytes }` for every object (`EPC-003` orphan sweeper and export).
3. **Local Filesystem Adapter (`LocalFsMediaBlobStore`):**
   - Resolves `rootDir = path.resolve(config.localMediaDir)`.
   - Helper `resolveSafePath(key)`: validates key/prefix, computes `target = path.resolve(rootDir, key)`, and asserts `target.startsWith(rootDir + path.sep)` before any filesystem operation.
   - `put({ key, body })`: ensures parent directories (`fs.mkdir(path.dirname(target), { recursive: true })`), writes `body` (piping a `Readable` with `stream/promises` `pipeline`) to a sibling temporary file `.tmp-${crypto.randomUUID()}` with `mode: 0o600`, removes it on failure, and atomically renames (`fs.rename`) to `target` so concurrent readers never observe partial WebP files.
   - `getStream(key)`: calls `fs.stat(target)` (returning `null` on `ENOENT`), and returns `{ stream: fs.createReadStream(target), contentLength: stat.size, contentType: "image/webp" }`.
   - `delete(key)`: calls `fs.rm(target, { force: true })` so deleting a nonexistent key succeeds idempotently.
   - `listPrefix(prefix)`: walks `rootDir` filtered by `prefix`, skips temporary `.tmp-*` files and missing root/prefix directories cleanly (yielding zero items rather than throwing `ENOENT`), and yields `{ key: posixRelativePath, lastModified: stat.mtime, sizeBytes: stat.size }`.
4. **Factory Wiring (`getMediaBlobStore` & `createMediaBlobStore`):**
   - `createMediaBlobStore(config)` constructs either `R2MediaBlobStore` or `LocalFsMediaBlobStore` explicitly (used by unit/integration tests without mutating global env).
   - `getMediaBlobStore()` returns a lazily initialized process singleton driven by `getEnv().MEDIA_STORE_MODE`.
5. **Drizzle Schema & Migration (`src/db/schema/media-outbox.ts` & its migration):**
   - Exact PostgreSQL table `media_deletion_outbox` matching `CMP-005` (*Owned Data & State*) and `ADR-003` §5:
     | Column | PostgreSQL Type | Constraints / Notes |
     | :--- | :--- | :--- |
     | `id` | `uuid` | `PRIMARY KEY` (UUIDv7 generated by caller; never sequential integer per `ADR-004`). |
     | `object_key` | `text` | `NOT NULL UNIQUE` (immutable media key `cocktails/...` or `avatars/...`; deduplicates enqueues via `ON CONFLICT (object_key) DO NOTHING`). |
     | `created_at` | `timestamptz` | `NOT NULL DEFAULT NOW()`. |
     | `attempts` | `integer` | `NOT NULL DEFAULT 0 CHECK (attempts >= 0)`. |
     | `last_error` | `text` | Nullable sanitized error diagnostic (`<= 1000` chars, zero credentials). |
     | `next_retry_at` | `timestamptz` | `NOT NULL DEFAULT NOW()` (due immediately for post-commit drain; shifted forward with exponential backoff by `EPC-003` on failure). |
   - Index: `idx_media_deletion_outbox_next_retry_at` on `(next_retry_at ASC, created_at ASC)` for bounded due-row polling.
   - Export `mediaDeletionOutbox`, `MediaDeletionOutboxRow`, and `NewMediaDeletionOutboxRow` from `src/db/schema/media-outbox.ts` and re-export from `src/db/schema/index.ts`.
   - Generate the migration with `npm run db:generate` (never hard-code its sequence number) and verify it applies with `npm run db:migrate` against PostgreSQL 16.
   - Note explicitly in schema comment that `media_deletion_outbox` is strictly excluded from all portable backups (`CTR-007`).

## Acceptance Criteria
- [ ] `LocalFsMediaBlobStore` passes full `put` → `getStream` byte equality → `listPrefix` metadata → `delete` → `getStream === null` → repeat idempotent `delete` round-trip.
- [ ] `assertValidMediaKey` rejects path traversal (`../secret`, `/etc/passwd`, `cocktails/../foo`), non-WebP keys, and arbitrary prefixes while accepting valid `cocktails/{uuid}/{uuid}/{thumb|detail|display}.webp` and `avatars/{uuid}/{16-hex}.webp` keys.
- [ ] `R2MediaBlobStore` sends `PutObjectCommand` with zero public `ACL`, maps `NoSuchKey`/`404` on `getStream` to `null`, treats `NoSuchKey`/`404` on `delete` as idempotent success, and paginates `ListObjectsV2Command` across multiple continuation tokens.
- [ ] `npm run db:migrate` cleanly creates `media_deletion_outbox` in PostgreSQL 16 with `PRIMARY KEY (id)`, `UNIQUE (object_key)`, `CHECK (attempts >= 0)`, and `idx_media_deletion_outbox_next_retry_at`.
- [ ] Inserting a duplicate `object_key` into `media_deletion_outbox` enforces uniqueness (`ON CONFLICT (object_key) DO NOTHING` works cleanly).

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Caller passes `../../etc/passwd` or `cocktails/id/photo/raw.jpg` to `put`, `getStream`, or `delete` | Throws `InvalidMediaKeyError` before touching filesystem or S3 client (`NFR-001`, `ADR-003`). |
| `getStream` called for a nonexistent key on `LocalFsMediaBlobStore` or `R2MediaBlobStore` | Returns `null` cleanly (allowing `EPC-003` gated media routes to handle missing blobs deterministically). |
| `delete` called twice for the same key or for a key that never existed | Succeeds idempotently on both calls without throwing (`ADR-003` §5.2). |
| `listPrefix("cocktails/")` called before any photos have been uploaded locally | Yields `0` items without throwing `ENOENT`. |
| Concurrent `put` writes the same key on `LocalFsMediaBlobStore` | Atomic temp-file write + `fs.rename` prevents readers from seeing truncated WebP bytes. |
| Duplicate `object_key` enqueued into `media_deletion_outbox` | `UNIQUE (object_key)` constraint prevents duplicate queue entries; `EPC-003` uses `ON CONFLICT (object_key) DO NOTHING`. |
| Negative `attempts` written to `media_deletion_outbox` | Rejected by PostgreSQL `CHECK (attempts >= 0)` constraint. |

## Verification
- Verified by `VER-001` (`home-bar-app:tests/foundation/blob-store.test.ts` and `home-bar-app:tests/foundation/runtime-health.integration.test.ts`).
