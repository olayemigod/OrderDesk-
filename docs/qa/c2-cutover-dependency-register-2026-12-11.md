# C2 cutover dependencies and isolated acceptance handoff — 11 December 2026

PR #256; verified baseline 996ad1d113e4325f37f9fc310572cf7686aa8c24. Seven workflows passed; Database CI 48806194387: 214 files / 3,367 assertions. Workstream 17 remains open until this bounded checklist is resolved. This is a source-only dependency register, not a runtime switch, deployment approval or exhaustive security certification.

## Mandatory release blocker: installed Build 49 profile compatibility

The Build49 source recorded in the C2 recovery design, `6cb3a5eb5ccd879827b6801075a5a0a0544e1571`, was inspected directly. Its apps/mobile/src/data/businessRepository.ts updateBusinessProfile calls .from('tenants').update(...).eq('id',businessId). The C2 candidate calls save_sellertray_business_profile. The candidate's 20261211190000 removes the direct update grants, so a Build49 client using that path would receive a permission error. This is a source-level compatibility finding, not an installed-device test. Do not independently deploy that migration to Production or pair an unchanged Build49 with it as a supported fully functional release. Resolve through a coordinated RPC-capable mobile release and verified supported-client transition, or separately reviewed backward-compatible server validation with equivalent role, commercial and input/logo controls. Do not simply restore the bypass. Existing Production and Tandar unchanged.

## Direct-write baseline

Six authenticated relation/operation grant records, zero anonymous, zero TRUNCATE. Eleven write policies and 75 trigger rows in the scoped relation census (the scope narrows when tenants loses its write grant; this does not mean seven triggers were deleted). All current direct-write lanes are accounted for below. The new regression enforces this exact relation/operation set and the six existing notification-settings update columns, with behavioral Owner/Staff/suspension tests. It does not prove all policy predicates or all other schemas are secure.

| Lane | Current authority | Cutover requirement |
|---|---|---|
| merchant_conversation_reads | Own user + historical Branch access | Preserve personal read markers |
| merchant_notification_reads | Own user + notification scope/audience/expiry | Preserve personal read markers |
| merchant_push_devices | Own user | Preserve personal registration; operational push dispatch separate |
| merchant_notifications | Column-only legacy read-state; scoped RLS | Preserve supported legacy read-state; do not grant notification content mutation |
| sellertray_feedback | Own submission fields + RLS; governed review | Preserve non-selling feedback; no client management fields or truncation |
| tenant_notification_settings | Owner/Manager + Business compatibility trigger | Preserve Mobile caller and current Business policy; define Business-scoped target before replacing trigger |
| tenants | No direct client update; profile RPC | Build49 transition blocker above |
| orders/order_items | Dormant write policies, no effective direct grant | Maintain command-only authority; do not restore direct grants |

## Bounded cutover dependency register

| ID | Lane and covered paths | Remaining acceptance requirement |
|---|---|---|
| D1 | Branch resolver and current/candidate predicates; read projections, AI, Admin and onboarding | Keep current and candidate separate until approved activation; test divergent Business/Branch states, feature/capability decisions, inactive Branch and retirement |
| D2 | Operational writes: POS/manual/WhatsApp order, item mutations, draft edits/delete/void, fulfillment, inventory opening/adjustment/count/transfer, purchasing save/place/receive, expense/receivable, shift opening/cash movement, human payment and returns | Exact per-overload disposition using current routine inventory; remove or replace redundant direct legacy gates only at authorized cutover; test cross-Branch denial and positive independent Branch operation |
| D3 | Business-wide configuration: catalogue/product/UOM, customers, suppliers, categories, tax, policy, profile/logo storage, team, Branch/device management, payment gateway and WhatsApp configuration | Decide Business-scoped management vs Branch-specific entitlement explicitly; do not invent a default Branch or blanket-write permission |
| D4 | Historical/read and recovery: closed shift review/close/correction, supplier payments/reversals, cost evidence, cancellation, historic orders/reports, immutable replay acknowledgement | Preserve historical read; resolve recovery write authorization separately; test expired/inactive Branch and actor/capability boundaries |
| D5 | Verified provider payment events, finalizers, checkout initialization, late callbacks, allocation and reconciliation; cash capture/refund/return effects | Separate new sale initiation from verified financial evidence; test late, duplicate, contradictory and concurrent events without duplicate ledger effects; no production provider traffic |
| D6 | Five legacy subscription triggers, dormant order policies and all table-mediated effects | Preserve current guards now; at approved cutover implement and verify exact Branch-attributed vs Business-scoped semantics; test trigger behavior with actual roles, no blanket removal |
| D7 | Offline draft/checkout identity, tax/cashier snapshot, queue replay, local receipt and printing | Preserve same-command acknowledgement vs mutation; exercise expiry, changed Branch, tax drift, revoked actor, duplicate replay and printer failure on candidate device |
| D8 | Installed-client compatibility and exact release artifacts | Resolve Build49 blocker; prove candidate app and web/admin compatibility and release rollback requirements before deployment |
| D9 | Isolated Test reconstruction and provider containment | Use existing Method B approved boundaries and evidence; fresh preflight, no active providers/schedulers, preserved Auth and archive; permanent retirement/replay not authorized |
| D10 | Complimentary access | Separate pending policy decision; no fake payment, unbounded grants or automatic access; not silently enabled |

The existing 180-object routine/trigger inventory remains provisional for exact per-overload dispositions; this register groups it by business outcome and does not declare all 180 paths closed. Scope freeze: no extra unrelated feature development; only fix proven defects in these lanes, verify exact-head CI, then proceed with authorized isolated acceptance. Do not conflate CI with device/provider acceptance.

## Sequenced acceptance

1. Verify direct-write boundary tests and resolve D2–D6 remaining exact disposition/behavioral blockers. Record D8 compatibility strategy before packaging.
2. Reuse existing Method B evidence rather than repeat the completed 461-file local rehearsal. The last documented hosted rollback verification remains unexecuted; fresh custody/preflight and operator-confirmed provider containment required. Permanent Test retirement/replay needs explicit approval and an updated pinned candidate package; no general push.
3. Isolated test merchant and independent Branch fixtures: paid/expired/suspended/read-only, permitted and denied users, onboarding/setup and commercial recovery; test Mobile, Merchant Web, Admin, WhatsApp, AI, offline and reporting together; compare ledger/stock/payment totals and retry counts.
4. OA5 controlled lifecycle acceptance and signed evidence; then separately request Batch 6 activation authority.
5. Post-activation Batch 7 lifecycle regression, release evidence and explicit Production approval.

No hosted changes, APK publication, complimentary access or runtime activation in this checkpoint.

## Acceptance checkpoint

Database CI 48807681945 at `28d970a77d11c27dd90ae3e246a70a1b5a35af88` rejected the suspended notification update with the correct 42501, but the test expected obsolete OrderDesk branding. Seven other focused assertions passed. Corrected test expectation only; fresh CI required. D2 catalogue/order operations retain persisted-order identity and management capability in the inspected source; split any eventual read vs mutation entitlement changes at the approved cutover. Build49 compatibility, Method B hosted rollback acceptance and remaining exact-path dispositions remain release blockers. Do not expand this gate into unrelated feature work.
