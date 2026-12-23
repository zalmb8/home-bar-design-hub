---
id: STR-003
type: str
title: "Implement Shared HTTP Error Envelope, Strict Pagination, Headers, Cookies, and OpenAPI Registry"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-001]
  implements: [CTR-002, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-001]
  informed_by: [RFC-001]
---

# STR-003: Implement Shared HTTP Error Envelope, Strict Pagination, Headers, Cookies, and OpenAPI Registry

## Goal
Implement the shared HTTP transport primitives consumed by all `/api/v1/*`, `/enter/*`, `/auth/google/*`, and `/api/v1/media/*` handlers across `EPC-002`–`EPC-006`: the `ADR-004` JSON error envelope and complete 34-code error taxonomy, strict non-clamping pagination/query parsing, canonical caching and rate-limit header builders, secure cookie serializers, and the shared Zod-to-OpenAPI 3.1.0 specification registry and route manifest.

## Scope
**In Scope:**

- `src/lib/http/errors.ts`: `ADR-004` JSON error envelope, complete `ApiErrorCode` enum covering `ADR-004` §2.3 plus `CTR-002`–`CTR-007` (including `400 BAD_REQUEST` `csrf_origin_mismatch` per `REV-009 [G3]` and `409 CONFLICT` per `CTR-006`), `AppError` hierarchy, `ZodError` mapper, and sanitized `toErrorResponse` handler.
- `src/lib/http/pagination.ts`: strict `limit` (`1..100`, default `50`), `offset` (`>= 0`, default `0`), `q` (`<= 200` chars), and allowlisted `sort` parsers rejecting invalid inputs with `422 VALIDATION_ERROR` (never silently clamped), plus `{ items, pagination: { limit, offset, total, hasMore } }` envelope builder.
- `src/lib/openapi/manifest.ts`: explicit route-registration manifest.
- `src/lib/http/headers.ts`: canonical `Cache-Control`, `Vary`, `ETag`, `X-RateLimit-*`, `Retry-After`, `X-Robots-Tag`, `X-Request-Id`, and ISO-8601 UTC `Z` timestamp helpers.
- `src/lib/http/cookies.ts`: canonical auth cookie constants (`hb_identity`, `hb_guest_pass`, `hb_display`, `hb_oidc_tx`, `hb_pair_poll`), `HttpOnly`/`Secure`/`SameSite=Lax` serialization (with `localhost` dev HTTP exception disabled in `production`), `serializeSetCookie` / `serializeClearCookie`, multi-cookie `Set-Cookie` appender, and safe request cookie parser.
- `src/lib/openapi/registry.ts`: singleton Zod-to-OpenAPI 3.1.0 registry pre-registering shared error/pagination schemas and security schemes (`BearerAuth`, `CoHostCookie`, `GuestPassCookie`, `DisplaySessionCookie`) with `buildOpenApiDocumentFrom(registry)` (the public `buildOpenApiDocument()` lives in `manifest.ts`).

**Out of Scope:**

- Implementing `authenticateRequest` middleware or rate-limit storage (`EPC-002` `STR-009`).
- Implementing the `GET /api/v1/openapi.json` gated HTTP route handler (`EPC-002` `STR-011`, which calls `buildOpenApiDocument()`).
- Registering resource-specific endpoint paths (`EPC-002`–`EPC-006`).

## Target Files / Modules
- `home-bar-app:src/lib/http/errors.ts`
- `home-bar-app:src/lib/http/pagination.ts`
- `home-bar-app:src/lib/http/headers.ts`
- `home-bar-app:src/lib/http/cookies.ts`
- `home-bar-app:src/lib/openapi/registry.ts`
- `home-bar-app:src/lib/openapi/manifest.ts`

