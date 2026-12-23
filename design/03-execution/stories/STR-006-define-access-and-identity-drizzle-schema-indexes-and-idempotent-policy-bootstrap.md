---
id: STR-006
type: str
title: "Define Access and Identity Drizzle Schema, Indexes, and Idempotent Policy Bootstrap"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, DOM-001, DOM-002]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-006: Define Access and Identity Drizzle Schema, Indexes, and Idempotent Policy Bootstrap

The bootstrap and reconciliation routines named in the title are implemented in `STR-007`, because they depend on its cryptography. This story lands the schema they write to and the shared access types. Prerequisites: `STR-002`, `STR-003`.

## Goal
Define the Drizzle ORM PostgreSQL 16 schema and initial SQL migration for all 8 `DOM-001` and `DOM-002` tables with exact UUIDv7 primary keys, foreign-key referential actions, `CHECK` constraints, and indexes, and define the shared `src/modules/access/types.ts` contract.

## Scope
**In Scope:**

- Drizzle table definitions (`pgTable`) and typed row/insert exports for all 8 `CMP-001` tables in `home-bar-app:src/db/schema/access.ts`: `user_profiles`, `user_sessions`, `guest_access_policy`, `promotion_display_sessions`, `display_pairing_codes`, `api_tokens`, `rate_limit_buckets`, and `idempotency_keys`.
- Custom Drizzle `bytea` column helper (`Buffer` <-> PostgreSQL `bytea`) for fixed-length 32-byte SHA-256 digests, 12-byte AES-GCM nonces, and AEAD ciphertexts.
- Versioned Drizzle Kit SQL migration under `home-bar-app:drizzle/` creating all 8 tables, `CHECK` constraints, unique indexes, composite primary key on `idempotency_keys`, and sort/reconciliation indexes.
- `src/modules/access/types.ts`: `PrincipalType`, `ApiTokenScope`, `AuthContext`, `RoutePolicy`, `AuthResult`, consumed by `CMP-001`–`CMP-005`.
- The `access` export line in `src/db/schema/index.ts`.

**Out of Scope:**

- Drizzle pool configuration, `src/env.ts`, and the `src/instrumentation.ts` hook registry (`STR-002`).
- `src/modules/access/bootstrap.ts` and its startup hook registration (`STR-007`).
- HKDF-SHA256, AES-256-GCM, and Argon2id/`scrypt` implementations (`STR-007`).
- Catalog, Reviews, Promotion, and `media_deletion_outbox` schemas (owned by `EPC-001`, `EPC-004`–`EPC-006`).
- Emergency revocation CLI scripts (`scripts/homebar-cli.ts`, owned by `EPC-001` / `STR-005`).

## Target Files / Modules
- `home-bar-app:src/db/schema/access.ts` — Drizzle PostgreSQL 16 schema for all 8 `DOM-001` & `DOM-002` tables, custom `bytea` type, constraints, and indexes.
- `home-bar-app:src/db/schema/index.ts` — adds the `access` export.
- `home-bar-app:drizzle/<next>_access_identity_schema.sql` — migration generated from `src/db/schema/access.ts` under Drizzle Kit's next sequential name at merge time (regenerate if another migration merges first). Hand-written SQL is needed only if Drizzle Kit cannot express a partial index or `CHECK` below.
- `home-bar-app:src/modules/access/types.ts` — shared access types (no runtime imports).

## Implementation Details
1. **Custom `bytea` Column Type & UUIDv7 Convention (`ADR-004`):**
   - Define `bytea` via Drizzle `customType<{ data: Buffer; driverData: Buffer }>({ dataType: () => "bytea" })`.
   - Every entity table (except singleton `guest_access_policy`, `rate_limit_buckets`, and `idempotency_keys`) uses `uuid("id").primaryKey()` populated in application code with time-ordered **UUIDv7** strings (never PostgreSQL `SERIAL` or `BIGSERIAL`).
