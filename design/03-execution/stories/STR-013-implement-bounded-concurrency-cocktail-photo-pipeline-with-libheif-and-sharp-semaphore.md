---
id: STR-013
type: str
title: "Implement Bounded-Concurrency Cocktail Photo Pipeline with libheif and Sharp Semaphore"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-003]
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-003, ADR-004]
  verified_by: [VER-003]
  informed_by: [RFC-001]
---

# STR-013: Implement Bounded-Concurrency Cocktail Photo Pipeline with libheif and Sharp Semaphore

## Goal

Implement the synchronous, bounded-concurrency Cocktail Photo validation, `libheif` HEIC/HEIF + JPEG/PNG/WebP decoding, metadata stripping, adaptive WebP derivative encoding, and private `MediaBlobStore` upload pipeline (`processAndUploadCocktailPhoto` and `rollbackUploadedPhotoKeys`) invoked in-process by `CMP-002` (`CTR-004`) strictly outside any PostgreSQL transaction.

## Scope

**In Scope:**

- Streaming `<= 10 MB` (`10,485,760` bytes) input size enforcement before full buffering (`413 PAYLOAD_TOO_LARGE`).
- Magic-byte inspection and full decoder verification for JPEG, PNG (excluding APNG), still WebP (excluding animated WebP), and HEIC/HEIF (`415 UNSUPPORTED_MEDIA_TYPE` on disallowed formats; `422 VALIDATION_ERROR` on corrupt streams).
- Pre-decode header decompression-bomb checks (`width > 0`, `height > 0`, max edge `<= 10,000 px`, total pixels `<= 40,000,000` / `40 MP`).
- Shared per-process FIFO **`max 2` concurrent `sharp` transform semaphore** (`src/modules/media/semaphore.ts`, also used by `STR-014`) queuing up to `3,000 ms`; on timeout the photo pipeline throws `503 SERVICE_UNAVAILABLE` with `Retry-After: 5`.
- EXIF `Orientation` auto-rotation, sRGB color-space conversion, 100% EXIF/GPS/IPTC/XMP/thumbnail stripping, and aspect-preserving (`fit: inside`, `withoutEnlargement: true`) adaptive WebP derivative encoding (`thumb <= 150 KB`, `detail <= 300 KB`, `display <= 600 KB`).
- Uploading all 3 WebP derivatives to `cocktails/{cocktailId}/{photoId}/{variant}.webp` via `MediaBlobStore.put`, immediate best-effort partial-upload rollback on failure, and exported `rollbackUploadedPhotoKeys(objectKeys)` for `CMP-002` DB-commit failure cleanup.
- Re-exporting `STR-002`'s `assertLibheifAvailable()` diagnostic probe from `src/instrumentation.ts` (zero duplicate probe definitions).

**Out of Scope:**

- HTTP multipart route parsing, authentication, `10 uploads/min` rate limiting, `20`-photo gallery cap, `cocktails FOR UPDATE` locking, `CocktailPhoto` row persistence, and Hero Photo promotion (owned by `CMP-002` / `CTR-004` in `EPC-004`).
- `MediaBlobStore` R2 and LocalFs adapter implementation (owned by `STR-004` in `EPC-001`).
- Google reviewer avatar ingestion (`STR-014`) and `media_deletion_outbox` draining (`STR-015`).

## Story Dependencies

`STR-001` (`sharp`/`libheif` runtime, test runners), `STR-002` (`assertLibheifAvailable`), `STR-003` (`src/lib/http/errors.ts`), `STR-004` (`MediaBlobStore`). `STR-014` depends on this story for `semaphore.ts`.

## Target Files / Modules

