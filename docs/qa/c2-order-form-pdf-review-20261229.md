# SellerTray C2 Test Order Form PDF completeness — 29 December 2026

The protected Merchant Test preview rendered the first synthetic purchase Review PDF successfully after the NGN encoding repair. Hosted read-only evidence confirmed one immutable review artifact, one existing commercial order and zero Order Form confirmations or checkout/provider activity. The snapshot carries the annual NGN 10,000 subscription, NGN 5,000 Branch setup, net/tax components and 70/30 installment amounts NGN 10,500 and NGN 4,500. The earlier PDF renderer omitted those particulars even though the source snapshot retained them. The earlier PDF is incomplete evidence and must not be used for a new confirmation.

## Candidate scope

- Render the recorded billing cycle, net/tax/gross components, exact C1 installment schedule and C2 per-Branch settlement schedule, including a missing calendar date as not recorded rather than inventing one.
- Preserve the reviewed Master PDF bytes through page copying and retain the original Order Form legal wording, immutable snapshot and package fingerprint authority.
- Bundle unmodified SIL OFL 1.1 Noto Sans regular, bold and italic fonts, embed subsets using pinned fontkit, preserve supported diacritics and fail explicitly rather than silently replacing unsupported glyphs. Font binaries are encoded with deterministic gzip to avoid runtime network/static asset dependencies; license/provenance included.
- New review/executed artifact paths are revisioned. Cached legacy unconfirmed review PDFs cannot authorize confirmation. New confirmation binds a corrected review artifact ID and exact stored SHA-256 in the existing request evidence; SQL remains the authority for actor, package, form, Master and supersession. Existing confirmed documents/retries remain governed by historical evidence. Superseded reviews stay accessible as history; never overwrite or delete them.
- No migration, legal template, commercial facts, pricing, payment writer, runtime switch, Production configuration or Preview branch changes.

## Verification

Local Deno 2.1.4 using the exact pinned npm dependencies: eight native tests including source retention and NGN totals, both C1 and C2 review/executed PDF schedules, names with diacritics, missing/unsupported inputs and corrected artifact evidence. Independent Poppler extraction and visual review of synthetic order form pages corroborate presentation. Exact-head GitHub CI remains required.

The existing synthetic order must be recovered through the already-governed `issue_sellertray_commercial_order_form_admin` RPC, explicitly superseding the unconfirmed form using the same commercial order, obligation and approved template, preserving the original artifact and acceptance. Reissue only after separately approved Test-only service correction and scoped temporary issuance capability; verify original snapshot, order, obligation, ledger and historical artifact hashes, replacement snapshot equality, same Master version, zero confirmations, provider sends and active jobs. Revoke temporary capability. The old form must be rejected by existing SQL supersession guard. The owner must review the new PDF personally; do not fabricate confirmation or settlement. No authorization for Production, Tandar, Build 49, Android build, or C2 runtime cutover.