2. **Exact `DOM-001` Tables (`src/db/schema/access.ts`):**
   - **`user_profiles`:**
     - `id`: `uuid("id").primaryKey()`
     - `google_sub`: `varchar("google_sub", { length: 255 }).notNull().unique()`
     - `display_name`: `varchar("display_name", { length: 120 }).notNull()`
     - `verified_email`: `varchar("verified_email", { length: 320 })` *(nullable; strictly server-only — never selected by public/export helpers)*
     - `avatar_hash16`: `char("avatar_hash16", { length: 16 })` *(nullable; `CHECK (avatar_hash16 IS NULL OR avatar_hash16 ~ '^[0-9a-f]{16}$')`)*
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - **`user_sessions`:**
     - `id`: `uuid("id").primaryKey()`
     - `user_profile_id`: `uuid("user_profile_id").notNull().references(() => userProfiles.id, { onDelete: "cascade" })`
     - `token_hash`: `bytea("token_hash").notNull().unique()` (`CHECK (octet_length(token_hash) = 32)`)
     - `deployment_gen`: `varchar("deployment_gen", { length: 64 }).notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - `last_seen_at`: `timestamp("last_seen_at", { withTimezone: true }).notNull().defaultNow()`
     - `revoked_at`: `timestamp("revoked_at", { withTimezone: true })` *(nullable)*
     - Indexes: `idx_user_sessions_user_profile_id` on `(user_profile_id)`, `idx_user_sessions_active_gen` on `(deployment_gen) WHERE revoked_at IS NULL`.
3. **Exact `DOM-002` Tables (`src/db/schema/access.ts`):**
   - **`guest_access_policy`** *(singleton row)*:
     - `id`: `integer("id").primaryKey()` (`CHECK (id = 1)`)
     - `access_epoch`: `bigint("access_epoch", { mode: "number" }).notNull()` (`CHECK (access_epoch >= 1)`)
     - `house_code_hash`: `text("house_code_hash").notNull()`
     - `house_code_ciphertext`: `bytea("house_code_ciphertext").notNull()`
     - `house_code_nonce`: `bytea("house_code_nonce").notNull()` (`CHECK (octet_length(house_code_nonce) = 12)`)
     - `rotated_at`: `timestamp("rotated_at", { withTimezone: true }).notNull().defaultNow()`
     - `rotated_by_actor_type`: `varchar("rotated_by_actor_type", { length: 32 }).notNull()` (`CHECK (rotated_by_actor_type IN ('cohost_browser', 'api_token', 'bootstrap'))`)
     - `rotated_by_actor_id`: `uuid("rotated_by_actor_id")` *(nullable)*
     - `rotated_by_label`: `varchar("rotated_by_label", { length: 80 }).notNull()`
   - **`promotion_display_sessions`:**
     - `id`: `uuid("id").primaryKey()`
     - `token_hash`: `bytea("token_hash").notNull().unique()` (`CHECK (octet_length(token_hash) = 32)`)
     - `label`: `varchar("label", { length: 80 })` *(nullable)*
     - `paired_by_actor_type`: `varchar("paired_by_actor_type", { length: 32 }).notNull()` (`CHECK (paired_by_actor_type IN ('cohost_browser', 'api_token'))`)
     - `paired_by_actor_id`: `uuid("paired_by_actor_id")` *(nullable)*
     - `paired_by_label`: `varchar("paired_by_label", { length: 80 }).notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `last_check_in_at`: `timestamp("last_check_in_at", { withTimezone: true })` *(**nullable**; initialized `NULL` at pairing approval per `DOM-002` and `REV-009 [G1]`)*
     - `revoked_at`: `timestamp("revoked_at", { withTimezone: true })` *(nullable)*
     - `revoked_reason`: `varchar("revoked_reason", { length: 32 })` *(nullable; `CHECK (revoked_reason IS NULL OR revoked_reason IN ('individual', 'revoke_all'))`)*
     - Indexes: `idx_promotion_display_sessions_sort` on `(created_at DESC, id DESC)`, partial index `idx_promotion_display_sessions_unrevoked` on `(created_at DESC, id DESC) WHERE revoked_at IS NULL`.
   - **`display_pairing_codes`:**
     - `id`: `uuid("id").primaryKey()`
     - `code_hash`: `bytea("code_hash").notNull().unique()` (`CHECK (octet_length(code_hash) = 32)`)
     - `poll_secret_hash`: `bytea("poll_secret_hash").notNull().unique()` (`CHECK (octet_length(poll_secret_hash) = 32)`)
     - `status`: `varchar("status", { length: 16 }).notNull()` (`CHECK (status IN ('pending', 'approved', 'claimed', 'expired'))`)
     - `display_session_id`: `uuid("display_session_id").references(() => promotionDisplaySessions.id, { onDelete: "set null" })` *(nullable)*
     - `handoff_ciphertext`: `bytea("handoff_ciphertext")` *(nullable)*
     - `handoff_nonce`: `bytea("handoff_nonce")` *(nullable; `CHECK (handoff_nonce IS NULL OR octet_length(handoff_nonce) = 12)`)*
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - `approved_at`: `timestamp("approved_at", { withTimezone: true })` *(nullable)*
     - `claimed_at`: `timestamp("claimed_at", { withTimezone: true })` *(nullable)*
     - Indexes: `idx_display_pairing_codes_status_expires` on `(status, expires_at)`.
   - **`api_tokens`:**
     - `id`: `uuid("id").primaryKey()`
     - `token_prefix`: `char("token_prefix", { length: 8 }).notNull()`
     - `token_hash`: `bytea("token_hash").notNull().unique()` (`CHECK (octet_length(token_hash) = 32)`)
     - `label`: `varchar("label", { length: 80 }).notNull()`
     - `scope`: `varchar("scope", { length: 16 }).notNull()` (`CHECK (scope IN ('read', 'write', 'admin'))`)
     - `deployment_gen`: `varchar("deployment_gen", { length: 64 }).notNull()`
     - `created_by_user_id`: `uuid("created_by_user_id").references(() => userProfiles.id, { onDelete: "set null" })` *(nullable; **`ON DELETE SET NULL`** so guest/former-Co-Host profile purges retain token audit history per `DOM-001` & `DOM-002`)*
     - `created_by_display_name`: `varchar("created_by_display_name", { length: 120 }).notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - `last_used_at`: `timestamp("last_used_at", { withTimezone: true })` *(nullable)*
     - `revoked_at`: `timestamp("revoked_at", { withTimezone: true })` *(nullable)*
     - `revoked_reason`: `varchar("revoked_reason", { length: 32 })` *(nullable; `CHECK (revoked_reason IS NULL OR revoked_reason IN ('individual', 'revoke_all', 'deployment_kill_switch', 'cli_revoke_all'))`)*
     - Indexes: `idx_api_tokens_sort` on `(created_at DESC, id DESC)`, `idx_api_tokens_creator` on `(created_by_user_id)`, partial index `idx_api_tokens_unrevoked_gen` on `(deployment_gen) WHERE revoked_at IS NULL`.
   - **`rate_limit_buckets`:**
     - `bucket_key`: `varchar("bucket_key", { length: 160 }).primaryKey()`
     - `count`: `integer("count").notNull()` (`CHECK (count >= 0)`)
     - `window_start`: `timestamp("window_start", { withTimezone: true }).notNull()`
     - `blocked_until`: `timestamp("blocked_until", { withTimezone: true })` *(nullable)*
     - Index: `idx_rate_limit_buckets_window_start` on `(window_start)` for opportunistic pruning.
   - **`idempotency_keys`:**
     - `actor_key`: `varchar("actor_key", { length: 128 }).notNull()`
     - `idempotency_key`: `varchar("idempotency_key", { length: 128 }).notNull()`
     - Composite primary key: `primaryKey({ columns: [table.actorKey, table.idempotencyKey] })`
     - `method`: `varchar("method", { length: 16 }).notNull()`
     - `path`: `varchar("path", { length: 255 }).notNull()`
     - `request_sha256`: `bytea("request_sha256").notNull()` (`CHECK (octet_length(request_sha256) = 32)`)
     - `status_code`: `integer("status_code").notNull()`
     - `response_body`: `jsonb("response_body").notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - Index: `idx_idempotency_keys_expires_at` on `(expires_at)` for opportunistic pruning.