- `home-bar-app:src/modules/media/photo-pipeline.ts` — Exports `processAndUploadCocktailPhoto`, `rollbackUploadedPhotoKeys`, `buildCocktailPhotoKeys`, `CocktailPhotoVariantMeta`, and `CocktailPhotoVariants` (importing/re-exporting `assertLibheifAvailable` from `@/instrumentation`).
- `home-bar-app:src/modules/media/semaphore.ts` — Exports `MAX_CONCURRENT_TRANSFORMS`, `QUEUE_TIMEOUT_MS`, `withSharpSlot`, and `getActiveSharpSlotCount` (the one `sharp` semaphore shared with `STR-014`).

## Implementation Details

1. **Exported TypeScript Contract (`CTR-007`):**
   ```ts
   export interface CocktailPhotoVariantMeta {
     url: string;           // "/api/v1/media/cocktails/{photoId}/{variant}"
     width: number;         // > 0
     height: number;        // > 0
     byteSize: number;      // > 0
     mimeType: "image/webp";
   }

   export interface CocktailPhotoVariants {
     thumb: CocktailPhotoVariantMeta;
     detail: CocktailPhotoVariantMeta;
     display: CocktailPhotoVariantMeta;
   }

   export function buildCocktailPhotoKeys(
     cocktailId: string,
     photoId: string,
   ): { thumb: string; detail: string; display: string };

   export async function processAndUploadCocktailPhoto(
     cocktailId: string,
     photoId: string,
     fileStream: Readable,
     opts?: { blobStore?: MediaBlobStore },
   ): Promise<{ variants: CocktailPhotoVariants }>;

   export async function rollbackUploadedPhotoKeys(
     objectKeys: string[],
     opts?: { blobStore?: MediaBlobStore },
   ): Promise<void>;

   // Re-exported from "@/instrumentation" (STR-002) — do not duplicate the probe.
   export { assertLibheifAvailable } from "@/instrumentation";
   ```
   - `buildCocktailPhotoKeys` returns immutable object keys:
     - `thumb`: `cocktails/${cocktailId}/${photoId}/thumb.webp`
     - `detail`: `cocktails/${cocktailId}/${photoId}/detail.webp`
     - `display`: `cocktails/${cocktailId}/${photoId}/display.webp`
   - Never persist or write the raw uploaded camera file to disk or `MediaBlobStore` (derivatives-only storage at rest per `ADR-003` §1).

2. **Streaming `10 MB` Hard Cap (`NFR-002`, `ADR-003`):**
   - Consume `fileStream` chunk by chunk while maintaining a running `totalBytes` counter.
   - If `totalBytes > 10_485_760` (`10 MB`), immediately call `fileStream.destroy()` to stop reading from the socket and throw `PayloadTooLargeError` (`413 PAYLOAD_TOO_LARGE`, `retryable: false`, `details: { maxBytes: 10485760 }`).
   - If `totalBytes === 0`, throw `ValidationError` (`422 VALIDATION_ERROR`, `retryable: false`, `details: { fields: [{ field: "file", code: "empty_file", message: "Uploaded file is empty" }] }`).