## Implementation Details
1. **Standard Error Envelope & Taxonomy (`src/lib/http/errors.ts`):**
   - Exact `ADR-004` §2.1 JSON wire shape:
     ```ts
     export interface ApiErrorEnvelope {
       error: {
         code: ApiErrorCode;
         message: string;
         retryable: boolean;
         requestId: string;
         details: Record<string, unknown> | null;
       };
     }
     ```
   - Export exhaustive `API_ERROR_CODES` constant and `ApiErrorCode` union (exactly 34 canonical codes across `ADR-004` §2.3 and `CTR-002`–`CTR-007`):
     - **`400`**: `BAD_REQUEST` (with the dedicated `csrfOriginMismatchError()` helper setting `details: { reason: "csrf_origin_mismatch" }`; NEVER emits `403 FORBIDDEN_SCOPE` per `REV-009 [G3]`).
     - **`401`**: `AUTH_REQUIRED`, `GUEST_PASS_EXPIRED`, `GUEST_PASS_REVOKED`, `COHOST_SESSION_EXPIRED`, `GOOGLE_AUTH_REQUIRED`, `DISPLAY_SESSION_INVALID`, `DISPLAY_SESSION_REVOKED`, `DISPLAY_SESSION_EXPIRED`, `API_TOKEN_INVALID`, `API_TOKEN_EXPIRED`, `API_TOKEN_REVOKED`, `HOUSE_CODE_INVALID`, `ENTRY_TOKEN_INVALID`, `PAIRING_CODE_INVALID`.
     - **`403`**: `FORBIDDEN_COHOST_REQUIRED`, `FORBIDDEN_NOT_OWNER`, `FORBIDDEN_SCOPE`, `PROMOTION_DISPLAY_REQUIRED`, `API_TOKEN_INSUFFICIENT_SCOPE`, `API_TOKEN_ACTION_FORBIDDEN`.
     - **`404`**: `NOT_FOUND`.
     - **`409`**: `REFERENCE_CONFLICT`, `DUPLICATE_RESOURCE`, `IDEMPOTENCY_KEY_CONFLICT`, `CONFIRMATION_REQUIRED`, `CONFLICT` (`CTR-006` optimistic concurrency `If-Match` / `expectedUpdatedAt`, `details: { currentUpdatedAt }`).
     - **`413`**: `PAYLOAD_TOO_LARGE`.
     - **`415`**: `UNSUPPORTED_MEDIA_TYPE`.
     - **`422`**: `VALIDATION_ERROR` (`details: { fields: ValidationFieldIssue[] }`).
     - **`429`**: `RATE_LIMITED` (`retryable: true`, `details: { retryAfterSeconds: number; bucket: string }`).
     - **`500`**: `INTERNAL_ERROR` (`retryable: true`).
     - **`503`**: `SERVICE_UNAVAILABLE` (`retryable: true`).
     - **`504`**: `GATEWAY_TIMEOUT` (`retryable: true`).
   - `AppError` constructor: `new AppError({ status, code, message, retryable?, details?, headers? })`. `retryable` defaults to `status === 429 || status >= 500`; every `4xx` except `429` MUST emit `retryable: false` (`ADR-004` §1.7 & §2.1).
   - Named subclasses of `AppError`: `ValidationError(fields)`, `NotFoundError(message?)`, `PayloadTooLargeError(message?, details?)`, `UnsupportedMediaTypeError(message?, details?)`, `ServiceUnavailableError(message?, retryAfterSeconds?, details?)`.
   - Validation issue shape everywhere: `export interface ValidationFieldIssue { field: string; code: string; message: string }`. Bounds are stated in `message`.
   - Factory helpers (each returns an `AppError`; callers `throw` it):

     | Helper | Signature |
     | :--- | :--- |
     | `badRequest` | `(message: string, details?)` |
     | `csrfOriginMismatchError` | `()` → `400 BAD_REQUEST`, `{ reason: "csrf_origin_mismatch" }` |
     | `validationError` | `(fields: ValidationFieldIssue[])` |
     | `unauthorized` | `(code: <any 401 code>, message?)` |
     | `forbidden` | `(code: <any 403 code>, message?, details?)` |
     | `notFound` | `(message?)` |
     | `conflict` | `(code: <any 409 code>, message: string, details?)` |
     | `payloadTooLarge` / `unsupportedMediaType` | `(message?, details?)` |
     | `rateLimited` | `(retryAfterSeconds: number, bucket: string, headers?)` |
     | `serviceUnavailable` | `(retryAfterSeconds?: number, details?: Record<string, unknown>)` |
     | `internalError` | `()` |

   - Also export `fromZodError(zodError): ValidationError`, mapping each Zod issue to `{ field: path.join("."), code, message }` (capping `fields` at `50` entries and adding `truncated: true, totalIssues` to `details` only when `zodError.issues.length > 50`).
   - `toErrorResponse(err: unknown, requestId: string, extraHeaders?: HeadersInit): Response`:
     - Maps `AppError` directly and `ZodError` to `422 VALIDATION_ERROR`.
     - Maps any unknown error to `500 INTERNAL_ERROR` with static generic message (`"An unexpected server error occurred."`), logging internal diagnostics with `requestId` server-side while guaranteeing **zero** stack traces, SQL fragments, House Codes, raw tokens, or emails in the response body (`ADR-004` §2.1, `NFR-001`).
     - Always emits `Content-Type: application/json; charset=utf-8`, `Cache-Control: no-store`, `Vary: Authorization, Cookie`, `X-Robots-Tag: noindex, nofollow`, and `X-Request-Id: requestId`, merges `extraHeaders` (appending every `Set-Cookie`) (plus `Retry-After` and `X-RateLimit-*` when present on `AppError.headers`).
   - Export `getRequestId(req: Request): string` reading `req.headers.get("x-request-id")` set by `src/middleware.ts` with a fresh `req_<uuid>` fallback.
