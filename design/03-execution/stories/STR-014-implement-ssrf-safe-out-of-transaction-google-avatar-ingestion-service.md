---
id: STR-014
type: str
title: "Implement SSRF-Safe Out-of-Transaction Google Avatar Ingestion Service"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-003]
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-003]
  verified_by: [VER-003]
  informed_by: [RFC-001]
---

# STR-014: Implement SSRF-Safe Out-of-Transaction Google Avatar Ingestion Service

## Goal

Implement the SSRF-hardened, non-throwing, out-of-transaction Google reviewer avatar ingestion helper (`ingestGoogleAvatar`) consumed by `CMP-001` during Google OIDC sign-in callbacks so guest devices and Promotion Mode displays never fetch images from Google directly and `CMP-001` remains the sole writer of `user_profiles.avatar_hash16`.

## Scope

**In Scope:**

- Strict URL and SSRF validation: `https` scheme only, port `443` only, zero embedded userinfo, strict hostname allowlist `^lh[3-6]\.googleusercontent\.com$`, IP-literal rejection, DNS resolution check rejecting all private/loopback/link-local/CGNAT/multicast/reserved IPv4 & IPv6 addresses (including IPv4-mapped IPv6), pinned-IP TLS connection (preventing DNS rebinding), and max `0–1` redirect hop with full re-validation.
- Strict network and payload bounds: `<= 2s` connect timeout, `<= 5s` total transfer timeout, and `<= 2 MB` (`2,097,152` bytes) streaming response body cap.
- Magic-byte verification for JPEG, PNG (still only), and still WebP; `<= 4096 × 4096` header dimension cap; EXIF/metadata stripping; sRGB conversion; centered-crop `128 × 128` (`fit: cover`) WebP rendering (`<= 25 KB`).
- Deterministic 16-char lowercase hex SHA-256 `avatarHash16` computation and idempotent/deduplicated write to `avatars/{userId}/{avatarHash16}.webp` via `MediaBlobStore.put`.
- Non-throwing failure contract returning `{ avatarHash16: null }` on any network, SSRF, decode, or storage error so Google OIDC sign-in is never aborted.

**Out of Scope:**

- Writing to `user_profiles.avatar_hash16` or calling `enqueueMediaDeletions` for superseded avatar keys (owned solely by `CMP-001` in `STR-008` inside its post-ingestion DB commit transaction).
- Google OIDC PKCE token exchange and `picture` claim extraction (owned by `CMP-001` in `STR-008`).
- Serving `/api/v1/media/avatars/{userId}/{avatarHash16}` over HTTP (owned by `STR-016`).

## Story Dependencies

`STR-003` (`src/lib/http/errors.ts`), `STR-004` (`MediaBlobStore`), `STR-013` (`src/modules/media/semaphore.ts`). `STR-008` imports `ingestGoogleAvatar`, so it follows this story; `STR-008` should pass the stored hash as `existingAvatarHash16` so the duplicate-write skip (`ADR-003` §3) runs in production.

## Target Files / Modules

- `home-bar-app:src/modules/media/avatar-ingest.ts` — Exports `ingestGoogleAvatar`, `validateGoogleAvatarUrl`, `isBlockedIpAddress`, `AvatarIngestOptions`, and `HttpsTransport`.

## Implementation Details

1. **Exported TypeScript Contract & Single-Writer Boundary (`CTR-007`, `DOM-001` Invariant 6):**
   ```ts
   export type HttpsTransport = (
     pinnedIp: string,     // address that already passed isBlockedIpAddress
     servername: string,   // allowlisted hostname used for SNI and certificate checks
     url: URL,
     signal: AbortSignal,
   ) => Promise<{ status: number; headers: Record<string, string | undefined>; body: Readable }>;

   export interface AvatarIngestOptions {
     blobStore?: MediaBlobStore;
     existingAvatarHash16?: string | null;
     dnsLookup?: (hostname: string) => Promise<Array<{ address: string; family: 4 | 6 }>>;
     httpsTransport?: HttpsTransport;
     requestId?: string;
   }

   export function validateGoogleAvatarUrl(rawUrl: string): URL;
   export function isBlockedIpAddress(ip: string): boolean;

   export async function ingestGoogleAvatar(
     userId: string,
     pictureUrl: string,
     opts?: AvatarIngestOptions,
   ): Promise<{ avatarHash16: string | null }>;
   ```
   - `ingestGoogleAvatar` accepts **no** `DbExecutor` or `DbTransaction` parameter and performs **zero** PostgreSQL reads or writes, guaranteeing `CMP-001` remains the sole writer of `user_profiles` and never holds DB locks across external HTTPS fetches.

