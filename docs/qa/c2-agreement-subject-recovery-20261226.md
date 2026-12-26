# C2 Agreement Package subject recovery — 26 December 2026

## Scope and sequence

C2 Batch 4 / C2-7 foundation follow-on to PR #260 (qualified parent `78d7920e7c42ad616f73c2a39642259e68149cc7`). Hosted Test `iukgsukdoowvnhlfmpml` remains on 569 entries, most recent `20261223090000`, with zero active cron jobs (read-only catalog census). The qualified parent migration and deployed Master Agreements v10 are not changed. No hosted migration or deployment is authorized by this source candidate.

The current order-only Admin path cannot safely choose between multiple exception subjects. If a network response fails after an unresolved recovery commits, repeating that order-only command can consume another attempt. The new service-only subject RPC selects the exact persisted processing-row ID under Business scope, requires both Agreement read/recover capabilities, an authenticated AAL2 Admin transport and a bounded reason, serializes by command and canonical order, rejects cancelled/retired/newly resolved subjects and stores one immutable command receipt and one attributed audit event. Exact replay returns the stored outcome even when the original attempt remains retryable. A mismatch in actor, Business, processing ID or reason fails closed. The original compatibility RPC is not removed while deployed v10 still depends on it. Order Form and Master version selection remain in the existing managed orchestration.

Admin Agreements retains the approved publication/history workspace. The selected-Business recovery panel consumes only the server-derived capability and exception projection, labels the exact order/subject, requires a reason, and retains the same command in tab session storage until a matching result is returned. It never issues bespoke legal text, accepts a Master, confirms a purchase or records payment. The local retry reference is not authority and no offline mutation is queued. The separately scoped Platform Support read-only persona cannot recover. The legacy read projection is augmented with governed order reference and installment/Branch context.

## Read-only dependency audit and deferred producer gate

The hosted catalog confirms no automatic producer is installed for Agreement Package processing. The current C2 order creator writes header, lines, installment contracts, Branch subjects and audit before returning; legacy initial-purchase merchant/Admin paths construct a separate governed installment obligation. The replacement command intentionally rejects an unready legal package atomically, and the discount trigger reissues immutable forms through its own existing authority. Do not replay the historical producer triggers or make a deferred retry substitute for an atomic replacement/legal gate. The Merchant commercial-billing center already consumes processing state but currently selects the latest order form by order and treats absent processing/form as legacy, so subject-safe processing projection and readiness must be reconciled before automatic production is activated. The producer/worker and its complete current-path billing/acceptance integration are the next bounded workstream, not claimed as complete here.

## Qualification

Local exact-source Admin agreement contract tests 15/15 passed; Master Agreements TypeScript strip-only syntax passed. Added rollback-only pgTAP assertions for service-only command/receipt access, scope, read-only Support denial, pinned evidence, immutable command mismatch, resolved and unresolved exact replay, attempts/audit count, and no fabricated acceptance/entitlement. The unresolved test injects a synthetic package insert failure in a subtransaction and rolls back all test evidence. Full Database CI and Admin Web CI are required on the exact candidate; local hosted DDL and pgTAP were not executed. Browser visual acceptance of the PR149/158 baseline remains unverified; no preview or device build requested. OA4/OA5 acceptance remains outstanding; legacy Business/trial runtime is still Production authority. No provider, scheduler, test identity, role grant, historical archive, Production, Tandar or Build 49 change.

## Cross-surface

- Shared Core: exact-subject command/mutation/replay and audit authority, immutable legal evidence.
- Admin Web: verified scoped recovery UI candidate; AAL2, reason, server checks and bounded projection.
- Merchant Web: downstream existing processing state is not altered by this manual-command contract; no new signing or commercial authority. Automatic producer/subject read-convergence remains a separate required gate.
- Mobile: unchanged; no new offline signing or direct client command.
- WhatsApp: unchanged, no notification or message side effect.
- AI: unchanged, no delegated legal acceptance.
- Reporting/audit: one immutable recovery receipt + existing Platform Admin audit attribution; no changes to financial or entitlement reports.
- Offline/sync: no offline execution; duplicate-safe authenticated request replay only.