2. **Strict Pagination, Search & Sort Helpers (`src/lib/http/pagination.ts`):**
   - `parsePaginationParams(searchParams: URLSearchParams, opts?: { defaultLimit?: number; maxLimit?: number }): { limit: number; offset: number }`:
     - Defaults: `limit = 50`, `offset = 0`, bounds `1 <= limit <= 100`, `offset >= 0` (`ADR-004` §1.3).
     - Strict base-10 integer regex `/^-?\d+$/` before `Number.parseInt(..., 10)` and `Number.isSafeInteger(...)`. Reject floats (`"10.5"`), empty strings (`limit=`), alpha suffixes (`"20px"`), `limit < 1` (`0`, `-1`), `limit > 100` (`101`), or `offset < 0` (`-1`) by throwing `422 VALIDATION_ERROR` with `details.fields` reporting `{ field: "limit" | "offset", code, message }`. **NEVER clamp values silently.**
   - `buildPaginatedResponse<T>(items: T[], total: number, params: { limit: number; offset: number })`:
     - Returns `{ items, pagination: { limit, offset, total, hasMore: params.offset + items.length < total } }`.
   - `parseSearchQuery(searchParams: URLSearchParams): string | null`:
     - Trims `q`; returns `null` if absent or empty after trim; throws `422 VALIDATION_ERROR` if trimmed length `> 200` (`ADR-004` §1.3).
   - `parseSortParam<T extends string>(searchParams: URLSearchParams, allowlist: readonly T[], defaultSort: T): T`:
     - Returns `defaultSort` when omitted; throws `422 VALIDATION_ERROR` (`details.fields` listing allowed values) if value is not in `allowlist` (`ADR-004` §1.3).
