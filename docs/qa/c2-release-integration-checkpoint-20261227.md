# C2 release integration checkpoint — 27 December 2026

## Authority and evidence boundary

Draft #262 is stacked on #261. Prior exact head `8902677158e505ee95c3094443c472f677bb8503` passed six workflows: Database (52161456163: full replay, seven Audit V3 plans, 229 files / 4,106 pgTAP tests, both authority censuses and both concurrency checks), Merchant Web (52161456138), Mobile (52161456149), Mobile Native (52161456142), SellerTray AI (52161456160), Environment Resource Governance (52161456147). Those results do not qualify any new commit or hosted environment. Current evidence is source comparison and synthetic CI only; no browser, merchant acceptance, hosted migration, worker dispatch, scheduler, actual C2 activation or release authorization.

## Agreement producers

#263 is a competing migration of the same version `20261226030000`; never replay both. Preserve #262's validated private exact-subject registration, order-first SKIP LOCKED processing, shared legal prerequisites, confirmed evidence, and independent Branch settlement. Reconcile the earlier registration point from #263 without a new public enqueue authority. Native purchase and renewal already register internally. Two historical first-purchase implementation functions were SECURITY INVOKER and directly granted service_role; that permission was explicitly tested before C2. The current supported commercial-billing and commercial-agreements Edge paths call the role-guarded, service-only SECURITY DEFINER Merchant/Admin wrappers. Source scan found no supported raw helper callers in current app/Edge code. Candidate change moves fresh registration into the two exact legacy producers after their schedule/snapshot/audit logic, keeps replay unchanged and wrappers' one managed preparation, makes raw helper execution owner-only and rejects a missing Admin role explicitly. This is a deliberate compatibility/ACL change, not a claim that unknown external service consumers cannot exist. Verify deployed caller inventory and transition before applying; no historical migration or live ACL altered. Fresh rollback-only Admin fixture proves role denial, exact obligation registration, missing Master wait, replay and no invented legal/payment/entitlement authority; Merchant regression preserved. Exact-head CI required.

## Integration topology and shipped safety parity

At the previous qualified head:
- #256 head `6c6304565ab2fbf6bec0042ee9a015c62b615807`: candidate 63 commits ahead; #259 already integrated into #256 branch.
- #260 base `13a5785cb527dc2e79cee6660dfb6ec25e6bf904`: candidate 43 commits ahead; #260, #261, #262 form the stack.
- #258 head `e851b3ba38966d84927c00e39a36e3d84c49d9ba`: candidate 145 ahead and 1 behind on divergent history. Effective source is not equivalent for the following safety controls:
  - `20261014133000_customer_phone_identity_convergence.sql` resolver still compares digits of `manual:%` identities, without excluding `manual:unlinked:` UUID placeholders. Later scoped patch `20261213021000_c2_customer_identity_write_scope.sql` must be preserved. Target both count and record-selection predicates and test explicit anchors/ambiguous and unlinked identities; do not overwrite the new function wholesale with old migration.
  - `20261104234000_cost_aware_inventory_adjustment.sql` revokes public/anon/authenticated but grants service_role SELECT/INSERT without first revoking inherited/default rights. Restore least privilege and verify actual grants and RLS.
  - `supabase/functions/inventory-operation/index.ts` still uses coercive cleaners for adjustment cost and evidence. Reconcile the shipped strict parser/verification and tests without rewriting newer valuation, UOM, stock ledger or offline authority.
  - Reconcile actual applied ledger and effect parity; already-equivalent duplicate historical migrations must not be re-applied blindly. #258 integration is a mandatory release safety gate, not a new commercial feature.
- Current main `0e6fbfdde06e4556a7188c426c862175f2cefa8d`: candidate 4162 ahead and 5 behind; #257 `b68db31` diverges (4162 ahead, 6 behind). No direct merge to main. Rehearse exact integration tree and forward-only ledger with protected historical evidence.
- #257's owner-approved bank-funded partnership policy is absent in the previous C2 skill. Carry precisely that approved section into skill v0.1.23, not a wholesale skill replacement. New bank integration follows C2; existing gateway payment and direct merchant settlement remain unchanged. No new provider code, activation or merchant charge.

## Release gate map

| Gate | Required evidence / status |
| --- | --- |
| Complete source integration | Draft producer regression + exact-head six workflows; #258 effective safety parity; reviewed stack/main integration and duplicate migration reconciliation. Open. |
| Safe data transition | Forward migration ledger, currently supported service caller inventory, protected Auth/Storage/tenant/branch records and fresh hosted read-only evidence; previous 569 baseline and Master v10 are historical evidence, not revalidated here. Open. |
| Build 49 compatibility | Reconcile existing direct profile writes against C2 ACL removal (`20261211190000`), not by weakening shared authorization; explicitly coordinate rollout and verify supported clients. Open. |
| Commercial runtime | Native purchase/renewal private staging is not live entry authority; controlled operational entry and worker dispatch/scheduling, idempotent shared legal proof, no invented payment/entitlement, eligible owner flows. Open. |
| Governed quotas | OA5_C2_SEQUENCE C2-5 and C2-9/C2-11 require assessed quantitative limits, explained usage and boundary evidence. Candidate catalogue is not a grant. Validate any active reviewed definitions and finite boundaries. If initial commercial scope intentionally excludes unapproved candidate meters, owner must confirm that scope; do not silently waive requirements or activate guessed definitions. |
| Controlled acceptance | OA4 single-Branch controlled lifecycle and OA5 authentic evidence, including Batch 6 migration and activation only under separate approval; Batch 7 staggered March/September independent Branch renewal and cross-surface acceptance; Admin/Merchant browser/visual, Mobile, WhatsApp, AI, reporting and offline/sync verification. Open. |
| Release | Exact acceptance evidence, reviewed migration/deployment/cutover plan with rollback and separate authorization. Production, Tandar and Build 49 remain untouched. |

## Candidate meters are not equivalent to operational facts

Existing Branch observations are read-only usage evidence, not commercial charge, quota activation or device registration. Staff scope is not necessarily commercial seat population; logical registers and printer records are not durable verified POS installations; user-scoped push tokens are delivery endpoints. Merchant report export workflow/evidence does not exist in inspected current report pages; Admin audit CSV is separate authority. Staff-seat policy, device enrollment/lifecycle, export workflow, candidate meter binding/reset/downgrade and new bank providers should not expand the release-critical implementation by default; retain candidate definitions inactive pending reviewed commercial policy and explicit launch-scope qualification. No estimate of a release-ready date is implied by source CI.

Shared Core and existing Merchant web flows are affected by candidate producer authority, existing Admin wrapper retained. No changes to Mobile/POS, direct operational WhatsApp handling, AI, report writers, or offline runtime in this checkpoint. No hosted environment or repository main/write release action. Next bounded source work is shipped #258 safety parity, followed by integration rehearsal and controlled acceptance gates.