4. **Shared Access Types (`src/modules/access/types.ts`):**
   ```ts
   import type { ApiErrorCode } from "@/lib/http/errors";

   export type PrincipalType =
     | "ANONYMOUS" | "GUEST_PASS" | "BAR_GUEST_AUTH_UNLOCKED" | "BAR_GUEST_AUTH_LOCKED"
     | "COHOST_BROWSER" | "DISPLAY_SESSION" | "API_TOKEN";
   export type ApiTokenScope = "read" | "write" | "admin";

   export interface AuthContext {
     principalType: PrincipalType;
     userProfileId: string | null;
     userSessionId: string | null;
     displayName: string | null;          // API_TOKEN: the token's label
     isCoHost: boolean;
     hasGuestAccess: boolean;
     guestPassEpoch: number | null;
     guestPassExpiresAt: string | null;   // YYYY-MM-DDTHH:MM:SSZ
     displaySessionId: string | null;
     apiTokenId: string | null;
     apiTokenScope: ApiTokenScope | null;
     requestId: string;
     setCookieHeaders: string[];          // handlers append every entry to the response
     rateLimitHeaders: Record<string, string>;
   }

   export interface RoutePolicy {
     allowedPrincipals: readonly PrincipalType[];
     requiredApiTokenScope?: ApiTokenScope;
     hardBanReason?: string;
     isPromotionRoute: boolean;
     isCoHostOnly?: boolean;
     rateLimitBucket?: "api_read" | "api_mutation" | "photo_upload" | "promotion_checkin" | "pairing_claim";
     isCheckIn?: boolean;
     failureMode: "api_json" | "html_gate_redirect" | "promotion_pairing_screen";
   }

   export type AuthResult =
     | { ok: true; auth: AuthContext }
     | { ok: false; code: ApiErrorCode; response: Response; setCookieHeaders: string[] };
   ```
   Every route policy constant is written `{ ... } satisfies RoutePolicy`, so an unknown field fails typecheck.

