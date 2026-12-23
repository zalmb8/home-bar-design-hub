---
id: STR-007
type: str
title: "Implement HKDF Cryptography, Stateless Entry Tokens, and 1350s Bucketed Rolling QR Minting"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, CTR-002, DOM-001, DOM-002]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-002, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-007: Implement HKDF Cryptography, Stateless Entry Tokens, and 1350s Bucketed Rolling QR Minting

## Goal
Implement all `CMP-001` cryptographic primitives (HKDF-SHA256 purpose-separated subkeys, canonicalized House Code hashing and AES-256-GCM AEAD, SHA-256 opaque token hashing, `hb_tok_*` generation, and compact HMAC-SHA256 `gp1.*`/`inv1.*`/`qr1.*`/`otx1.*` tokens) together with the `CTR-002` in-process service projections (`mintRollingQrToken`, `mintRollingQrTokensForDeck` with deterministic `1350s` bucket quantization, allowlisted `UserProfile` projections omitting `verifiedEmail`, and `isAllowlistedCoHost`), plus the idempotent `GuestAccessPolicy` bootstrap and `API_TOKEN_GENERATION` reconciliation. Prerequisites: `STR-002`, `STR-003`, `STR-006` (schema and `AuthContext` from `types.ts`).

## Scope
**In Scope:**

- HKDF-SHA256 key derivation (`node:crypto.hkdfSync`) from `getEnv().APP_SIGNING_SECRET_BYTES` producing six strictly domain-separated 32-byte subkeys: `oidc-tx`, `guest-pass`, `invite-link`, `rolling-qr`, `house-code-aead`, and `pairing-handoff`.
- Unambiguous 8-character CSPRNG code generator (`XXXX-XXXX`, 31-char alphabet `23456789ABCDEFGHJKMNPQRSTUVWXYZ`) and canonicalizers for House Codes (`trim` -> Unicode `NFC` -> `.toUpperCase()`) and Pairing Codes (strip whitespace/hyphens -> `.toUpperCase()`).
- Salted House Code hashing and constant-time verification (`scrypt` `N=16384, r=8, p=1, keylen=32` with 16-byte CSPRNG salt in self-describing PHC format, or Argon2id `m=19456, t=2, p=1` when bound), plus AES-256-GCM encrypt/decrypt with 12-byte CSPRNG nonce and 16-byte auth tag.
- Opaque 256-bit CSPRNG token generator, `SHA-256` 32-byte digest helper, constant-time `timingSafeEqual` helper, and `API Token` generator producing `hb_tok_<8-char-base62>_<43-char-base64url>` (`59` ASCII chars total) plus strict regex parser/validator.
- Compact HMAC-SHA256 sign/verify functions for `gp1.*` (`GuestPassToken`), `inv1.*` (`InviteLinkToken`), `qr1.*` (`RollingQrToken`), and `otx1.*` (`OidcAuthTransaction`).
- `CTR-002` in-process projections in `home-bar-app:src/modules/access/projections.ts`: `mintRollingQrToken`, `mintRollingQrTokensForDeck`, `getUserProfilePublic`, `getUserProfilesPublic`, `getUserProfilesForExport`, and `isAllowlistedCoHost`.
- `src/modules/access/bootstrap.ts` and its two startup hook registrations in `src/instrumentation.ts`.

**Out of Scope:**

- HTTP route handlers and cookies (owned by `STR-008`, `STR-010`, `STR-011`).
- Request authentication middleware and rate limiting (owned by `STR-009`).
- Google JWKS RS256/ES256 ID token verification (owned by `STR-008`).

## Target Files / Modules
- `home-bar-app:src/modules/access/crypto.ts` — HKDF-SHA256 subkeys, CSPRNG code & token generators, canonicalizers, House Code hash/verify & AES-256-GCM AEAD, pairing handoff AEAD, SHA-256 opaque hashing, compact signed tokens (`gp1.*`, `inv1.*`, `qr1.*`, `otx1.*`), and `1350s` bucket math.
- `home-bar-app:src/modules/access/projections.ts` — Typed `CTR-002` in-process exports consumed by `CMP-003`, `CMP-004`, and `CMP-005` (`mintRollingQrToken`, `mintRollingQrTokensForDeck`, `getUserProfilePublic`, `getUserProfilesPublic`, `getUserProfilesForExport`, `isAllowlistedCoHost`).
- `home-bar-app:src/modules/access/bootstrap.ts` — `bootstrapGuestAccessPolicy` and `reconcileApiTokenGeneration`.
- `home-bar-app:src/instrumentation.ts` — registers both as startup hooks.