2. **URL & Hostname Allowlist Validation (`validateGoogleAvatarUrl`):**
   - Reject empty strings or URLs exceeding `2,048` characters.
   - Parse with `new URL(rawUrl)` and enforce:
     - `url.protocol === "https:"` (reject `http:`, `file:`, `data:`, etc.).
     - `url.port === "" || url.port === "443"` (reject non-default ports such as `:8443` or `:80`).
     - `url.username === "" && url.password === ""` (reject embedded credentials such as `https://user@lh3.googleusercontent.com/...`).
     - `net.isIP(url.hostname) === 0` (reject IPv4/IPv6 literals).
     - `/^lh[3-6]\.googleusercontent\.com$/i.test(url.hostname)` (reject all non-allowlisted hosts, subdomains like `evil.lh3.googleusercontent.com`, lookalikes like `lh3.googleusercontent.com.evil.com`, and `lh2`/`lh7`).

3. **DNS Resolution & Pinned-IP SSRF Protection (`isBlockedIpAddress`):**
   - Resolve `url.hostname` via `dns.lookup(url.hostname, { all: true })` (or injected `opts.dnsLookup`). Require `addresses.length >= 1`.
   - Reject the entire fetch if **any** resolved address fails `isBlockedIpAddress(address)` (defense against multi-record DNS rebinding):
     - **Blocked IPv4 CIDRs:** `0.0.0.0/8` (current network), `10.0.0.0/8` (RFC 1918), `100.64.0.0/10` (CGNAT), `127.0.0.0/8` (loopback), `169.254.0.0/16` (link-local / cloud metadata `169.254.169.254`), `172.16.0.0/12` (RFC 1918), `192.0.0.0/24` (IETF protocol), `192.0.2.0/24` / `198.51.100.0/24` / `203.0.113.0/24` (TEST-NET), `192.168.0.0/16` (RFC 1918), `198.18.0.0/15` (benchmarking), `224.0.0.0/4` (multicast), `240.0.0.0/4` (reserved/broadcast).
     - **Blocked IPv6 CIDRs:** `::/128` (unspecified), `::1/128` (loopback), `::ffff:0:0/96` (IPv4-mapped IPv6 — extract embedded IPv4 and apply all IPv4 CIDR checks above), `fe80::/10` (link-local), `fc00::/7` (unique local), `ff00::/8` (multicast), `64:ff9b::/96` (NAT64) and `2002::/16` (6to4), both of which can embed private IPv4 addresses, `100::/64` (discard), `2001:db8::/32` (documentation).
   - All network I/O goes through `opts.httpsTransport ?? defaultHttpsTransport`, called once per hop with `(pinnedIp, servername, url, signal)`. `defaultHttpsTransport` uses Node `https.request` with a custom `lookup` callback returning `pinnedIp` and `servername`, so TLS certificate validation and SNI match the allowlisted Google hostname while eliminating TOCTOU DNS rebinding; it never follows redirects and owns the `2s` connect timeout. Tests inject a fake transport (the SSRF guard blocks loopback fixture servers).

4. **Redirect, Timeout & Streaming Size Limits (`ADR-003` §3):**
   - Disable automatic redirect following; manually handle at most **`1` redirect hop** (`301`, `302`, `303`, `307`, `308` with `Location` header):
     - Resolve `new URL(location, currentUrl)` and re-run **both** `validateGoogleAvatarUrl` and DNS `isBlockedIpAddress` validation before issuing the 2nd request.
     - Abort immediately if a 2nd redirect is returned (`hops > 1`).
   - Enforce **`2,000 ms` connect timeout** (abort socket if TCP+TLS handshake does not complete within `2s`) and **`5,000 ms` total transfer timeout** (single `AbortController` covering DNS, optional 1 redirect hop, and full body stream).
   - Require HTTP status `200`. Stream response chunks into a bounded buffer; abort immediately if cumulative bytes exceed **`2,097,152` bytes (`2 MB`)** or if response body is empty.

5. **Image Validation, `128 × 128` WebP Transform & Content-Addressed Deduplication:**
   - Verify magic bytes: accept JPEG (`FF D8 FF`), still PNG (`89 50 4E 47 0D 0A 1A 0A`, rejecting `acTL` APNG), and still WebP (`RIFF....WEBP`, rejecting animated WebP). Reject SVG, GIF, HTML, HEIC, or arbitrary payloads.
   - Read header metadata via `sharp(rawBuf, { limitInputPixels: 16_777_216, failOn: "error" }).metadata()`: require `width > 0`, `height > 0`, `width <= 4096`, `height <= 4096`, and `(pages ?? 1) === 1`.
   - Run the header read and every transform inside `STR-013`'s shared `withSharpSlot` (`max 2`). If no slot frees within `3,000 ms`, log a warning and return `{ avatarHash16: null }`. Do not hold a slot across the network fetch or `blobStore.put`.
   - Transform upright into sRGB `128 × 128` square WebP with 100% metadata stripped (never call `.keepMetadata()`):
     - `.rotate().toColorspace("srgb").resize(128, 128, { fit: "cover", position: "centre" }).webp({ quality })`
     - Start at `quality = 80`; if output exceeds `25,600` bytes (`25 KB`), step down `[72, 65, 55]` until `<= 25,600` bytes.
   - Compute `avatarHash16 = crypto.createHash("sha256").update(webpBuffer).digest("hex").slice(0, 16)` (exact 16 lowercase hex characters matching `/^[0-9a-f]{16}$/`).
   - **Deduplicated idempotent write:** If `opts?.existingAvatarHash16 === avatarHash16`, skip calling `blobStore.put` and return `{ avatarHash16 }`. Otherwise call `await blobStore.put({ key: \`avatars/\${userId}/\${avatarHash16}.webp\`, body: webpBuffer, contentType: "image/webp" })` and return `{ avatarHash16 }`.

