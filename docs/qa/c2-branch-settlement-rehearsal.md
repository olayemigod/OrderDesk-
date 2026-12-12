# C2 Branch settlement integration

Candidate only. The disposable rehearsal at 5bcd22c0c0f62061efdd6dba99f747f1240d7683 is superseded by the checked-in forward sequence 20261212210000 through 20261212212000. These correspond in order to the 21 SQL migrations on PR #195 at 7f53df91e2419460d090faef84123372b0041b28. Existing versions are unchanged. Do not apply the original PR #195 sequence on top. No hosted ledger or release is authorised.

The forward definitions retain signer binding, parent-order locking, cancelled checkout rejection and null-safe legacy order handling. The scoped tests replace the temporary second checkout. Database CI rebuilds the committed ledger directly.

20261212212100 joins the exact Branch obligation, subject, order line, plan and pending subscription to the canonical direct and gateway settlement state. Paystack callbacks check scope before confirming. Branch callbacks skip legacy reconciliation and Business reusable authorisation capture. Reconciliation failure leaves the immutable payment available for retry. Deploying this webhook requires the new schema. Never deploy it independently to the current legacy database.

This is evidence reconciliation only. No automatic activation or conversion is enabled. The next gate is to validate legal, setup, installment, provider and term prerequisites before recording earned Branch access. Admin recovery of allocated charges, direct payment orchestration, mixed-Branch reporting, agreement surfaces, OA5 acceptance and the supported Mobile transition remain separate gates.