3. **Magic-Byte Inspection (Zero Reliance on Filename or `Content-Type`):**
   - Inspect the buffered header bytes before touching `sharp`:
     - **JPEG:** `buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff`.
     - **PNG (still only):** `buf.length >= 8` matching `89 50 4E 47 0D 0A 1A 0A`. Walk PNG chunk headers from byte 8 until `IDAT` or `IEND`; if an `acTL` (`61 63 54 4C`) chunk is found, reject as animated PNG (`415 UNSUPPORTED_MEDIA_TYPE`).
     - **WebP (still only):** `buf.length >= 12` matching `RIFF` (`52 49 46 46`) at `0..4` and `WEBP` (`57 45 42 50`) at `8..12`. If chunk at offset 12 is `VP8X` and animation flag bit `(buf[20] & 0x02) !== 0`, or an `ANIM` chunk is present, reject as animated WebP (`415 UNSUPPORTED_MEDIA_TYPE`).
     - **HEIC / HEIF:** `buf.length >= 16` with `ftyp` (`66 74 79 70`) at bytes `4..8`. Read 32-bit big-endian `boxSize = buf.readUInt32BE(0)` (clamped to `Math.min(boxSize, buf.length)`). Collect the major brand (`bytes 8..12`) and compatible brands (`bytes 16..boxSize` in 4-byte strides). **First**, if any brand is `avif` or `avis`, throw `UnsupportedMediaTypeError` (`415 UNSUPPORTED_MEDIA_TYPE`): AVIF files commonly list `mif1` as a compatible brand and AVIF is not an accepted format (`ADR-003` §2.2, `CTR-007`). **Only then** accept if any brand is in `Set(["heic", "heix", "mif1", "msf1", "hevc"])`.
     - **All other signatures** (SVG/XML `<svg`/`<?xml`, GIF `GIF87a`/`GIF89a`, PDF `%PDF-`, TIFF `II*\0`/`MM\0*`, BMP `BM`, arbitrary binaries) throw `UnsupportedMediaTypeError` (`415 UNSUPPORTED_MEDIA_TYPE`, `retryable: false`, `details: { allowedFormats: ["jpeg", "png", "webp", "heic", "heif"] }`).

4. **Shared Per-Process Bounded `sharp` Concurrency Semaphore (`src/modules/media/semaphore.ts`, `ADR-001`, `ADR-003` §2.3):**
   - `semaphore.ts` implements one module-scoped FIFO semaphore with `MAX_CONCURRENT_TRANSFORMS = 2` and `QUEUE_TIMEOUT_MS = 3000`, exposing `withSharpSlot<T>(fn: () => Promise<T>): Promise<T>` and `getActiveSharpSlotCount(): number`. The photo pipeline and `STR-014` avatar ingestion both run `sharp` work through it, so the limit of two holds across the whole server instance.
   - When `activeCount < 2`, increment `activeCount` and proceed immediately.
   - When `activeCount === 2`, enqueue a pending promise with a `3,000 ms` `setTimeout`. If the timer fires before a slot frees, remove the waiter from the queue and throw `ServiceUnavailableError` (`503 SERVICE_UNAVAILABLE`, `retryable: true`, `headers: { "Retry-After": "5" }`, `details: { reason: "image_pipeline_busy", retryAfterSeconds: 5 }`) so `CTR-004` returns HTTP `503` with header `Retry-After: 5`.
   - Always release the semaphore slot in a `finally` block immediately after the three `sharp` encodes finish (before R2 network uploads so R2 latency does not hold CPU/RAM transform slots) and dispatch the next queued waiter if present.

5. **Header Dimension & Decompression-Bomb Guard + Full Decode Integrity:**
   - Construct `sharp(inputBuffer, { limitInputPixels: 40_000_000, failOn: "error" })` and read `.metadata()`.
   - Reject multi-frame/animated files (`(meta.pages ?? 1) > 1`) with `UnsupportedMediaTypeError` (`415 UNSUPPORTED_MEDIA_TYPE`).
   - Verify `typeof meta.width === "number" && typeof meta.height === "number" && meta.width > 0 && meta.height > 0`.
   - Reject images where `meta.width > 10_000 || meta.height > 10_000 || meta.width * meta.height > 40_000_000` with `ValidationError` (`422 VALIDATION_ERROR`, `retryable: false`, `details: { fields: [{ field: "file", code: "image_dimensions_exceeded", message: "Image exceeds 10,000 px edge or 40 MP pixel limit" }] }`).
   - Catch any corrupt/truncated decode error from `metadata()` or `.toBuffer()` and map it to `ValidationError` (`422 VALIDATION_ERROR`, `retryable: false`, `details: { fields: [{ field: "file", code: "corrupt_image", message: "Corrupt or unreadable image stream" }] }`).

