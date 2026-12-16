# Hosted Test reconstruction decision and readback

16 December 2026 · Owner authorized the controlled Test operation described in section 21 of the governing skill and its operation-specific addendum. Execution pending. Source checkpoint 6c6304565ab2fbf6bec0042ee9a015c62b615807. No runtime switch.

## Test checks at 21:25 UTC and subsequent read-only probes

- Project iukgsukdoowvnhlfmpml healthy. Five users, seven sessions, 22 refresh tokens, three synthetic businesses, three branches, zero Storage objects. Counts alone cannot establish archive freshness.
- 54 distinct ledger entries through 20261104214453. Full JSON ledger SHA-256 6c47ed928eaebf1ceb63a19611840c1ce65d5d542df0d13b7dcd2517ad14e031. Preserve original history separately from 567 source files.
- 5,294 objects, zero unclassified. Closure SHA-256 631cd465d6a1c574e45fee420d3c1839a3c902e3fc53c955c08d66502edf97aa. External dependency checks passed. All four job definitions match, none active or unfinished, HTTP queue and runtime configuration empty. Recheck using scripts/qa/hosted-test-readback-20261216.sql on the verified Test connection only.
- Roles (17), memberships (22), managed access entries (1,435) match 14 December fingerprints. Auth schema usage and both helpers passed with SET LOCAL ROLE authenticated and a synthetic subject under RLS. No end-to-end login claimed.
- Zero literal Production project references in public and sellertray_private routine sources. Two HTTP routines, zero Vault secrets. Five deployed Edge functions. This evidence cannot establish Edge environment or external account isolation.

## Remaining execution gates

Reuse the 41 protected and 190 COPY comparisons. Verify current archive custody, intervening changes, rollback access, reviewer evidence and maintenance window. Confirm WhatsApp, Paystack, Flutterwave, Firebase, SMTP/Auth, AI and redirect isolation without live sends. Run the reviewed rollback rehearsal before permanent retirement. Qualify the 567-file executor with the ledger transition and candidate changes. Never convert the rollback script by replacing its final statement. See PR 256 comments 7714343814 and 7714737720.

Local Auth usage discrepancy remains specific to the reconstruction. Await rollback probe results. Audit V3 expected SHA-256 a3408b90d22104d1f6cbf20c6b50cb823ecfdfd98a4bc1d139d44039d407f2fa matched the owner's local report. SQL and staging files still needed for integration. No test data replaced, fixtures loaded, deployment or acceptance claimed. Legacy authority remains in place. OA4 closure and controlled OA5 proof remain unverified.