3. **Canonical Headers & UTC Timestamp Helpers (`src/lib/http/headers.ts`):**
   - `RateLimitHeaderMeta`: `{ limit: number; remaining: number; resetUnixSeconds: number; retryAfterSeconds?: number }` (used by `applyRateLimitHeaders`).
   - `applyRateLimitHeaders(headers: Headers, meta: RateLimitHeaderMeta): void`: sets `X-RateLimit-Limit`, `X-RateLimit-Remaining` (`Math.max(0, meta.remaining)`), `X-RateLimit-Reset` (integer Unix epoch seconds from `meta.resetUnixSeconds`), and `Retry-After` (integer `Math.max(1, Math.ceil(meta.retryAfterSeconds))`) when provided (`ADR-004` §3.2).
   - `buildApiJsonHeaders(requestId: string, rateLimitHeaders?: Readonly<Record<string, string>>): Headers`: sets `Content-Type: application/json; charset=utf-8`, `Cache-Control: no-store`, `Vary: Authorization, Cookie`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id: requestId`, copying any entries in `rateLimitHeaders` onto the returned `Headers` as given.
   - `buildConditionalJsonHeaders(requestId: string, etag: string, rateLimitHeaders?: Readonly<Record<string, string>>): Headers`: same baseline (copying `rateLimitHeaders` as given) with `Cache-Control: private, no-cache` and strong `ETag` (`ADR-004` §1.1, used by `GET /api/v1/promotion/deck` and `GET /api/v1/openapi.json`).
   - `buildGatedMediaHeaders(requestId: string, etag: string, opts?: { byteSize?: number; is304?: boolean; rateLimitHeaders?: Readonly<Record<string, string>> }): Headers`: sets `Cache-Control: private, max-age=900, must-revalidate`, `ETag`, `Vary: Cookie, Authorization`, `X-Content-Type-Options: nosniff`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, copying any `opts.rateLimitHeaders` as given, plus `Content-Type: image/webp`, `Content-Disposition: inline`, and optional `Content-Length` on `200 OK` (`ADR-003` §4, `CTR-007`).
   - `buildEntryRedirectHeaders(requestId: string): Headers`: sets `Cache-Control: no-store`, `Referrer-Policy: no-referrer`, `X-Robots-Tag: noindex, nofollow`, `X-Request-Id` (`CTR-002`).
   - `formatUtcIso(date: Date = new Date()): string`: formats strict ISO-8601 UTC string `YYYY-MM-DDTHH:MM:SSZ` with milliseconds dropped (`ADR-004` §1.2).
   - `toIsoUtcSeconds(input: Date | number): string`: same format; a `number` is Unix seconds. `formatUtcIso` delegates to it.
4. **Secure Cookie Helpers (`src/lib/http/cookies.ts`):**
   - Export canonical cookie name and TTL constants matching `ADR-002` & `DOM-001`/`DOM-002`:
     - `COOKIE_IDENTITY = "hb_identity"` (`1_209_600` seconds / `14 days`)
     - `COOKIE_GUEST_PASS = "hb_guest_pass"` (`86_400` seconds / `24 hours`)
     - `COOKIE_DISPLAY = "hb_display"` (`31_536_000` seconds / `365 days`)
     - `COOKIE_OIDC_TX = "hb_oidc_tx"` (`600` seconds / `10 minutes`)
     - `COOKIE_PAIR_POLL = "hb_pair_poll"` (`600` seconds / `10 minutes`)
   - `shouldUseSecureCookies(env: { APP_ENV: string; APP_ORIGIN: string }): boolean`: returns `true` whenever `APP_ENV === "production"` OR `APP_ORIGIN.startsWith("https://")`; returns `false` **only** when `APP_ENV !== "production"` AND `APP_ORIGIN` targets `http://localhost` or `http://127.0.0.1` (`ADR-002` §1).
   - `serializeSetCookie(name: string, value: string, maxAgeSeconds: number, env): string`: rejects control chars/semicolons in `name`/`value`, emits `${name}=${value}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${Math.floor(maxAgeSeconds)}` plus `; Secure` when `shouldUseSecureCookies(env)` is true.
   - `serializeClearCookie(name: string, env): string` (the only cookie-clearing export; callers pass `getEnv()` as `env`): emits `${name}=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT` plus `; Secure` when applicable.
   - `appendSetCookie(headers: Headers, setCookieValue: string): void`: uses `headers.append("Set-Cookie", setCookieValue)` so clearing a stale cookie while setting a new cookie emits both `Set-Cookie` headers intact.
   - `parseCookies(cookieHeader: string | null): Map<string, string>`: splits on `;`, preserves `=` inside values (base64/signed tokens), trims whitespace, and ignores empty/malformed segments safely.
5. **Zod-to-OpenAPI 3.1.0 Registry (`src/lib/openapi/registry.ts`):**
   - Call `extendZodWithOpenApi(z)` once at module initialization.
   - Instantiate and export singleton `openApiRegistry = new OpenAPIRegistry()`.
   - Pre-register shared schemas (`ApiErrorEnvelopeSchema`, `ApiErrorCodeSchema`, `PaginationMetaSchema`, plus helper `createPaginatedSchema(itemSchema)`) and security schemes:
     - `BearerAuth` (`type: "http"`, `scheme: "bearer"`, `bearerFormat: "hb_tok_<8-char-base62>_<43-char-base64url>"`, describing `read` / `write` / `admin` scopes and the three API Token hard bans per `ADR-002` §5.4).
     - `CoHostCookie` (`type: "apiKey"`, `in: "cookie"`, `name: "hb_identity"`).
     - `GuestPassCookie` (`type: "apiKey"`, `in: "cookie"`, `name: "hb_guest_pass"`).
     - `DisplaySessionCookie` (`type: "apiKey"`, `in: "cookie"`, `name: "hb_display"`).
   - Export `buildOpenApiDocumentFrom(registry)` returning an OpenAPI `3.1.0` JSON object (`openapi: "3.1.0"`, `info: { title: "Home Bar API", version: "1.0.0" }`, `servers: [{ url: "/" }]`, `paths`, `components`) containing strictly static interface definitions and **zero** live household data, emails, or environment secrets (`ADR-004` §1.5, `CTR-002`).