## Acceptance Criteria
- [ ] `drizzle-kit migrate` applies cleanly against a fresh PostgreSQL 16 database and creates all 8 tables with every column, `CHECK` constraint, `ON DELETE CASCADE` (`user_sessions.user_profile_id`), `ON DELETE SET NULL` (`api_tokens.created_by_user_id`, `display_pairing_codes.display_session_id`), unique index, composite PK, and sort index specified above.
- [ ] `guest_access_policy` rejects any attempt to insert `id != 1` or `access_epoch < 1` at the database constraint layer.
- [ ] `promotion_display_sessions.last_check_in_at` allows `NULL` on insert and has no non-null default.
- [ ] Deleting a `user_profiles` row cascades to `user_sessions` and sets `api_tokens.created_by_user_id = NULL` while preserving `api_tokens.created_by_display_name`.
- [ ] `types.ts` compiles with exactly the fields above, and `src/db/schema/index.ts` exports the `access` tables.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `avatar_hash16` insert receives uppercase hex or wrong length (e.g., 15 chars) | Rejected by PostgreSQL `CHECK (avatar_hash16 IS NULL OR avatar_hash16 ~ '^[0-9a-f]{16}$')` constraint. |
| `token_hash` or `handoff_nonce` has wrong byte length | Rejected by PostgreSQL `octet_length(...)` `CHECK` constraint (`32` bytes for hashes, `12` bytes for GCM nonces). |

## Verification
- Verified by `VER-002` case `T1` (migration, constraints, and `ON DELETE CASCADE`/`SET NULL`).
