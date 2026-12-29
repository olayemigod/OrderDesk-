# C2: standalone Order Form review and optional full agreement archive

## Approved design (29 December 2026)

The 79-page purchase review copied the already accepted 75-page Master Agreement, hiding the actual purchase terms behind it. The purchase-specific Order Form now renders separately. The Master Agreement continues through its independent, versioned acceptance workflow. The full executed Agreement Package remains available after confirmation as an optional legal-record download. The original Master PDF, template wording, commercial snapshot, acceptance records and historical PDF artifacts must not be edited or overwritten.

- Review PDF contains the purchase particulars, billing cycle, tax, installment schedule, unchanged legal wording and evidence of the governing Master version/source and package. No repeated Master pages or execution certificate.
- New confirmation requires the exact reviewed artifact ID and SHA-256 submitted by the Merchant Web, matching the current revisioned artifact, as well as existing package fingerprint, authority and server SQL gates. Historical confirmed replays retain their existing governed behavior.
- The executed archive includes the original Master source pages once, copies the exact stored standalone review pages from authenticated confirmation evidence, and records execution and review hash. Missing/mismatched evidence fails closed. Legacy confirmed artifacts are preserved.
- The Merchant Web makes the optional archive explicit after confirmation, verifies document type, tracks rendered artifact and hash within the selected purchase, and keeps the confirmation controls locked until review.
- No changes to migrations, pricing, purchase facts, legal text, provider operations, Production configuration or Android builds.

## Qualification evidence

Deno 2.1.4 type check and ten native tests passed: C1/C2 terms, Unicode, missing schedules, 75-page Master separation, full archive reviewed-page equality, certificate binding and exact review identity denials. A local PDF rendering using the synthetic QFP commercial snapshot and reviewed wording produces three pages (commercial particulars, governing Order Form wording and verification), with first page displaying NGN 10,000 yearly subscription, NGN 5,000 setup, NGN 15,000 total, 70% NGN 10,500 and 30% NGN 4,500, VAT detail and wrapped reference. All three pages visually checked with Poppler. Local React/jsdom entry-point test used mocked API/PDF rendering to verify disabled confirmation until review, exact artifact/hash submission, and optional full archive only after mocked confirmation. This is not hosted or browser qualification.

## Test-only promotion gate

After exact-head CI, separately authorize deployment of the existing Test master-agreements Function and one protected Merchant Web Test preview, plus atomic same-order reissue of the existing unconfirmed QFP R2 form to R3 using existing governed issuance RPC. Keep prior review artifacts R1/R2 and exact Master acceptance untouched; temporary tenant-specific issue permission must close in the same transaction. Validate unchanged 574-migration ledger, one commercial order, unchanged original snapshot and prior artifacts, zero confirmations, checkout, provider events, notifications and active jobs. Merchant must review the new R3 personally before any confirmation. Do not perform payment, production cutover, provider sends, Tandar or Android Build 49 changes.