6. **Route Manifest (`src/lib/openapi/manifest.ts`):**
   - Export an idempotent `registerApiRoutes(): void`, empty in this story. Every story that adds an `/api/v1/*` route appends its path registration here (directly or through a handler-free schema module it owns), never as a side effect of loading a route handler. `GET /api/v1/openapi.json` (`STR-011`) imports the manifest, so output never depends on which routes have loaded.
   - `registry.ts` and `manifest.ts` must not form an import cycle: `manifest.ts` imports `registry.ts`, and `buildOpenApiDocument()` is exported by `manifest.ts`, calling `registerApiRoutes()` and then `buildOpenApiDocumentFrom(openApiRegistry)`.

## Acceptance Criteria
- [ ] `src/lib/http/errors.ts` exports exactly 34 canonical `ApiErrorCode` values, maps `csrfOriginMismatchError()` to `400 BAD_REQUEST` with `{ reason: "csrf_origin_mismatch" }`, sets `retryable: true` strictly for `429`/`500`/`503`/`504`, and strips stack traces/secrets from unknown errors.
- [ ] `parsePaginationParams` defaults to `limit=50, offset=0` and throws `422 VALIDATION_ERROR` (never clamping) for `limit=0`, `limit=101`, `limit=-1`, `limit=10.5`, `limit=abc`, `offset=-1`, and `offset=1.5`.
- [ ] `buildPaginatedResponse` computes `hasMore` accurately across empty, partial, exact-boundary, and multi-page totals.
- [ ] `buildApiJsonHeaders`, `buildConditionalJsonHeaders`, `buildGatedMediaHeaders`, and `buildEntryRedirectHeaders` emit exact `ADR-003`/`ADR-004`/`CTR-002`/`CTR-007` `Cache-Control`, `Vary`, `X-Robots-Tag`, `X-Request-Id`, `X-RateLimit-*`, and `Retry-After` headers.
- [ ] `serializeSetCookie` and `serializeClearCookie` always emit `HttpOnly`, `SameSite=Lax`, `Path=/`, and emit `Secure` unconditionally in `production` (omitting `Secure` only for `http://localhost`/`http://127.0.0.1` in non-production).
- [ ] `buildOpenApiDocument()` outputs a valid OpenAPI `3.1.0` JSON object containing `BearerAuth`, cookie security schemes, `ApiErrorEnvelope`, and `PaginationMeta` with zero live data or secrets.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Cookie-authenticated mutation fails `Origin`/`Referer` CSRF check | `csrfOriginMismatchError()` returns `400 BAD_REQUEST` with `details: { reason: "csrf_origin_mismatch" }` and `retryable: false`—never `403 FORBIDDEN_SCOPE` (`REV-009 [G3]`). |
| Caller requests `?limit=101` or `?limit=0` or `?offset=-1` or `?limit=12.5` | `parsePaginationParams` throws `422 VALIDATION_ERROR` with `details.fields` entries `{ field, code, message }` naming the bounds—never silently clamped (`ADR-004` §1.3). |
| Caller supplies `?q=<201 chars>` or unknown `?sort=dropTable` | `parseSearchQuery` / `parseSortParam` throw `422 VALIDATION_ERROR` (`ADR-004` §1.3). |
| Unexpected runtime `Error` containing SQL or secret text reaches `toErrorResponse` | Emits sanitized `500 INTERNAL_ERROR` (`retryable: true`) with generic message and `requestId`; raw error message/stack never leaves the server (`ADR-004` §2.1). |
| Response clears stale `hb_identity` and sets fresh `hb_guest_pass` simultaneously | `appendSetCookie` emits two distinct `Set-Cookie` headers without overwriting the first. |
| `parseCookies` receives signed token containing `=` or malformed pair | Splits only on the first `=`, ignores empty keys, and returns clean `Map<string, string>`. |
| `APP_ENV=production` attempts to serialize cookie with `http://localhost` origin | `shouldUseSecureCookies` still returns `true` (`Secure` always forced in `production`, `ADR-002` §1). |

## Verification
- Verified by `VER-001` (`home-bar-app:tests/foundation/http-primitives.test.ts`).
