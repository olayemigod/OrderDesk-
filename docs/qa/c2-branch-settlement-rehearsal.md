# Branch settlement reconciliation rehearsal

PR #256 first replays and tests its own candidate. Only then does Database CI use the same disposable local stack for an independent clean reset. The second pass stages the 21 SQL migrations and seven scoped tests from PR #195 at 7f53df91e2419460d090faef84123372b0041b28. No checkout code, deployment workflow or historical entitlement data is imported. The checked-in migration ledger remains unchanged.

| Collision | Resolution for disposable replay |
| --- | --- |
| Installer invitation and signer binding at 20261104053000 | Stage signer binding one second later |
| Installer device authority and agreement center at 20261104063000 | Stage agreement center one second later |
| Agreement confirmation replaced by November recovery | Preserve authenticated signer, pinned Master and native commitment registration with the parent order lock before command and form locks |
| Checkout reservation replaced by December recovery | Preserve scoped obligations, payment method and Order Form checks with cancellation rejection under the parent order lock |

The two aliases and final generated SQL are only for this CI rehearsal. Never push the temporary ledger to a hosted project. Four tests have separate legacy and scoped variants. The base run exercises the original versions. The combined run exercises the updated variants plus three native suites.

Remaining gates include payment-to-entitlement reconciliation, provider and Edge transport convergence, real linked complimentary replacement evidence in rollback tests, verification of role and surface behaviour, and the OA5 and supported-client release gates. No grant, migration to a hosted database, runtime activation or release is implied by a passing rehearsal.

The forward compatibility guard rejects non-Business obligations before the legacy reconciliation chain. When an obligation has no scope column the original C1 path remains available. Once scope exists, only commercial_order is accepted. The base confirmation path also verifies the authenticated signer using the same identity rule as the pinned candidate. Both suites test signer mismatch. The combined suite additionally uses the native legal proof fixture to verify rejection and unchanged Business subscription state. This guard grants no Branch entitlement.

Combined replay exposed SQL three-valued logic in the pinned order-kind checks. A legacy order has NULL order_kind. Use a null-safe comparison for Branch-only confirmation, supersession, registration and checkout validation. For setup, legacy order-level attribution requires explicit NULL and still requires confirmed payments and readiness. An approved discount alone does not count as a paid setup. These changes are scoped to the temporary combined replay until migration ordering is reconciled.