## Implementation Details
1. **HKDF-SHA256 Purpose-Separated Subkeys (`src/modules/access/crypto.ts`, `ADR-002` §1):**
   - Derive 32-byte subkeys once per secret using `hkdfSync("sha256", masterKeyBytes, Buffer.from("home-bar-hkdf-v1", "utf8"), Buffer.from(purpose, "utf8"), 32)` for the exact 6 purpose strings:
     - `"oidc-tx"`, `"guest-pass"`, `"invite-link"`, `"rolling-qr"`, `"house-code-aead"`, `"pairing-handoff"`.
   - Reject any `APP_SIGNING_SECRET` whose decoded entropy is `< 32` bytes (256 bits) at derivation time.
2. **House Code & Pairing Code Generation, Canonicalization, Hashing & AEAD:**
   - **Unambiguous Alphabet:** `ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"` is **31** characters (excludes `0`, `O`, `1`, `I`, `L`; 8 characters give ~`39.6` bits). `generateUnambiguousCode()` picks each of 8 characters with `crypto.randomInt(ALPHABET.length)` (never `byte & 31` or `% 31`) and formats `XXXX-XXXX`.
   - **`canonicalizeHouseCode(raw: string): string`:** `raw.trim().normalize("NFC").toUpperCase()`. Validation bounds: `1..128` raw chars on public unlock; `6..64` canonicalized chars on Co-Host rotation (whitespace-only fails `< 6`).
   - **`normalizePairingCode(raw: string): string`:** strips all Unicode whitespace and `-`, uppercases, validates exact match `^[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{8}$`, and formats `XXXX-XXXX` before `SHA-256`.
   - **`hashHouseCode(canonical: string)` / `verifyHouseCode(canonical: string, storedHash: string): Promise<boolean>`:** Uses Node 22 built-in `crypto.scrypt` (`N = 16384, r = 8, p = 1, keylen = 32`, `maxmem = 64 * 1024 * 1024`) with 16-byte CSPRNG salt encoded as `$scrypt$N=16384,r=8,p=1$<base64-salt>$<base64-dk>` (and supports `$argon2id$...` if an Argon2id binding is configured per `ADR-002` §3.1). Always verifies via `crypto.timingSafeEqual`.
   - **`encryptHouseCode(canonical: string)` / `decryptHouseCode(ciphertext: Buffer, nonce: Buffer)`:** AES-256-GCM with HKDF `house-code-aead` subkey, 12-byte CSPRNG `nonce`, AAD `"home-bar:house-code:v1"`, storing `Buffer.concat([encrypted, authTag])` (`authTag` = trailing 16 bytes).
   - **`sealPairingHandoff(rawDisplayToken: string)` / `openPairingHandoff(ciphertext: Buffer, nonce: Buffer)`:** AES-256-GCM with HKDF `pairing-handoff` subkey, 12-byte CSPRNG `nonce`, AAD `"home-bar:pairing-handoff:v1"`.
3. **Opaque Tokens & `API Token` Format (`ADR-002` §5.2):**
   - `generateOpaqueToken()`: 32 bytes `crypto.randomBytes(32)` encoded as unpadded `base64url` (`43` chars, 256-bit entropy).
   - `sha256Bytes(value: string): Buffer`: 32-byte `SHA-256` digest of UTF-8 bytes.
   - `generateApiToken()`:
     - `tokenPrefix`: 8 characters uniformly sampled via rejection sampling from Base62 (`0-9A-Za-z`, never biased modulo).
     - `secret`: 32 bytes CSPRNG encoded as unpadded `base64url` (`43` chars).
     - `rawToken`: `hb_tok_${tokenPrefix}_${secret}` (exact length `59` ASCII chars).
     - `maskedToken`: `hb_tok_${tokenPrefix}…` (Unicode ellipsis `\u2026`).
     - `tokenHash`: `sha256Bytes(rawToken)` (32 bytes).
   - `isValidApiTokenFormat(raw: string): boolean`: strict regex `^hb_tok_[0-9A-Za-z]{8}_[A-Za-z0-9_-]{43}$`.