6. **Non-Throwing Graceful Degradation:**
   - Wrap the full execution in `try / catch`. On any SSRF rejection, DNS error, timeout, `> 2 MB` body, non-200 response, invalid image, or `MediaBlobStore.put` failure, log a structured warning containing `requestId`, `userId`, and sanitized failure reason (never logging `verifiedEmail`, OAuth tokens, or query strings) and return `{ avatarHash16: null }`.

## Acceptance Criteria

- [ ] Avatar `sharp` work shares the `max 2` semaphore with the photo pipeline and returns `{ avatarHash16: null }` on semaphore timeout; NAT64 `64:ff9b::/96` and 6to4 `2002::/16` addresses are blocked.
- [ ] Valid `https://lh3.googleusercontent.com/...` JPEG/PNG/WebP avatar produces an exact `128 × 128` stripped sRGB WebP `<= 25 KB`, writes `avatars/{userId}/{avatarHash16}.webp` to `MediaBlobStore`, and returns `{ avatarHash16 }` matching `/^[0-9a-f]{16}$/`.
- [ ] When `opts.existingAvatarHash16` matches the newly hashed WebP bytes, `MediaBlobStore.put` is skipped (zero duplicate writes) and `{ avatarHash16 }` is returned.
- [ ] All SSRF vectors (non-HTTPS, non-443 port, userinfo, non-allowlisted host, IP literal, private/loopback/link-local/IPv4-mapped IPv6 DNS resolution, redirect to disallowed host, `> 1` redirect hop) fail closed with zero outbound private-network request and return `{ avatarHash16: null }` without throwing.
- [ ] Connect timeout (`> 2s`), total timeout (`> 5s`), oversized body (`> 2 MB`), non-image/SVG/GIF/APNG/animated-WebP bytes, and `> 4096 × 4096` images abort cleanly and return `{ avatarHash16: null }` without throwing.
- [ ] `ingestGoogleAvatar` performs zero PostgreSQL reads or writes, keeping `CMP-001` as sole writer of `user_profiles`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `pictureUrl` uses `http://`, port `:8443`, or `user:pass@lh3.googleusercontent.com` | Rejected by `validateGoogleAvatarUrl`; logs warning; returns `{ avatarHash16: null }`. |
| Hostname `lh2.googleusercontent.com`, `lh3.googleusercontent.com.attacker.test`, or `169.254.169.254` | Rejected by allowlist/IP-literal check; zero network call; returns `{ avatarHash16: null }`. |
| Allowlisted host resolves to `127.0.0.1`, `10.0.0.5`, `169.254.169.254`, `::1`, or `::ffff:127.0.0.1` | Rejected by `isBlockedIpAddress` before TCP connect; returns `{ avatarHash16: null }`. |
| Single `302` redirect to `https://lh4.googleusercontent.com/...` (public IP) | Allowed after full URL + DNS re-validation; ingests normally. |
| Single `302` redirect to `https://internal.local/...` or a 2nd redirect (`hop 2`) | Aborted before following disallowed/2nd hop; returns `{ avatarHash16: null }`. |
| Slow server stalls connect (`> 2s`) or transfer (`> 5s`) | `AbortController` cancels request; logs warning; returns `{ avatarHash16: null }`. |
| Response exceeds `2 MB` (`2,097,153` bytes) or returns SVG / `5000 × 5000` PNG | Stream destroyed / decoder rejected; returns `{ avatarHash16: null }`. |
| `MediaBlobStore.put` throws transient R2 error | Caught and logged; returns `{ avatarHash16: null }` so Google OIDC sign-in still succeeds. |
| Wave 0A PR #79 media hardening *(routed `COR-N2`)* | Avatar transforms enforce a `10s` `sharp` `.timeout()` and pre-slot `> 100`-scan JPEG rejection (`jpeg-scans.ts`), degrading cleanly to `{ avatarHash16: null }` (`#23`). |

## Verification

- Verified by `VER-003` (`home-bar-app:tests/media/avatar-ingest.test.ts`, Cases `T9`–`T13`) executed via `npm run test -- tests/media/avatar-ingest.test.ts` in `home-bar-app`.
