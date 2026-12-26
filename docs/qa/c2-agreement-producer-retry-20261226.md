# C2 Agreement Package producer and retry candidate — 26 December 2026

## Scope and sequence

Stacked on PR #261. New C1 initial purchases and complete C2 Branch purchases enqueue one exact Agreement Package processing subject in the same transaction as the purchase. An exact command replay returns before enqueueing. C2 uses the whole commercial order; C1 uses its installment obligation. The bounded service-only retry RPC locks the order before the processing subject, rechecks eligibility and calls the existing managed orchestration. It has no schedule, cron entry or provider call.

Merchant Billing now receives the order kind, exact processing status and obligation count from its authorized server read. It matches only the current form for the correct subject. A C2 purchase without a form stays in `preparing` even if processing state is unavailable. A multi-Branch C2 order does not offer the single-obligation payment card or display its partial settlement as an order-wide balance. Admin exact-subject recovery from PR #261 remains available for manual attention; the worker never retries those rows automatically.

## Qualification gates

- Database CI: forward-only migration, producer queue and service-only bounded worker pgTAP.
- Merchant Web CI: typecheck and build, with current-form and C2 fail-closed source checks.
- Exact-head review: C1 and C2 create/replay; missing Master/template; resolved/retryable/manual attention; cancellation; tenant and role isolation; multi-Branch billing.
- Browser: compare Admin recovery and Merchant Billing against PR #149/#158 baseline. Visual acceptance remains pending.

## Deployment boundary

This is a source candidate. Test has 569 existing migration entries and Master Agreements v10. Do not deploy this migration or the revised Commercial Billing Edge Function, invoke the worker, activate a scheduler, call a live provider, alter Production, Tandar, Build 49 or historical archives without a separate exact-head qualification and deployment decision. Multi-Branch installment settlement and payment presentation still need a governed per-Branch breakdown before payment is enabled there. OA4/OA5 acceptance and C2 cutover remain separate gates.
