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

## D4 — historical/recovery authority disposition and decision gate

Verified baseline `fd03f22f6fe0b1b8f1b7fd0ed3b68ae391804a96`: all seven CI workflows passed, Database CI 48808545754 passed 215 files / 3,375 assertions including all eight direct-write acceptance assertions. Direct-write acceptance is closed for this candidate. The following source dispositions preserve current runtime, not approval to expand paid or unpaid access.

| Exact routine family | Current source evidence | Target disposition proposed for approval |
|---|---|---|
| close_sellertray_cash_shift(uuid,uuid,numeric,text,uuid) | 20261009201000: Business write gate, persisted shift lock, operational Branch, can_close_shift, declared cash and variance, matching retry | Controlled wind-down of an already open shift, not permission to open one; allow only explicitly authorized existing-shift closure if commercial access expires, retain actor/Branch/capability and immutable totals |
| review_sellertray_cash_shift(uuid,uuid,text,text,uuid) | 20261013143000: locked tenant shift, operational Branch, can_review_shift, closed-to-reviewed, exact decision/note replay, no Business write gate | Preserve reconciliation lane, do not introduce new-sale gate; inactive Branch review scope requires explicit decision |
| correct_sellertray_shift_cash_movement(uuid,uuid,uuid,text,text,text,text,numeric,text,text,text,uuid) and category UUID overload | 20261016050000: new corrections require open shift, Business gate, operational Branch, can_correct_cash_movement; fingerprint includes original actor; matching replay returns expected cash before current checks. 20261022213000/category live convergence wraps category resolution | Retain new operational correction gate and append-only supersession; distinguish acknowledgement from new mutation; recheck current historical read scope before returning replay financial details |
| cancel_sellertray_stock_count(uuid,uuid,text,uuid) | 20261009195800: tenant-locked count, applied count denied, current operational Branch/capability checked before cancelled replay; submitted/cancelled reviewed count requires can_apply_stock_count otherwise can_count_stock; no Business gate | Preserve cancellation of unposted count as wind-down, not stock posting; verify current scope on replay and never reverse an applied count through cancellation |
| record_sellertray_supplier_payment / reverse_sellertray_supplier_payment | 20261015093000: authenticated Owner/Manager, Business compatibility, persisted PO/payment, append-only evidence/reversal, no active Branch requirement | Business-level historical financial evidence lane; retain existing management authority and immutable facts; decide whether recording real prior obligations remains available during expiry |
| record_sellertray_inventory_cost_basis / record_sellertray_inventory_cost_basis_for_actor | 20261104234000: persisted movement and historical Branch read, can_adjust_stock and can_manage_purchasing, Business gate, immutable supersession; no quantity rewrite | Historical valuation correction, not operational stock adjustment; retain stronger capabilities and scope, define commercial recovery eligibility separately |
| cancel_sellertray_purchase_order | Existing management role/Business gate and payment cancellation trigger; unposted cancellation does not post stock | Permit only governed cancellation of unresolved/unreceived purchase where existing safeguards allow; no cancellation with unreversed payment or received stock |

These are bounded source reviews, not proof of final effective definitions for every overload. No new policy is activated. Replay checks before current Branch scope are defense-in-depth candidates, not demonstrated unauthorized external access; service RPC actor comes from authenticated user in cash-shift Edge. Preserve exact identity/fingerprint and add revoked-actor/Branch denial checks before final acceptance. Existing source tests and CI do not establish those cases.

**Decision required for Batch 6:** approve separation of (a) new operational mutations requiring effective Branch commercial access, (b) Business configuration requiring an explicitly defined Business management entitlement, and (c) tightly scoped wind-down/reconciliation for existing transactions after expiry, without allowing new sales, new stock posting or new shifts. Specifically decide whether historical supplier payment/cost evidence, closed-shift review at an inactive Branch and unposted cancellation are permitted after expiry. Verified provider evidence must remain durable and routed to recovery, not fabricated or erased. Do not interpret general Continue as approval of new entitlement policy. Complimentary Access remains separate.

No migration, hosted write, deployment or new build in this checkpoint. Continue existing approved isolated acceptance preparation in parallel; permanent hosted retirement/replay and runtime activation remain separate authorization gates.

## D4 current-policy regression checkpoint

Correct earlier stock count source disposition: 20261009195800 superseded 20261009195600 and moved operational Branch and capability checks before the cancelled replay. The existing sellertray_stock_count_retry_hardening suite already verifies denied replay after capability revocation. Do not duplicate or remove that safeguard. Closed-shift replay returns persisted totals; review requires exact decision/note. Extend existing rollback-only lifecycle and count suites by six assertions: current suspended shift closure denied and state unchanged, matching suspended review replay and immutable totals, matching authorised suspended cancellation replay and unchanged cancellation evidence. Existing positive review/cancellation tests now exercise suspension; restore active before teardown and capability-revocation fixture. This pins current behavior pending explicit wind-down policy approval, not a policy implementation. No migration or production change. Latest observed pre-edit head `f8159cef84e3197c8e1d6b415588bd05e07cb61b`: six workflows passed, native in progress at inspection; prior exact-head `fd03f22f6fe0b1b8f1b7fd0ed3b68ae391804a96` all seven green (3,375 assertions). Fresh CI required.

## Owner approval — 11 December 2026

Policies A–D explicitly approved for candidate implementation; detailed governing contract in section 21 of repository skill. Earlier pending policy language above is historical, not an outstanding approval. No live grants, hosted reconstruction, runtime activation or deployment authorized. Policy B candidate summary commercial prerequisite implemented using existing entitled count, excludes retired Businesses, no runtime grant; three tests. Policy A recovery-specific command convergence and security suspension boundary, Policy C canonical term provenance/constraints/commands and Policy D coordinated transition acceptance remain implementation tasks. Build49 source verified incompatible with standalone ACL revocation. No changes to published Build49. Parallel bank partnership skill changes must be preserved when branches converge.

## Approved Policy A — cash correction acknowledgement boundary

Verified exact head `f299c05644a5266926eb5b9c2017e812318df4bb`: all eight workflows green, Database CI 48812982646 passed 215 files / 3,384 assertions. Business management commercial candidate and previous lifecycle tests are verified. New candidate migration guards the existing correction replay in both text and category UUID overloads before returning financial facts (including expense-category conflict handling). Require current historical Branch scope, can_correct_cash_movement, and nonretired Business; matching authorized immutable acknowledgement remains available during commercial suspension. Existing new correction gates, ledger quantities, original actor fingerprint and no-runtime-cutover boundary unchanged. Six new tests use the same Staff actor, suspension, capability revocation, Branch revocation, restored authorization and unchanged correction count. No wider wind-down authority activated. Security-related suspension distinction and controlled close/review/financial recovery commands remain separate implementation tasks; no hosted writes or actual grants. CLI unavailable; migration authored in repository for disposable CI verification.

Complimentary implementation inspection: canonical sellertray_branch_subscriptions currently accepts only commercial_order and legacy_compatibility provenance. Reuse immutable term identity/events and existing Branch lock/overlap trigger; do not label complimentary as legacy or fabricate settlement. Dedicated non-paid provenance, explicit administrative AAL2/capability workflow, duration/expiry constraints, prerequisite/pending-purchase checks and revenue exclusion remain to be implemented together; no grant endpoint added in this batch.
