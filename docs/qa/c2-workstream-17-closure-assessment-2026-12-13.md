# Workstream 17 closure assessment

PR #256 remains a Batch 5 candidate. OA4 closure, OA5 controlled lifecycle acceptance and Batch 6 activation are separate gates. No hosted migration or client release is implied.

## Scope and decision

Keep Workstream 17 open. The [baseline database job](https://github.com/olayemigod/OrderDesk-/actions/runs/49077983181/job/150966300698) on 1b6b2a0 produced 188 routine rows and 11 trigger rows in the nested authority census. Of these, 94 routines referenced the legacy subscription check directly. The census includes reads, overloads and recovery. Name matching alone cannot establish reachability or prove a bypass.

| Area | Evidence in this change | Remaining verification |
| --- | --- | --- |
| Shared management | Product activation, unit deletion and payment assignment join the shared prerequisite. Barcode creation delegates to product save. | Verify merchant-facing settings with one entitled Branch and with none. |
| New orders | Manual orders use the selected or resolved default Branch. POS drafts use the explicit Branch, edits use the locked order. Existing request fingerprints still govern retries. | Exercise Mobile offline queue, sign-out and Branch switching against isolated Test. |
| Money | First checkout, payment allocation and new shift opening use the Branch candidate. Void retries require current access. Existing documented or paid drafts cannot be voided. | Exercise provider evidence and outstanding collections across expiry. Compare purchase, cash movement and Business expense paths against independently expired Branches. |
| Access display | Merchant Web and Mobile validate actor scope and deduct elapsed request time. The server remains authoritative. | Verify refresh, resume, delayed responses, recovery links and exact expiry on a browser and supported devices. |
| Legacy dependencies | Existing compatibility guards remain enabled. | Before Batch 6, review the five subscription triggers on orders, order items, catalog items, aliases and notification settings. Reconcile the direct-write census and installed Build 49 profile path. |

## Reproduction

Use the Database CI disposable replay and its nested authority and direct-write census outputs. Inspect the Branch entitlement resolver and POS void regression suites. Run Merchant Web preflight and the Mobile offline access tests. Candidate switches and simulated clocks belong only in rolled-back test transactions. Do not set them on a hosted tenant. Record exact candidate SHA and workflow evidence separately from browser and device acceptance.