6. **Normalization, Metadata Stripping & Adaptive WebP Encoding (`ADR-003` §2.4–§2.5):**
   - Normalize pixels via `.rotate()` (applies EXIF `Orientation` upright rotation before stripping) followed by `.toColorspace("srgb")` (converts Apple Display P3 and other profiles to standard sRGB).
   - **Do not** call `.keepMetadata()`, `.withMetadata()`, `.keepExif()`, or `.keepIccProfile()`, guaranteeing 100% of EXIF, GPS, IPTC, XMP, camera metadata, and embedded thumbnails are stripped.
   - Encode the 3 derivatives sequentially within the semaphore slot using `fit: "inside"` and `withoutEnlargement: true` (never upscaling smaller originals), applying adaptive WebP quality step-down when encoded bytes exceed the target cap:
     - **`thumb`:** max `640 × 640`; target `<= 153,600` bytes (`150 KB`); quality ladder `[78, 74, 70, 65]`.
     - **`detail`:** max `1200 × 1200`; target `<= 307,200` bytes (`300 KB`); quality ladder `[82, 78, 75, 72]`.
     - **`display`:** max `2048 × 2048`; target `<= 614,400` bytes (`600 KB`); quality ladder `[82, 78, 74, 70]`.
   - For each variant, stop at the first quality step whose `info.size <= targetBytes` (or retain the floor step output if still above target on pathological synthetic noise). Record exact post-rotation `{ width: info.width, height: info.height, byteSize: info.size, mimeType: "image/webp" }`.

7. **Private `MediaBlobStore` Upload & Partial-Upload Rollback:**
   - Upload all 3 buffers via `blobStore.put({ key, body: buffer, contentType: "image/webp" })` (the `STR-004` `MediaBlobStore.put` object signature), tracking `uploadedKeys: string[]` as each succeeds.
   - If any `put` fails or times out, immediately call `await rollbackUploadedPhotoKeys(uploadedKeys, { blobStore })` and throw `ServiceUnavailableError` (`503 SERVICE_UNAVAILABLE`, `retryable: true`).
   - `rollbackUploadedPhotoKeys(objectKeys)` executes `Promise.allSettled(objectKeys.map((key) => blobStore.delete(key)))`, logging any failed delete with the object key without re-throwing (so `CMP-002` can safely call it in its DB-commit catch block while the `24-hour` orphan sweeper in `STR-015` acts as defense-in-depth).
   - Return `{ variants: { thumb, detail, display } }` with relative gated URLs `/api/v1/media/cocktails/${photoId}/${variant}`.

8. **HEIC Runtime Capability Probe (`assertLibheifAvailable`):**
   - Import and re-export `assertLibheifAvailable` from `src/instrumentation.ts` (`STR-002`) rather than maintaining a second probe implementation, so startup checks and media tests share one canonical `libheif` check.

## Acceptance Criteria

