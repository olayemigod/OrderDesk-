# C2-6 commercial purchase recovery — mutation boundary audit

Issue #255 / draft PR #256. Source-only work, based on 718d49abf8188f1ef72886c903017c9b5b0d5026. No cancellation, replacement, refund, entitlement grant or hosted operation is authorized by this document. Preserve the frozen Method B baseline, Tandar, existing commercial facts and Production Releases 1–4.

## Exact-head evidence

Database CI 46516015852, job 142191680282: PASS, 207 files / 3,109 assertions. Mobile CI 46516015840: PASS. Native CI 46516015849: FAIL at Gradle plugin resolution (org.gradle.toolchains.foojay-resolver-convention 1.0.0); NDK provisioning succeeded, Kotlin compilation not reached. Retry the identical failed workflow once, without changing versions or weakening the gate. New test additions in this commit require exact-head CI.

## Existing authorities and lock boundary

Reuse public.lock_sellertray_commercial_order(tenant,order), already consumed by governed discount authoring (20261102101000), legacy adjustment (20261102102000), Order Form replacement trigger (20261102103000) and entitlement reconfirmation wrapper (20261102104000). It is not sufficient to acquire this lock only inside a cancellation command. Validate the final reconstructed definitions and lock ordering for all paths before enabling a state transition.

| Entry point | Existing source evidence | Required mutation integration |
| --- | --- | --- |
| Initial purchase | 20261030090000 admin/merchant wrappers lock the tenants row before invoking shared core; legacy first-purchase guard is retained | Do not delete or bypass historical purchase eligibility. Replacement requires explicit lineage and a governed new-order path. Acquire tenant/order locks in a documented consistent order. |
| Checkout reservation / initialization | 20261023163000 reserve, begin, complete, and 20261021071000 ambiguity guard; 20261030210000 Order Form gate; order_form_checkout_gate.test.sql proves replay/reuse precedence | Revalidate order disposition under shared lock before new reservation or exposing an existing URL, even on replay. Preserve historical session identity; verify external state before treating any attempt as unpaid. |
| Provider confirmation | 20261023163000 confirm_sellertray_installment_payment_from_checkout; locks checkout row and validates immutable amount/currency/reference; supabase/functions/paystack-webhook/index.ts calls confirmation then reconciliation | Check final lock order, avoid order/session inversion. Delayed verified collection must retain original provider fact and enter reconciliation; never mark processed and discard money or apply it to a replacement automatically. |
| Direct payment / adjustment | 20261023160000 internal credit RPCs and immutable fact triggers; 20261102101000/102000 lock-based adjustments | Verify final direct-payment/confirmation guards and enforce shared disposition without preventing evidence recording for real received funds. |
| Legal / package | 20261030173500 agreement-package confirmation command advisory lock; 20261102005000 Order Form issue/orchestration advisory locks; 20261102103000 immutable replacement trigger | Serialize order-specific confirmations and issuance with recovery. Preserve historical signed and superseded evidence; Business-wide Master Agreement remains independent. |
| Setup | 20261024090000 OA3 scheduling, 20261024174609 OA4 readiness, commercial-agreements Edge action admin_mark_setup_ready | Block new commitments on cancelled order while preserving appointments, delivered equipment, installation and readiness history. Inspect final setup commands and worker paths before exposing action. |
| Entitlement | 20261102104000 reconciliation wrapper acquires commercial order lock; C2 Branch transition 20261102166000 acquires command/Branch locks | Revalidate disposition before any new entitlement event. Preserve existing earned access and do not make a recovery projection into a grant. |
| Reporting/read models | commercial-billing Edge center; OA5 onboarding/reporting migration 20261026103807 | Expose disposition and original/replacement relationship; retain historical gross, paid, adjusted and outstanding evidence without counting abandoned obligations as collectible revenue. |

## Required implementation boundary

1. Immutable tenant/order-scoped recovery event and explicit replacement lineage, with verified actor, reason, evidence, idempotency and exact retry/conflict semantics. Do not add a mutable status that competing paths ignore. Existing coarse Platform Admin is not sufficient alone: reuse verified Admin MFA/capability enforcement; resolve exact recovery action authority before exposure.
2. Reassess settlement and evidence under a shared serialization boundary. Review only; all paid, adjusted, legal, setup, entitlement or ambiguous provider cases fail closed for automatic unpaid cancellation. No provider history in the local DB is not a proof of external absence.
3. First implement guarded transition and all relevant write entry points together; use existing payment verification and audit machinery. Verified late collection must be preserved with its original identity and routed to a durable reconciliation outcome. A raised exception alone rolls back any evidence inserted in the same transaction.
4. Cancellation and replacement are not entitlement grants. No trial-date edit, synthetic payment, production data rewrite, complimentary grant or runtime cutover. Keep NLM/REV acceptance on valid governed access or approved isolated QA.
5. Prove both serial orderings (payment first / cancellation first), exact retry and changed-input retry, checkout initialization in flight, late confirmed collection, signed superseded forms, setup evidence, earned entitlement, tenant/Branch scope, authorization and historical reporting before exposing a merchant/admin action.

## Additional regression coverage

Reuse the existing C1B activation fixture and actual settlement/setup/entitlement RPCs. Three new rollback-only checks cover Master Agreement distinct from purchase consent, setup readiness before payment, and entitlement history after full settlement. These are source additions pending CI, not a hosted acceptance result.

This audit identifies the shared lock and major mutation surfaces; it is not an exhaustive final-definition or concurrent-execution proof. The next code slice must complete shared locking and disposition enforcement before enabling cancellation/replacement. Complimentary access remains a separate unapproved policy.

## Request evidence foundation

Exact prior head 843de61e4aaea6354cb3846871056263bae615bb: Database CI 46517081257 PASS (207 files, 3,112 assertions), Mobile CI 46517081230 PASS. Prior native retry was superseded/cancelled; current native check was still running at inspection. Add an internal Owner request command for cancel/replace review. Request storage is append-only, scoped by the existing tenant/order FK and global recovery command identity; exact replay returns the original assessment snapshot, not refreshed authorization. The current Owner is checked on every call, and direct client access is revoked. The existing commercial order lock is reused for new requests. This is **not** a disposition or a complete cancellation/replacement workflow; it cannot unlock runtime, change payable amounts, stop checkout, create another purchase or authorize entitlement. No Edge route, UI, Admin decision capability, hosted execution or complimentary access policy is introduced. Future transport must derive the Owner from verified identity and enforce the current Business scope. Any Admin decision needs a separately scoped capability, verified MFA and fresh assessment under the completed common lock boundary. Eight rollback-only assertions exercise permissions, scope, immutable history, exact/conflicting replay and unchanged runtime, including replay after actual synthetic settlement. New exact-head CI required.