4. **Compact Stateless Signed Tokens (`DOM-001` §3, `DOM-002` §2):**
   - Wire format: `<prefix>.<base64url(JSON)>.<base64url(HMAC-SHA256("<prefix>.<payloadB64>", subkey))>`.
   - Verify prefix, exact 3-segment structure, constant-time MAC check (`timingSafeEqual`) against the matching subkey only (cross-subkey tokens MUST fail), strict JSON schema parse (`v === 1`), and timestamp bounds:
     - **`otx1.*` (`oidc-tx`):** `{ v: 1, state, nonce, codeVerifier, returnTo, iat, exp }` — enforces `exp - iat === 600` (`10m`) and `nowUnix < exp`.
     - **`gp1.*` (`guest-pass`):** `{ v: 1, ep, iat, exp, src }` (`src` ∈ `"qr" | "invite" | "code"`) — enforces `exp - iat <= 86400`, `exp > iat`, and returns decoded payload so middleware can distinguish `GUEST_PASS_EXPIRED` (`nowUnix >= exp`) vs. `GUEST_PASS_REVOKED` (`ep !== currentAccessEpoch`).
     - **`inv1.*` (`invite-link`):** `{ v: 1, ep, iat, exp }` — enforces `3600 <= exp - iat <= 604800`, `nowUnix < exp`, and `ep === currentAccessEpoch`.
     - **`qr1.*` (`rolling-qr`):** `{ v: 1, ep, dsid, iat, exp, cid }` (`cid: string | null`) — verifier enforces `exp > iat`, `exp - iat <= 3600` (`ADR-002` ceiling), `nowUnix < exp`, `ep === currentAccessEpoch`, and caller validates `promotion_display_sessions[dsid]` is `Active`.
5. **Deterministic `1350s` Bucketed Rolling QR Minting (`src/modules/access/projections.ts`, `CTR-002`, `DOM-002`):**
   - `computeRollingQrBucket(nowUnix: number)`:
     - `bucketId = Math.floor(nowUnix / 1350)`
     - `iat = bucketId * 1350`
     - `exp = iat + 2700` *(concrete 45-minute TTL quantized to 22.5-minute buckets)*
     - `issuedAt = toIsoUtcSeconds(iat)` *(`STR-003`; no milliseconds)*
     - `expiresAt = toIsoUtcSeconds(exp)`
   - **`mintRollingQrToken(txOrDb, authContext, cocktailId, nowUnix?)`:**
     - Runtime guard: if `authContext.principalType !== "DISPLAY_SESSION"` or `!authContext.displaySessionId`, `throw forbidden("PROMOTION_DISPLAY_REQUIRED")` (`NFR-001`).
     - Reads current `access_epoch` directly from `guest_access_policy` (`id = 1`) via `txOrDb` (zero TTL cache).
     - Signs `qr1.*` with `{ v: 1, ep: accessEpoch, dsid: authContext.displaySessionId, iat, exp, cid: cocktailId }`.
     - Returns `{ token, redeemUrl: "${getEnv().APP_ORIGIN}/enter/qr?t=${token}", bucketId, issuedAt, expiresAt }`.
   - **`mintRollingQrTokensForDeck(txOrDb, authContext, cocktailIds, nowUnix?)`:**
     - Same `DISPLAY_SESSION` runtime guard (`403 PROMOTION_DISPLAY_REQUIRED`).
     - Captures one `nowUnix = nowUnix ?? Math.floor(Date.now() / 1000)` and performs **one** `guest_access_policy` `access_epoch` read via `txOrDb`.
     - Mints `standby` (`cid: null`) and a `Map<string, MintedRollingQrToken>` (`byCocktailId`) for every `cocktailId` in `cocktailIds` using the exact same `(accessEpoch, bucketId, iat, exp)`.
     - Returns `{ accessEpoch, bucketId, issuedAt, expiresAt, serverTime: toIsoUtcSeconds(nowUnix), standby, byCocktailId }`.
