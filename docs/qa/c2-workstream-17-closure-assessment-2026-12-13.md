# Workstream 17 closure assessment

PR #256 remains a Batch 5 candidate. OA4 closure, OA5 controlled lifecycle acceptance and Batch 6 activation are separate gates. No hosted migration or client release is implied.

## Scope and decision

Keep Workstream 17 open. The [baseline database job](https://github.com/olayemigod/OrderDesk-/actions/runs/49077983181/job/150966300698) on 1b6b2a0 produced 188 routine rows and 11 trigger rows in the nested authority census. Of these, 94 routines referenced the legacy subscription check directly. The census includes reads, overloads and recovery. Name matching alone cannot establish reachability or prove a bypass.

| Area | Evidence in this change | Remaining verification |
| --- | --- | --- |
| Shared management | Product activation, unit deletion and payment assignment join the shared prerequisite. Barcode creation delegates to product save. | The resolver suite exercises authenticated profile and notification writes immediately before and at the last eligible Branch deadline. Verify the corresponding client screens and persisted values in isolation. |
| New orders | Manual orders use the selected or resolved default Branch. POS drafts use the explicit Branch, edits use the locked order. Existing request fingerprints still govern retries. | Exercise Mobile offline queue, sign-out and Branch switching against isolated Test. |
| Money | First checkout, payment allocation and new shift opening use the Branch candidate. Void retries require current access. Existing documented or paid drafts cannot be voided. | Exercise provider evidence and outstanding collections across expiry. Compare purchase, cash movement and Business expense paths against independently expired Branches. |
| Access display | Merchant Web and Mobile validate actor scope and deduct elapsed request time. The server remains authoritative. | Verify refresh, resume, delayed responses, recovery links and exact expiry on a browser and supported devices. |
| Legacy dependencies | Existing compatibility guards remain enabled. | Before Batch 6, review the five subscription triggers on orders, order items, catalog items, aliases and notification settings. Reconcile the direct-write census and installed Build 49 profile path. |

## Reproduction

Use the Database CI disposable replay and its nested authority and direct-write census outputs. Inspect the Branch entitlement resolver and POS void regression suites. Run Merchant Web preflight and the Mobile offline access tests. Candidate switches and simulated clocks belong only in rolled-back test transactions. Do not set them on a hosted tenant. Record exact candidate SHA and workflow evidence separately from browser and device acceptance.

## 13 December follow-up on direct and deferred writes

Keep the candidate separate from hosted acceptance. The original census predates these changes. Use the final migrated catalog for review.

| Entry point | Source check | Regression evidence |
| --- | --- | --- |
| Pending invitation | Check the locked invitation, recipient, current sender authority and Business eligibility before membership insertion. An accepted retry leaves removal intact. Cancellation requires present membership. | c2_branch_entitlement_resolver |
| Shared customer identity | Preserve lookup, inbound sender resolution and the original name when restricted. Guard new walk-in, phone-less and numbered POS customers. | sellertray_customer_phone_identity_convergence |
| Notification preferences | Retain column privileges, RLS and compatibility trigger. Check the stored Business on update. New Business defaults, message delivery and read receipts use separate paths. | c2_direct_write_boundary_acceptance and c2_branch_entitlement_resolver |
| Existing money and stock | Use the stored Branch and earlier applicable cutoff for supplier payments and verified receivables. Preserve original provider reference, closed-shift access checks and append-only cost evidence. | sellertray_branch_customer_payment_convergence, supplier payment and historical recovery suites |

The private expiry dispatcher batches at most 100 due terms per invocation. It delegates each Business quota to the existing event worker. No cron entry is installed. Verify competing workers, multiple Businesses, backlog monitoring and retry after lock contention in isolation before scheduling. Expiry of access must never depend on job timing.

The grant and revoke workflow now has an authenticated Admin transport in commit 07432a5. Browser acceptance and independent review remain pending. The readiness action alone does not authorise changes. Keep AAL2 and scoped capabilities, use disposable identities and preserve the server-side command history. Reconcile the remaining compatibility triggers and client paths against the exact proposed cutover commit.
