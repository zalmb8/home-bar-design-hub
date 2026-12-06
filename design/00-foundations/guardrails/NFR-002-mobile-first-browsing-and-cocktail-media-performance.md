---
id: NFR-002
type: nfr
title: "Mobile-First Browsing and Cocktail Media Performance"
altitude: foundation
status: draft
owner: "@zalmb8"
updated: 2026-12-05
links:
  # verified_by: [VER-001]
  # informed_by: [SPK-001, RFC-001, ASM-001]
  # supersedes: NFR-000
---

# NFR-002: Mobile-First Browsing and Cocktail Media Performance

## Rule Statement
The Catalog Viewer and Review submission experience must be designed mobile-first so Bar Guests scanning a QR code over cellular or party Wi-Fi can browse Makeable Cocktails and submit a Review quickly without loading raw, unoptimized phone camera uploads. Uploaded Cocktail photos must be validated, bounded in size, and served in web-optimized dimensions and formats with appropriate caching.

## Scope
- Catalog Viewer (Makeable and All Cocktails views), Cocktail detail pages, and Review submission flows on mobile viewports.
- Cocktail image upload, processing/resizing, storage, and delivery pipeline.
- Promotion Mode Hero Photo delivery for large screens (HD/4K displays).

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Mobile viewport usability | Fully usable with no horizontal scrolling at `360px` width |
| Catalog initial page load (warm cache, 4G mobile) | `< 2.0s` Largest Contentful Paint (LCP) |
| Catalog card thumbnail payload | Optimized WebP/AVIF/JPEG variant (`<= 150 KB` target per card thumbnail) |
| Upload file size and type validation | Accept standard image MIME types (JPEG, PNG, WebP, HEIC/HEIF if converted); reject uploads above configured cap (default `10 MB` per photo) |
| Image HTTP caching | Immutable/content-addressed URLs with long-lived `Cache-Control` headers |

## Enforcement & Verification
- Responsive layout checks across mobile (`360px`–`430px`), tablet, and desktop/TV viewports.
- Automated tests verifying upload MIME/size rejection and thumbnail/display derivative generation (future `VER-XXX`).
- Lazy-loading for below-the-fold catalog images and galleries.

## Exceptions
- High-resolution display variants served to Promotion Mode screens may exceed the mobile thumbnail budget (target `<= 600 KB`) to remain sharp on large TVs.