6. **Allowlisted `UserProfile` & Co-Host Projections (`src/modules/access/projections.ts`, `CTR-002`, `DOM-001`):**
   - Define `UserProfilePublic`: `{ id: string; googleSub: string; displayName: string; avatarHash16: string | null; createdAt: string; updatedAt: string }` (**NEVER** selects or includes `verifiedEmail`).
   - `getUserProfilePublic(userId: string, txOrDb?: DbExecutor): Promise<UserProfilePublic | null>` — explicit column projection omitting `verified_email`.
   - `getUserProfilesPublic(userIds: string[], txOrDb?: DbExecutor): Promise<Map<string, UserProfilePublic>>` — deduplicated `IN (...)` query returning `Map`; empty input returns empty `Map` without DB hit.
   - `getUserProfilesForExport(txOrDb?: DbExecutor): Promise<UserProfilePublic[]>` — explicit column projection omitting `verified_email`, ordered deterministically by `id ASC` (`CTR-007` `data.json`).
   - `isAllowlistedCoHost(userId: string, txOrDb?: DbExecutor): Promise<boolean>` — queries strictly `verified_email` for `userId` and returns `row?.verifiedEmail !== null && row?.verifiedEmail !== undefined && getEnv().COHOST_ALLOWLIST.has(row.verifiedEmail)` without ever returning or logging the email string.
7. **Idempotent `GuestAccessPolicy` Startup & Post-Restore Bootstrap (`src/modules/access/bootstrap.ts`):**
   - `bootstrapGuestAccessPolicy(db: DbExecutor, now?: Date): Promise<{ bootstrapped: boolean; accessEpoch: number }>` generates a code with `generateUnambiguousCode()`, hashes and encrypts it, and runs `INSERT INTO guest_access_policy (...) VALUES (1, 1, ..., now, 'bootstrap', NULL, 'System Bootstrap') ON CONFLICT (id) DO NOTHING RETURNING access_epoch`.
   - On insert, log `{ event: "guest_access_policy_bootstrapped", accessEpoch: 1 }` (never the code, hash, or ciphertext). On conflict, read and return `{ bootstrapped: false, accessEpoch }` unchanged.
8. **`API_TOKEN_GENERATION` Startup Reconciliation (`bootstrap.ts`):**
   - `reconcileApiTokenGeneration(db: DbExecutor, currentGeneration: string, now?: Date): Promise<{ revokedCount: number }>` runs `UPDATE api_tokens SET revoked_at = $now, revoked_reason = 'deployment_kill_switch' WHERE revoked_at IS NULL AND deployment_gen <> $currentGeneration RETURNING id` and logs `{ event: "api_token_generation_reconciled", revokedCount }`.
9. **Startup Hooks (`src/instrumentation.ts`):** register, in this order, `bootstrapGuestAccessPolicy` (errors propagate and abort boot) and `reconcileApiTokenGeneration` with `getEnv().API_TOKEN_GENERATION` (catch a transient DB error, log a structured warning, and continue; per-request `deployment_gen` enforcement still fails closed). Use dynamic imports inside the Node-runtime branch.

