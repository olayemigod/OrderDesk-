# C2 effective access and complimentary access design checkpoint

Issue #255 / PR #256. This is a source-only design proposal, not approval to grant complimentary access or deploy C2.

## Implemented in this slice

Extend the existing C2 Branch resolver with accessProjectionVersion and accessReasonCode. Keep effectiveStatus, accessMode, feature/capability decisions, existing term dates, and legacyCompatibility unchanged. Null reason means full Branch plan access, not user/command authorization. Branch inactivity takes priority. A missing term remains unresolved; a stored active lifecycle label does not count as effective entitlement for an inactive Branch. Legacy compatibility remains the actual pre-cutover runtime; consumers must not present the parallel C2 projection as active runtime authority until the approved cutover.

## Proposed complimentary access policy (requires explicit owner decision)

- Reuse the Branch subscription authority and immutable lifecycle events; use the existing published Plan Profile version, not a Business-wide Boolean, a fake payment, or a second resolver.
- Explicit non-paid entitlement provenance (testing, demonstration, commercial concession); required start, end, scope, reason, actor, approval capability, AAL2, idempotency key and audit evidence. Deny open-ended grants, ambiguous overlapping terms, or cross-Business/Branch assignments.
- Proposed default: no automatic renewal, no conversion to paid, no bypass of agreement, setup or security requirements. Existing paid/provisional terms cannot be silently replaced; cancellation/replacement of incomplete orders is a separate governed action, with any real payment/obligation evidence preserved.
- Reuse existing term overlap locking, expiry and revocation mechanics once compatibility with new provenance is proven. Explicit policy decision needed for permitted purposes, duration ceiling, setup/equipment fees, agreement requirements, approval/revocation authority and treatment of existing pending purchases. Do not grant access to NLM/REV or alter legacy trial expiry from this proposal.
- Use shared effective state in Merchant Web and Mobile; Admin requires scoped commercial mutation capability and MFA, merchant roles/Branch permissions still apply. WhatsApp and AI use the same selling restrictions; read-only billing/recovery remains reachable. Offline entitlement snapshot is bounded by expiry and server-side replay enforcement. Reports distinguish paid, provisional and complimentary entitlement; no fabricated revenue or conversions.
- Reuse existing test suites and synthetic fixtures; verify expiry at exact boundary, revocation, repeat command, race/overlap, independent Branches, paid conversion via governed new purchase, audit and denied unauthorized operations. Verify compatibility with accepted Production Releases 1–4, Method B isolated Test attestation and OA5 controlled lifecycle before C2 cutover.

## Next scope

Batch 3: shared explanation and read-authority hardening; Batch 4: audited cancellation/replacement/recovery and (only after approval) complimentary grant lifecycle; Batch 5: shared consumers and safe merchant-facing error decoding. Preserve current Production authority and historical records. No hosted actions or device acceptance implied by green CI.

## Validation checkpoint

Exact prior head c6ec3dd7ff9a963fa022db2f3a871e7823b1286f Database CI 46507368724 PASS: 207 files / 3,093 assertions, including all 34 resolver assertions. Mobile CI 46507368699 FAIL at Expo Doctor (18/20): SDK expects expo ~58.1.0, expo-notifications ~58.1.10, expo-splash-screen ~58.0.15; locked C2 versions 58.0.25, 58.1.9, 58.0.14. The nested lock locator exception is not sufficient. Typecheck and dependency audit passed; later bundle/preflight stages not run. Keep fail-closed gate intact. Resolve version drift in a separately bounded Mobile dependency/lockfile reconciliation and rerun Doctor, bundle, dependency audit, preflight, native checks. Do not change Build49 or publish a new APK for this C2-only repair.

Read-authority follow-up: the original aggregate membership check used NOT IN without rejecting NULL and both resolver and summary allowed SQL session-owner bypass. Forward-only hardening requires verified service-role claim or existing merchant/Branch read authority; preserve existing Owner/Manager aggregate eligibility and Cashier assigned-Branch policy. Added five synthetic JWT-role assertions, not hosted access tests. New head CI pending. No complimentary entitlement implementation or grant pending explicit policy approval.

## Dependency reconciliation (30 Nov)

Prior exact head 61e8b43802b73175b90e34f8cbd43be54dd5e60d Database CI 46508227292 PASS: 207 files, 3,098 assertions including all 39 Branch resolver assertions. Mobile CI 46508227276 repeated the same Expo mismatch. Reuse the already accepted Build49 dependency manifest subset and exact lock blob 08f274c9f62d12e987029f2ebbc19c8c0f50ead6 from source 6cb3a5eb5ccd879827b6801075a5a0a0544e1571; that source passed Mobile CI 46149280972 and native compilation 46149280933. Only Expo ~58.1.0, Notifications ~58.1.10, Splash Screen ~58.0.15 direct ranges change; 48 nonroot lock entries differ, including transitive Expo/Metro/Babel/tooling dependencies. All other direct/dev dependencies, security override, C2-specific preflight scripts and fail-closed Doctor policy retained. No floating npm regeneration, no SDK check exclusion, no native version bump, no changes to published Build49. C2-specific CI must pass on new exact source; prior Build49 proof is not transferable native or functional acceptance. No hosted resource change or release APK authorized.

## CI closure follow-up

Exact head 2ee030565055e31b162121a08693d9b322879495: Database CI 46508930550 PASS (207 files, 3,098 assertions). Mobile CI 46508930575 passed locked install, TypeScript, Expo Doctor gate (only the recognized nested lockfile locator), production Android export and Zod boundary; dependency-audit passed. Release preflight failed because its literal notification dependency pin still expected ~58.1.9. Update only that check to the previously validated Build49 ~58.1.10, retaining the requirement. Native CI 46508930559 passed project generation/camera check but failed during Gradle's implicit NDK 27.1.12297006 install with invalid ZIP; Kotlin compilation was not reached. Explicitly provision that same NDK on the disposable runner before compilation and verify exact revision and clang executable. No automatic retry loop, no weakened native gate or toolchain version change. New exact-head CI required; no APK generation or hosted changes. C2 recovery remains a separate bounded implementation batch, complimentary access pending explicit policy decision.