- [ ] Any `ftyp` file carrying an `avif` or `avis` major or compatible brand (including one that also lists `mif1`) is rejected with `415 UNSUPPORTED_MEDIA_TYPE` before the HEIC/HEIF brand check, with zero writes.
- [ ] Valid JPEG, PNG, still WebP, and HEIC/HEIF (`heic`/`mif1`) inputs produce 3 stripped sRGB WebP derivatives uploaded to `cocktails/{cocktailId}/{photoId}/{thumb,detail,display}.webp` and return exact `{ variants }` metadata with relative gated URLs.
- [ ] Uploads exceeding `10,485,760` bytes abort the stream early and throw `413 PAYLOAD_TOO_LARGE` (`retryable: false`).
- [ ] SVG, GIF, animated WebP, APNG, PDF, TIFF, BMP, and spoofed-extension binaries throw `415 UNSUPPORTED_MEDIA_TYPE` (`retryable: false`) without writing to `MediaBlobStore`.
- [ ] Corrupt image streams, zero-dimension images, `> 10,000 px` edges, and `> 40 MP` decompression bombs throw `422 VALIDATION_ERROR` (`retryable: false`) without OOM or `MediaBlobStore` writes.
- [ ] EXIF `Orientation=6` photos rotate upright with swapped output width/height, Display P3 photos convert to sRGB, and 100% of EXIF/GPS/IPTC/XMP tags are absent from all 3 stored WebP files.
- [ ] Adaptive WebP quality step-down produces derivatives meeting `thumb <= 150 KB`, `detail <= 300 KB`, and `display <= 600 KB` on representative photography without upscaling smaller originals.
- [ ] Concurrent invocations beyond `2` queue up to `3,000 ms` and reject with `503 SERVICE_UNAVAILABLE` (`retryAfterSeconds: 5`, `retryable: true`) when saturated, releasing slots cleanly on both success and failure.
- [ ] Partial `MediaBlobStore.put` failure rolls back all keys uploaded during that attempt and throws `503 SERVICE_UNAVAILABLE` (`retryable: true`); `rollbackUploadedPhotoKeys` deletes all provided keys best-effort without throwing.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Stream exceeds `10,485,760` bytes mid-transfer | Destroy `fileStream` immediately; throw `413 PAYLOAD_TOO_LARGE` (`retryable: false`). |
| Valid `.jpg` filename with `%PDF-` or `<svg` leading bytes | Magic-byte check rejects before decode; throw `415 UNSUPPORTED_MEDIA_TYPE` (`retryable: false`). |
| Animated WebP (`VP8X` animation bit or `pages > 1`) or APNG (`acTL` chunk) | Reject with `415 UNSUPPORTED_MEDIA_TYPE` (`retryable: false`). |
| Truncated JPEG or corrupted HEIC stream | Reject with `422 VALIDATION_ERROR` (`retryable: false`); semaphore slot released in `finally`. |
| Decompression bomb (`10,001 × 100` or `6500 × 6500` = `42.25 MP`) | Header check rejects before full decode; throw `422 VALIDATION_ERROR` (`retryable: false`). |
| Small source photo (`400 × 300`) | `withoutEnlargement: true` preserves `400 × 300` across `thumb`, `detail`, and `display` (zero upscaling). |
| Wave 0A PR #79 media hardening *(routed `COR-N2`)* | `semaphore.ts` supports FIFO-fair exclusive dual-slot (`slots: 2`) acquisition for `> 12 MP` progressive/interlaced inputs (`#22`); `jpeg-scans.ts` rejects `> 100`-scan JPEGs before slot acquisition (`422 excessive_jpeg_scans`); `sharp` pipelines enforce a `15s` `.timeout()` mapping to `503 SERVICE_UNAVAILABLE` (`Retry-After: 5`, `reason: "image_processing_timeout"`, `#23`). |
| 3rd concurrent upload while 2 `sharp` jobs run `> 3s` | 3rd caller times out at `3,000 ms` and receives `503 SERVICE_UNAVAILABLE` (`Retry-After: 5`, `retryable: true`). |
| `thumb` and `detail` upload succeed, `display` R2 `put` fails | Best-effort `delete` removes `thumb.webp` and `detail.webp`; throw `503 SERVICE_UNAVAILABLE` (`retryable: true`). |
| R2 endpoint hangs across multiple sequential `put` retries *(routed from `STR-004` review `RES-N1`)* | Because `R2MediaBlobStore` timeouts apply per SDK attempt (~45s across 3 attempts), enforce an overall upload timeout budget across the 3 derivative `put` calls so a stalled R2 endpoint cannot hold requests for `~135s`. |

## Verification

- Verified by `VER-003` (`home-bar-app:tests/media/photo-pipeline.test.ts` for JPEG/PNG/WebP and Cases `T2`–`T8`, executed on the host via `npm run test -- tests/media/photo-pipeline.test.ts`, plus `home-bar-app:tests/media/heic-decode.test.ts` for the HEIC portion of `T1`, executed inside the `builder` container in `VER-003` Step 5).