## Acceptance Criteria
- [ ] All 6 HKDF-SHA256 subkeys derived from the same `APP_SIGNING_SECRET` are distinct 32-byte buffers; a token signed under `guest-pass` fails verification under `invite-link`, `rolling-qr`, and `oidc-tx` (and vice versa).
- [ ] `verifyHouseCode` succeeds for canonically equivalent inputs (e.g., `"  negroni-2026 "` and `"NEGRONI-2026"` with NFC normalization) and rejects mismatched codes in constant time; `decryptHouseCode` round-trips canonical plaintext and fails on tampered ciphertext or nonce.
- [ ] `generateApiToken()` always produces a 59-character string matching `^hb_tok_[0-9A-Za-z]{8}_[A-Za-z0-9_-]{43}$` with 32-byte `SHA-256` hash and masked form `hb_tok_<prefix>…`.
- [ ] `mintRollingQrTokensForDeck` invoked with two timestamps inside the same `1350s` bucket (e.g., `t = 1797630300` and `t = 1797631649`) produces byte-identical `token`, `redeemUrl`, `bucketId`, `issuedAt`, and `expiresAt` across every slide and `standby`; advancing to the next `1350s` bucket increments `bucketId` by `1` and rotates every token.
- [ ] `mintRollingQrToken` and `mintRollingQrTokensForDeck` throw `403 PROMOTION_DISPLAY_REQUIRED` for `COHOST_BROWSER`, `GUEST_PASS`, `BAR_GUEST_AUTH_UNLOCKED`, `API_TOKEN` (including `admin`), and `ANONYMOUS` callers.
- [ ] `getUserProfilePublic`, `getUserProfilesPublic`, and `getUserProfilesForExport` SQL queries never select `verified_email`, and returned objects contain zero `verifiedEmail` or `email` properties.
- [ ] `isAllowlistedCoHost(userId)` returns `true` only when `verified_email` is non-null and present in `getEnv().COHOST_ALLOWLIST`, and `false` immediately after removing that email from `COHOST_ALLOWLIST` or when `verified_email` is `null`.
- [ ] `bootstrapGuestAccessPolicy(db)` on an empty table seeds `id = 1`, `access_epoch = 1`, `'bootstrap'` / `'System Bootstrap'`, and an `XXXX-XXXX` code from the 31-char alphabet; a concurrent or second call is a no-op.
- [ ] `reconcileApiTokenGeneration(db, "2")` revokes every unrevoked token of another generation (including expired ones) and leaves others untouched; neither routine logs secrets.
- [ ] Booting the app runs both hooks; a failed bootstrap aborts boot, a failed reconciliation only warns.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Token payload tampered or truncated (even 1 bit flipped in payload or MAC) | Verification returns `{ valid: false, reason: "invalid_signature" }` without throwing unhandled JSON/Buffer exceptions. |
| `GuestPassToken` crafted with `exp - iat > 86400` or `RollingQrToken` with `exp - iat > 3600` | Rejected immediately even if MAC is valid (`ADR-002` TTL ceiling defense-in-depth). |
| `mintRollingQrTokensForDeck` called with `cocktailIds = []` | Succeeds and returns `{ accessEpoch, bucketId, issuedAt, expiresAt, serverTime, standby, byCocktailId: new Map() }` so Promotion Mode empty-state standby QR still works (`NFR-003`). |
| `mintRollingQrToken` called when `guest_access_policy` row `id = 1` is missing | Fails closed with `503 SERVICE_UNAVAILABLE` (`retryable: true`). |
| `decryptHouseCode` or `openPairingHandoff` called after `APP_SIGNING_SECRET` rotation or corrupted auth tag | Throws typed crypto decryption failure (`503 SERVICE_UNAVAILABLE` / internal diagnostic without logging secret material). |
| Replicas run `bootstrapGuestAccessPolicy` simultaneously | `ON CONFLICT (id) DO NOTHING` leaves exactly one row and raises no unique violation. |
| `getUserProfilesPublic([])` or unknown `userId` | Returns empty `Map` / `null` with zero SQL errors. |

## Verification
- Verified by `VER-002` cases `T2`, `T3` (bootstrap and reconciliation), `T4` (HKDF domain separation & cross-token rejection), `T5` (House Code canonicalization/scrypt/AES-GCM & `hb_tok_*` format/entropy), `T6` (`1350s` bucketed Rolling QR determinism, non-`DISPLAY_SESSION` `403 PROMOTION_DISPLAY_REQUIRED`, and epoch rotation), and `T7` (`getUserProfilePublic` / `getUserProfilesForExport` zero-email projection & `isAllowlistedCoHost`).
- Also unblocks `VER-001` case `T18` (`tests/foundation/backup-raw.integration.test.ts`): replace the empty `it.skip` `T18` placeholder with real post-restore idempotent `bootstrapGuestAccessPolicy` assertions and transition `VER-001` to `done` *(routed from `VER-001` review `COR-N2`)*.
