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

## Approved service-specific maintenance procedure

This section supersedes the earlier blanket ingress condition for rollback-only rehearsal. Capture the existing Test Data API and Realtime settings and the exact Edge deployment source and configuration before any service changes. Disable and probe Test REST, GraphQL, Realtime and Broadcast. Deploy reversible Test-only Edge maintenance responses only with a verified restoration artifact. Confirm a valid Test caller receives the maintenance response before database or provider I/O. Confirm routes and retries are absent or paused at Meta, Paystack and Flutterwave, and confirm push, email and AI sends are isolated. Keep Test clients and workers stopped and the scheduler idle.

### Hosted preflight evidence

- platform-admin-settlement v6, JWT verification on, 1 source file(s), bundle SHA-256 fa1004e5b91aa3d7d9e5ae536ae837a99b32499ad07a4cb02a7d0484839d527c
- platform-admin v7, JWT verification on, 2 source file(s), bundle SHA-256 c70bd4f0bbf51e052509376811187460c8f67eb53f4d9117800bc8054273144e
- master-agreements v8, JWT verification on, 2 source file(s), bundle SHA-256 a5864bb52957f82c2aef6f19564a153b6fb74c4c385d80defb92b320ee435412
- agreement-pdf-runtime-probe v7, JWT verification on, 2 source file(s), bundle SHA-256 10e9119e1358628b83216e570588817de8b01234ec071936303b2d3b01f522d8
- commercial-agreements v6, JWT verification on, 1 source file(s), bundle SHA-256 23a06cf3c81130b64ff5c4ef72b17db346ec26f1c8072624dec1e93c7a767b76

The hosted postgres role completed a NOWAIT SHARE ROW EXCLUSIVE lock probe on 33 of 37 Auth and Storage tables. Each acquired lock was released in its own rolled-back subtransaction. Four relations returned SQLSTATE 42501: auth.schema_migrations, storage.migrations, storage.buckets_vectors and storage.vector_indexes. This is a permission probe. It establishes neither simultaneous lock acquisition nor protection for the four denied relations. Verify their write paths under the service controls or establish equivalent protection before rehearsal. Data API and Realtime settings and provider-side containment remain unverified through the available connections. Edge deployment metadata and sources were inspected. Restoration artifacts still require verification before deployment changes.

### Rehearsal and permanent ledger transition

Use one dedicated hosted PostgreSQL session for the rehearsal. Take the protected fingerprints after acquiring all required locks, before retirement, using the correct transaction snapshot. Reconfirm the 5,294 dependency objects, historical 54-row ledger and idle scheduler and queues. Run the reviewed rollback-only script with bounded timeouts and stop on the first error. From an independent connection compare the protected data, historical ledger and catalogue fingerprints. Restore captured service settings if the maintenance window closes.

The 54-row copy rollback and 568-file disposable CI readback remain accepted. The CI verifier targets loopback and does not qualify hosted execution. For permanent transition, pin the candidate and manifest, verify the reviewed hosted executor, archive the complete legacy ledger, and record the expected status at each commit. Protect managed Auth and Storage writes continuously across commits, or validate a single transaction for the exact migration corpus and ledger changes. Rehearse failure after retirement and after a migration commit in an isolated environment using the reviewed executor. Require stop-on-error, exact ledger prefix readback, and a tested restore decision before any retry. Leave Test contained until all 568 statement hashes and managed fingerprints pass. The original rollback script is never a commit path.

## Clean Test baseline and acceptance

The owner permits deletion of obsolete synthetic Auth accounts and their dependent sessions, merchant, administrator, staff and transaction data in `iukgsukdoowvnhlfmpml`. The verified offline archive remains the historical record. Do not let equality of obsolete account rows block the permanent rebuild. Continue to protect system schemas, ownership, platform migration histories, managed functions and their expected dependencies. Verify the rollback rehearsal against the original baseline before intentionally clearing accounts. Use the supported Auth Admin deletion flow for Test users and inspect foreign-key and ownership effects. Recalculate affected counts and fingerprints after intended deletion. Compare protected tables outside the expected account-data delta.

The hosted preflight found five Auth users, seven sessions, three businesses, three platform administrator rows and zero Storage objects, vector buckets or vector indexes. The 54-row ledger and 5,294 dependency objects still match. The four previously un-lockable relations are managed migration histories and empty Storage vector tables. Their protection is a platform integrity question. Use no managed-platform maintenance or upgrades during the window and verify no vector operations, plus unchanged history and definitions at checkpoints. Escalate a dependency change or observed write. Do not require locking those four solely to retain obsolete Auth accounts.

The existing Test project has no development branch to reset. The remote CLI reset has a broad user-created-object drop scope. Prefer the reviewed allowlisted retirement and a qualified 54-to-568 transition unless an alternative is proven equivalent against the managed catalogue and failure plan. Baseline manifest and local ledger verification stay pinned. Preserve the legacy ledger archive, select the exact hosted executor, qualify failure and resume off-host, and record the exact post-retirement migration boundary. After replay verify managed catalogue, no unexpected changes, 568 ledger entries and canonical statement fingerprints. Keep Test traffic contained until application and service smoke checks pass.

Provision Platform Admin, Platform Support, Owner, Manager, Cashier and Installer through supported Auth and application flows. Use Test-only credentials and two synthetic businesses to verify tenant and branch isolation. Cover independent Branch terms, plans, subscriptions, products with multi-unit conversion, opening inventory and ledger reconciliation, and cash, offline transfer or sandbox payment methods. Verify Platform Admin/Support access, merchant management, mobile sign-in, sales, inventory and offline recovery. Bind Merchant Web, Admin Web and the separate QA Mobile profile to the same Test ref. Exercise AI and WhatsApp through sandbox or mock transports as credentials permit. Record simulated and live sandbox results separately. Continue commerce acceptance independent of unavailable providers.
