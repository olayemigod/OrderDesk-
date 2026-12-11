# C2 consolidated nested authority audit — census checkpoint

PR #256, workstream 17. Baseline exact head `94eaf5f45ddea7e4d1fcc74be1caf41ccafdcfb7`: seven CI workflows passed (Database run 48786386296: 208 files / 3,319 assertions; Mobile run 48786386016; Native run 48786386011). This is source and disposable CI evidence only.

## Existing architecture and known dependencies

The two 9 December command convergence migrations intentionally retain `orderdesk_subscription_can_write` alongside the canonical operational predicate. The canonical predicate itself still uses Business compatibility and existing actor Branch authority. The separate Branch cutover candidate is service-only and explicitly inactive. Existing tests require the compatibility gate on POS creation and replay; customer profile mutation also directly uses the Business gate. These are not defects to remove in advance of Batch 6. Transfer commands retain both Branch checks where applicable. Historical reads and recovery-only cancellation must not be indiscriminately rewritten.

## Audit method

Run `supabase/audits/c2-nested-authority-census.sql` in a read-only transaction on the disposable fully replayed Database CI instance. It inventories routine identities and overloads, candidate transitive callers of the six authority seeds, effective anon/authenticated/service execution privileges, RLS expressions (including WITH CHECK), trigger bindings and view expressions. It prints catalog metadata only, never merchant rows or routine bodies. The existing Database CI behavioral and contract tests remain mandatory.

This is a conservative name-reference graph, not an exact PostgreSQL call graph: comments, strings and overloads can over-report, dynamic SQL and other schemas can under-report, and table-mediated trigger chains need separate tracing. The report does not establish that any path is exploitable, that every command is covered, or that cutover is safe.

## Closure criteria

Review census output and classify each operational write path (including nested helpers, RLS and triggers) as canonical, legacy compatibility to replace during cutover, intentionally historical/read-only, recovery/provider evidence, or a defect to correct before acceptance. Trace externally callable Edge functions and client RPC/table mutations separately; verify capability, actor and original Branch, payment/stock idempotency and denied access. Trace trigger-mediated calls, dynamic SQL and ambiguous overloads against actual routine definitions. Add focused rollback-only behavioral tests for any confirmed gaps and exact-head CI. Record per-path disposition before declaring workstream 17 complete. Preserve the frozen Method B base, existing commercial and financial history, Production and Tandar. No complimentary policy decision, hosted reset, runtime cutover or APK authorized.

## Verified census and follow-up

Exact head `612ebba32e33efe35a1e2f80512b0688aeea8932`: all seven workflows passed; Database CI 48787386592 completed census after 208 files / 3,319 assertions. The 180-row inventory is recorded in `c2-nested-authority-inventory-2026-12-11.md`. The five legacy subscription triggers bind catalog aliases, catalog items, order items, orders and tenant notification settings; retain them until an approved, scoped cutover. Cash sale/refund and sale-return authority triggers require separate effect tracing. Zero matched RLS/view objects and no anonymous-executable routine in this census are bounded observations, not a security clearance.

The existing frontend source guard omitted nine C2 internal routine names and Admin Web. Extend the guard to all three client source roots and integrate it into Admin CI. Add nine rollback-only catalog assertions requiring the named internal entry points to exist and denying client-role EXECUTE on every public overload. This is a preventive test coverage correction, not a finding of unauthorized runtime access. Exact-head CI is required. Client/Edge path tracing, actual per-routine disposition, RLS and trigger-mediated dependency review remain open.
