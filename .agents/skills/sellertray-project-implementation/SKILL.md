---
name: sellertray-project-implementation
description: "Governing skill for every SellerTray redesign, implementation, refactor, QA, architecture, UX, mobile, merchant web, POS, inventory, branch, UOM, WhatsApp commerce, reporting, Bluetooth printing, AI, payments, purchasing, permissions, or offline-sync task."
metadata:
  author: ProcessEdge Solutions Limited
  product: SellerTray
  version: "0.1.23"
  status: governing
---

# SellerTray Project Implementation Skill

## Purpose

Use this skill for every SellerTray implementation task. It distils the approved redesign plan so different agents do not independently reinterpret the product.

The originating SellerTray redesign conversation remains the primary product decision record when available. This repository skill is the durable governing fallback. A later explicit user decision overrides an older rule; when direction changes, update this skill so the repository does not drift from the approved product.

## Product definition

SellerTray is a professional mobile-first merchant sales and retail operations platform:

> Mobile POS + Sales + Orders + Inventory + Customers + Branch Operations + Payments + WhatsApp Commerce + AI, with a merchant web management layer.

SellerTray is not merely WhatsApp selling with POS added. It is also not intended to become a full ERP. Do not expand MVP scope into full accounting, payroll, HR, manufacturing, or complex enterprise procurement unless explicitly approved.

## Governing product rule

> Mobile performs. Web manages. WhatsApp sells. AI assists. All channels use the same SellerTray commerce, inventory, UOM, customer, branch, payment, permission, and reporting core.

Do not create separate business truth for POS, WhatsApp, web, or AI.

# 1. Mobile versus merchant web

## Mobile app

Mobile is the primary operational surface. Keep it fast and suitable for everyday store work.

Primary navigation is frozen unless explicitly changed:

1. Home
2. Sell
3. Orders
4. Inventory
5. More

Notification shell rules:

1. The Mobile notification bell is reserved for governed notification events. Its badge is the unread notification count only.
2. Orders, WhatsApp queues, payments, fulfilment and other operational counts remain on their owning surfaces and must never be reused as the notification-bell badge.
3. Tapping the bell opens a secondary Notifications surface; Notifications is not a sixth primary Mobile tab.
4. Selecting an individual notification may navigate to the relevant governed record or owning operational surface, such as Orders, after the notification itself is selected.
5. If governed unread-notification state is unavailable, do not substitute an operational queue count merely to keep a badge visible.

Mobile owns or prioritises:

- POS selling and checkout;
- product search and barcode scan;
- UOM selection during transactions;
- customers in selling context;
- unified orders and fulfilment;
- WhatsApp order handling and merchant takeover;
- permitted branch switching;
- stock lookup, governed purchase receiving where authorised, stock transfers, stock count and controlled adjustment;
- cashier shifts, expenses and simple cash movement;
- Bluetooth receipt printing;
- basic operational reports;
- quick AI assistance;
- offline-capable selling where supported;
- lightweight user feedback capture tied to the signed-in account.

Do not turn mobile into a miniature ERP or expose complex administration that belongs on web.

## Merchant web

Merchant web is the management, configuration, supervision and analysis surface. It should be designed for desktop workflows, not as a stretched mobile UI.

Web owns or prioritises:

- consolidated dashboard and branch comparison;
- sales and order review;
- product, category, barcode, UOM and pricing administration;
- full inventory administration;
- purchasing and suppliers;
- customer management and deeper history;
- payments, settlement and reconciliation;
- cash/shift review;
- Business Expense management;
- branch administration;
- staff, roles, assignments and permissions;
- register/device administration;
- WhatsApp configuration and analysis;
- full Report Center;
- business AI analysis;
- tenant-scoped feedback participation and submission review for Owners/Managers;
- merchant settings, audit and integrations.

### Merchant Web UX and information architecture contract

Merchant Web must present as a professional management application, not a collection of independently styled pages.

Shell rules:

1. Use the real SellerTray identity, real navigation icons and text labels. Do not use generated initials or placeholder brand marks as the permanent navigation language.
2. Desktop uses a persistent management sidebar with collapsible groups and a top bar that keeps Business and active Branch context obvious.
3. On narrower screens, the sidebar collapses into an overlay/slide-over navigation drawer. Do not convert the full management hierarchy into a horizontally scrolling navigation strip.
4. Mobile web remains management-first: forms become one column, page actions collapse intelligently, tables reduce columns or become cards where appropriate, and detail drawers may become full-screen sheets.
5. Merchant Web management quick actions should focus on management work such as Add Product, Create Purchase Order, Transfer Stock and Invite Cashier. **New Sale** is not the primary Merchant Web action because mobile performs sales.
6. Build shared Merchant Web UI primitives for AppShell, Sidebar, TopBar, PageHeader, buttons, cards, stat cards, tables, filters, search, badges, tabs, drawers, modals, form fields, selects, date range, skeletons, empty/error states, toasts and confirmations rather than repeating one-off patterns.

Approved primary Merchant Web navigation groups are:

- **Dashboard**
- **Sales** — Sales, Orders, Customers, Returns
- **Catalogue & Inventory** — Products, Categories, Units, Inventory
- **Purchasing** — Purchase Orders/Receiving, Suppliers
- **Money** — Payments/Receivables, Cash & Shifts, Business Expenses
- **Channels** — WhatsApp, Devices & Printers
- **Insights** — Report Center, Ask SellerTray
- **Business** — Branches, Team & Permissions, Feedback, Settings

Categories and Units are approved first-class management entries under **Catalogue & Inventory**. They manage the shared Business-scoped Product Category and Business UOM masters. Product-specific **Units & Barcodes** and **Pricing** remain within Product detail because conversions, barcodes, UOM-specific prices and selling/purchase defaults belong to the Product-specific configuration rather than the reusable Business UOM master.

Dashboard direction:

1. The management dashboard should answer: **How is my business doing, and what needs my attention?**
2. Use governed reporting/read models rather than reconstructing sales, payment or stock truth in browser code.
3. Headline KPIs may include supported Sales, Orders, Amount Collected, Outstanding, Expenses and Average Sale. Do not invent profit/margin until authoritative cost data exists.
4. Provide actionable attention items for supported low stock, payment verification, fulfilment, transfer receipt, purchase receipt, cash variance and WhatsApp connection issues, with drill-down to the relevant management view.
5. Branch comparison and consolidated multi-branch analysis remain web responsibilities.

Product-management direction:

1. Product creation remains product-definition only. **Creating a product must never create, infer or invent stock.** Opening stock, receiving, transfer and adjustment remain separate governed inventory operations.
2. Initial creation should stay simple: Product name, SKU, Category, Stock UOM, selling price, fractional-quantity policy and product image where supported. Advanced configuration follows after save.
3. Product list/search must scale to large catalogues using governed pagination/filtering rather than loading an unbounded full catalogue into one client-side list.
4. Product management should support useful filters such as Category, Active/Archived, Missing barcode, Missing price, Low stock and UOM where supported by governed data.
5. Product detail should converge on management sections such as **Overview**, **Units & Barcodes**, **Pricing**, **Stock** and **Activity**.
6. Web is the richer surface for alternate UOMs, conversion factors, UOM-specific prices, multiple barcodes, selling/purchase defaults, category management, product images, detailed pricing, bulk administration and audit/activity history.
7. Stock display on Product management must read Branch stock truth from the governed inventory model; it must not maintain a separate product-quantity truth.
8. Product/UOM/barcode/pricing mutations must continue through governed SellerTray commands/RPC boundaries and preserve UOM, Branch, permission, audit and inventory invariants.
9. **Product Category** and **Business UOM** are governed Business-scoped master data shared by Mobile, Merchant Web, WhatsApp resolution and server/domain services. They are not client-owned free-text vocabularies.
10. Owners/Managers may create Product Categories and Business UOMs from Merchant Web and from the lightweight authorised Mobile Product workflow. Product forms then select from the same governed active masters on both surfaces.
11. Saving a Product or product-specific alternate UOM must resolve to an existing active Business master. Clients must not silently create Category/UOM master truth merely because a user typed an unknown string into a Product form.
12. Product-specific UOM rows continue to own conversion factor, UOM-specific selling price, barcode, fractional policy and selling/purchase defaults. A reusable Business UOM master names the unit; it does not create stock or imply one universal conversion across products.
13. Merchant Web provides dedicated **Categories** and **Units** management pages for the reusable masters. Master lifecycle mutations must remain governed, Business-isolated and audited; archive/rename operations must fail closed where references or protected defaults make the change unsafe.
14. The dedicated **Units** page does not own product conversions, barcodes or prices. Those remain Product-specific configuration under **Units & Barcodes** and **Pricing**.
15. After a new Product is saved, Merchant Web may immediately guide an authorised user into a separate **Opening Inventory** operation. This must remain stock-neutral until the inventory command is explicitly submitted. The guided operation should capture Branch, opening quantity, verified cost per Stock UOM, business date/time and reference/evidence as applicable. Opening quantity and cost must post through the governed inventory/valuation authority, not a catalogue `cost_price` field, and must preserve deterministic historical COGS, auditability and retry idempotency.

# 2. Shared commerce core

Mobile, web, WhatsApp and AI must consume shared governed capabilities.

The shared core owns at minimum:

- Merchant
- Branch
- Staff and permissions
- Register/device
- Shift
- Product/category
- SKU/barcode
- UOM and conversion
- Pricing
- Inventory/stock ledger
- Customer
- Cart/order
- Sale
- Payment
- Return/refund
- Fulfilment
- Receipt
- Reporting dimensions
- WhatsApp transaction linkage
- AI-accessible governed services

Shared business rules belong in the domain/service layer rather than being duplicated in clients.

# 3. Approved mobile information architecture

## Home

Home is an operational dashboard, not a menu-card dump. It should show active merchant/branch context, today sales, orders, amount collected, expenses, quick actions, needs-attention items, low stock, pending WhatsApp orders, payment verification issues, pending stock transfers, shift state and recent activity.

Primary action: **New Sale**.

## Sell

Sell is the main POS surface. Support:

- search by product name, SKU or barcode;
- barcode scanning;
- availability;
- UOM selection;
- quantity;
- customer;
- controlled discounts/price overrides;
- cart;
- hold/resume;
- checkout;
- configured payment methods;
- split payment where enabled;
- merchant-governed partial payment and pay-later where enabled;
- merchant-governed manual non-cash payment confirmation authority;
- receipt actions.

On phone, the primary POS flow is explicitly staged:

> Products -> Cart -> Payment

Rules:

1. Products, Cart and Payment are separate phone steps/screens. Do not place the full cart or payment form beneath a long product catalogue.
2. The product catalogue defaults to a tile/grid view. A compact list view may be offered as an explicit toggle.
3. Large catalogues must use bounded paging or equivalent virtualised incremental loading so a merchant is not forced through one unbounded 100+ item scroll.
4. Search and barcode entry remain available from the Products step and must work across the catalogue, not merely the visible page.
5. The Cart shows product-line count separately from transaction quantity; do not label fractional transaction quantity as a fractional number of “items”.
6. Cart quantity must be directly editable by typing and may also provide plus/minus controls. Both paths must enforce the same UOM fractional policy, stock availability and price/conversion rules.
7. Moving from Cart to Payment must revalidate governed branch stock, current price and UOM conversion before a checkout draft is committed.
8. Payment remains a distinct step after the cart is accepted. Completing payment must revalidate server-side transactional invariants before payment and stock effects are committed.
9. Split payment, partial settlement and pay-later are merchant policy, not client hard-coding. Mobile and web must consume the same governed payment settings.
10. `amount_paid` is the sum of confirmed allocations. An order is `paid` only when confirmed allocations cover the governed invoice amount; any remainder stays an explicit outstanding balance.
11. Cash is cashier-confirmed physical drawer tender. Manual bank-transfer and terminal confirmation authority is merchant-configurable and must still preserve Branch access plus the configured payment capability boundary.
12. A branch change invalidates stale Product/Cart/Payment context safely.
13. Tablet or desktop layouts may use a denser split-screen treatment where appropriate, but do not force that pattern onto small Android phones.

After successful completion, support fast continuation, normally **New Sale**.

## Orders

Orders is a unified order surface. POS, WhatsApp, merchant-created orders and future storefront/API orders use one order model with `source` as a dimension. Do not create isolated order engines per channel.

Order-line rules:

1. Every order must expose its line items for review, including finalised orders.
2. Finalised/posting-affected order lines are historical snapshots and are read-only.
3. Draft order edits must go through a governed server/domain command; clients must not write order-item rows directly.
4. A draft edit must preserve branch authority, capability checks, current UOM/price validation and audit history.
5. Once payment, financial-document or inventory activity exists, order lines must not be silently rewritten as if they were still an untouched draft.
6. An unwanted commercially untouched unpaid POS draft may be deleted only through an audited soft-delete command. A draft with payment, stock or financial-document effects is not eligible for deletion.
7. Soft-deleted drafts and ordinary active drafts must not inflate completed-sales or commercial-performance reporting. Reports must intentionally select the governed lifecycle states they measure.
8. Sale returns are quantity- and line-aware. Returning a sale never implies that every originally sold line or quantity is returned; track sold, already-returned and remaining returnable quantity per line.
9. A partial return preserves the original sale and payment history, restores only the approved returned stock quantity using the historical UOM snapshot, and leaves any remaining quantity available for later governed return where policy allows.

## Customer identity and selling context

Customer identity is shared commerce truth across POS, merchant web, WhatsApp and reporting. Walk-in sales are supported, but SellerTray must not force every POS transaction into a walk-in customer when the merchant needs customer-level history or outstanding-balance tracking.

Rules:

1. Sell defaults to **Walk-in Customer** but the cashier may search and select an existing Customer before checkout.
2. The cashier may create a new Customer in selling context using merchant-facing identity fields; the committed sale/order must immediately reference that shared Customer.
3. An explicitly selected Customer ID wins over name/phone matching. Clients must not recreate a selected WhatsApp Customer as a separate manual/POS Customer.
4. New name/phone entry may reuse one unambiguous existing Customer with the same canonical phone identity. If multiple records match, fail closed and require explicit selection rather than guessing or silently merging history.
5. Phone comparison may normalise superficial formatting such as an optional leading `+`; do not invent country-code transformations or assume `080...` and `234...` are the same identity without an explicit governed rule.
6. POS and WhatsApp must converge on one Customer record. When a POS-created phone later becomes a WhatsApp sender, preserve the existing Customer ID and history rather than creating channel-specific duplicates.
7. Customer choice is part of the sale snapshot and must survive idempotent retry and offline replay. A branch change or completed/cleared sale must invalidate stale customer context safely.
8. Customer-linked orders, payments, invoices/receipts and outstanding amounts must remain attributable to that Customer so merchant web can support customer history, receivables and balance follow-up. Walk-in sales remain intentionally unassigned to a named Customer.
9. Do not expose direct customer-table writes from mobile clients. Customer creation/reuse and identity convergence belong behind governed server/domain commands.
10. **Customer phone number is optional** for named Customer creation in Merchant Web and Mobile POS. Require a name; validate phone only when supplied. Name-only customers remain distinct, may share display names without being merged, and must retain stable Customer IDs through POS, receivables, history, retries and offline replay.
11. Reserved technical Customer identities (such as `manual:unlinked:<uuid>` and `pos:walk-in`) are internal linkage values, not phone numbers or WhatsApp contact details. Never display, print, export or send them as customer contact fields on Orders, invoices, receipts, documents or reports; show `No phone saved` or omit the phone. Do not invent a phone, merge by name alone or link WhatsApp without a verified canonical contact identity.
12. Existing real phone/WhatsApp identity matching and WhatsApp/manual order contact requirements remain unchanged. Presentation rules must be consistent on Mobile, Merchant Web, printing and financial document generation, including 58/80mm receipts.

## Inventory

Mobile inventory is operational: stock lookup, branch availability, governed purchase receiving, transfers, stock count, controlled adjustment, low stock and movement history.

Operational reference rules:

1. SellerTray generates a unique operational reference by default on every user-created operational transaction that needs a business reference, including stock adjustments, purchase receipts, stock counts, stock transfers, cash in, cash out and expenses.
2. The generated reference remains editable and may be replaced with a meaningful external reference, such as a supplier delivery note, voucher, receipt, count sheet or other source document, where that improves traceability.
3. Apply the same generated-by-default rule across mobile and web surfaces that create the same governed transaction; do not require blank/manual-only reference entry on one channel while another channel generates it.
4. User-facing business references are not substitutes for internal idempotency keys; preserve both concepts where retry safety requires them.
5. Reusing a reference according to the governed retry contract must not duplicate stock, cash or payment effects.

Reason rules:

1. Stock adjustment reason entry should use a governed merchant-facing reason vocabulary rather than unrestricted free text by default.
2. Add an “Other approved …” reason only where the workflow genuinely needs it; do not let clients invent internal reason codes.
3. Cancellation/explanation workflows may still require a concise free-text explanation where the audit trail needs human context.

Receiving rules:

1. Do not expose a generic mobile **Receive Stock** action that can bypass purchasing or transfer authority.
2. Supplier-delivered stock enters a Branch through the governed Purchase Order/Purchase Receiving flow and only for physically received quantities.
3. Stock sent from another Branch enters through the governed Stock Transfer receipt flow.
4. Purchase receiving is management/procurement authority; do not grant it to Staff merely because they can view or operate ordinary inventory tasks.
5. Controlled stock adjustment remains available only for governed correction scenarios and must not be used as a substitute for purchasing or Branch transfer.

## More

Place secondary capabilities here according to permission: Customers, Suppliers where appropriate, Expenses, Cash & Shift, WhatsApp, Returns, Held Sales, Reports, AI Assistant, Transfers, Devices & Printers, Feedback, Profile, Settings and Sync Status.

Navigation must be capability-aware; do not show actions merely to fail after tap.

## Feedback

SellerTray feedback is tied to authenticated business membership and is part of the product quality loop, not a separate anonymous truth store.

Rules:

1. Mobile must be able to tell whether the signed-in user has submitted feedback for the current business, including submission count and latest submission time where available.
2. A user may submit feedback again later; do not lock the user permanently after the first response.
3. Feedback may carry merchant-facing type, optional rating, message, Branch context, app/platform context and submission timestamp.
4. Feedback access is tenant-isolated. A user cannot inspect or submit feedback for a business they do not belong to.
5. Merchant Web provides an Owner/Manager management dashboard showing participation, who has or has not submitted, ratings and recent submissions for that business.
6. Staff do not gain management-dashboard access merely because they may submit feedback from mobile.
7. Do not create a separate feedback identity system; use the authenticated SellerTray user and tenant membership.

# 4. Professional UX rules

Use a coherent SellerTray design system rather than one-off screen patterns.

Standardise typography, spacing, touch targets, buttons, cards, forms, sheets/modals, search, dropdowns, date/period controls, status badges, confirmation patterns, empty/loading/error/offline/success states.

Rules:

1. Design for small Android devices first.
2. Core selling actions must remain obvious and low-friction.
3. Keep branch context visible whenever it affects data or transactions.
4. Use merchant-facing language only. Do not expose phase names, code names, schema jargon, implementation notes or internal project terminology in user-facing labels/comments/explainers.
5. Reuse shared components where behaviour is equivalent.
6. Error messages must explain what happened and the next safe action.
7. Merchants should not need to understand ledger, conversion, sync or payment internals.
8. Appearance uses a persisted font-size slider rather than only fixed Small/Large choices. The preference must apply consistently across appropriate SellerTray mobile text surfaces through a shared typography primitive or equivalent central mechanism; do not implement screen-specific font scaling that drifts between Home, Sell, Orders, Inventory and More.
9. Font scaling must preserve usable layouts and touch targets; it changes readable text sizing, not business logic or transaction truth.

### Brand identity authority

1. The SellerTray logo version currently used by the Admin Portal is the approved brand authority. Admin Web, Merchant Web and Mobile must use that same approved logo asset/version rather than redraw, approximate, generate initials for, or independently fork the SellerTray mark.
2. Browser favicons, Mobile launcher/adaptive icons and splash branding must use the same approved SellerTray v2 icon family used by the Admin Portal. A later approved brand update must be applied coherently across Admin Web, Merchant Web and Mobile rather than changed on only one surface.
3. Brand asset differences required only by technical format, size or platform packaging may be derived from the approved source artwork, but must preserve the same visual identity and must not create a new logo variant.

# 5. Branch invariants

Branch awareness is foundational.

Conceptual hierarchy:

> Merchant -> Branch -> Register/Device -> Shift -> User

Inventory hierarchy:

> Merchant -> Branch -> Stock Location

Branch-sensitive areas include sales, orders, stock, transfers, purchasing/receiving, shifts, expenses, WhatsApp fulfilment, pricing where enabled, devices/printers, reporting and permissions.

Rules:

1. A user cannot transact against an inaccessible branch.
2. Active branch must be explicit on operational screens.
3. Multi-branch users may switch only among permitted branches.
4. Branch switching must invalidate stale cart/register/stock/payment context safely.
5. Branch attribution should be captured on the transaction, not reconstructed later when avoidable.
6. Consolidated multi-branch analysis primarily belongs on web.

# 6. UOM invariants

UOM is foundational and must be shared by products, selling, purchasing, inventory, WhatsApp and reporting.

Every stock-managed product has exactly one **Stock UOM**. Alternate UOMs require explicit conversion factors.

Example:

- Bottle = 1
- Pack = 12 Bottles
- Crate = 24 Bottles

Rules:

1. Inventory ledger quantities are stored in Stock UOM.
2. Transaction lines preserve selected UOM, transaction quantity, conversion factor used and resulting stock quantity.
3. A product-UOM explicitly configured selling price always takes priority (including zero). Only where a unit has no specific selling price (`selling_price IS NULL`), derive its effective selling price from the current configured Stock UOM selling price multiplied by the product-specific conversion factor, rounded to currency precision. Derived prices are not stored as explicit UOM overrides. All POS/offline/barcode/WhatsApp applicable selling paths must obey the shared server authority, with historical order prices and inventory quantities unchanged.
4. Purchase UOM may differ from Selling UOM.
5. Barcode may resolve Product + UOM.
6. Fractional quantity is permitted only where product/UOM policy allows it.
7. Historical conversion factors used by posted transactions must remain auditable; do not silently reinterpret history after conversion changes.
8. Branch stock is one quantity truth in Stock UOM, not unrelated balances per alternate UOM.
9. Business UOM names are governed tenant-scoped masters. Mobile and Web select the same active Business UOM records; clients must not maintain separate unit vocabularies.
10. Creating a Business UOM defines a reusable unit name only. It does not create stock, a conversion factor or a universal relationship between units.
11. Product Stock UOM and alternate product UOM configuration must resolve to the active Business UOM vocabulary. Product-specific conversion remains authoritative for that Product.

# 7. Inventory invariants

Inventory must be ledger-driven rather than maintained only as a mutable current quantity.

Stock movements include at minimum: sale, sale return, purchase receipt, stock adjustment, stock count reconciliation, transfer out, transfer in, damaged/expired stock where supported and opening stock.

Every movement should preserve Product, Stock UOM quantity, Branch/Location, business timestamp, source/reference, user/system actor and reason where required.

Rules:

1. Never silently overwrite stock from a count.
2. Stock count flow is Start Count -> Capture -> Review Variance -> Authorised Apply.
3. Sale reduces stock exactly once.
4. Return restores stock only according to approved return state/policy and only for the approved returned line quantities.
5. Transfer out and transfer receipt must remain auditable and duplicate-safe.
6. Retried requests must not duplicate stock effects.
7. A Purchase Order does not create on-hand stock. It records procurement intent for a specific branch.
8. Purchase stock enters inventory only when a physical receipt is posted for that Purchase Order. Partial receipts post only the physically received quantity.
9. Stock needed by another branch must be received against that branch’s Purchase Order or moved through a governed Stock Transfer after receipt; do not create global phantom stock from placing a purchase.
10. Generic direct stock receipt must not bypass Purchase Receiving or Stock Transfer receiving.
11. Cost-aware stock adjustment uses one shared atomic command. Decreases consume the existing cost composition without extra cost entry. A positive correction may attach verified Stock-UOM cost and source evidence in that same posting if the actor has cost-management authority; if evidence is absent, the inbound quantity remains explicitly unvalued and is available for authorised Merchant Web reconciliation. Do not infer its cost from sales price or current average, and never mutate the posted stock ledger when adding historical evidence. Existing mobile versions must remain compatible and do not gain cost privilege from ordinary stock-edit authority.

# 8. WhatsApp preservation and unification

Do not discard or rebuild the existing WhatsApp investment as a separate product.

Existing/current capabilities around webhook/conversation intake, catalogue, customers, order capture, payments, notifications, receipts and delivery should migrate to the shared commerce core.

Target flow:

> WhatsApp conversation -> Customer -> Product/UOM -> Branch availability -> Shared cart/order -> Payment -> Fulfilment -> Receipt/status

Rules:

1. WhatsApp orders appear in the same Orders model as POS and merchant-created orders.
2. Preserve `source = WhatsApp` for filtering/reporting.
3. Merchant can take over an AI-generated or WhatsApp-generated order.
4. UOM and branch stock checks use the same shared services as POS.
5. Shared commerce changes require WhatsApp regression tests.

# 9. Payments, cash, expenses and tax

Use one governed payment model across channels. Preserve idempotency and external references so retries cannot duplicate effects.

Support configured methods such as cash, transfer, physical card terminal, Paystack, Flutterwave and other approved methods. Split or partial payment must follow merchant policy.

Payment/verification state must be explicit. A pending transfer is not equivalent to paid.

Cashier flow:

> Open Shift -> Operate -> Cash Movements/Expenses -> Close Shift -> Reconcile

Track opening cash, cash sales, cashier expenses, typed cash in/out, expected cash, declared cash, variance and explanation/manager review where required.

Payment and shift rules:

1. Payment-method configuration is merchant-level, but in-person availability is explicitly assigned per Branch. A method enabled for the business is not automatically valid for every Branch after explicit assignments exist.
2. Cash is the physical drawer method and is always reconciled as drawer cash. Confirmed bank-transfer, physical card-terminal and other non-cash settlements must never inflate expected physical drawer cash.
3. Opening a cashier shift snapshots the payment methods available for that Branch. Later configuration changes must not rewrite what the cashier was expected to reconcile for the already-open shift.
4. Every confirmed POS payment must be attributed immutably to the responsible open shift when one exists, preserving payment method, amount, currency, order/payment reference, operator and business timestamp.
5. Shift close shows cash and non-cash methods separately. Declared cash and cash variance apply only to physical drawer cash; non-cash methods reconcile by their confirmed transaction counts and amounts.
6. POS checkout may use only Cash or an enabled in-person method assigned to the active Branch. The server/domain command revalidates Branch authority and assignment before payment and stock effects commit.
7. Physical card terminals are merchant operational methods. Never advertise a physical terminal or drawer cash as a remote WhatsApp/customer payment option.
8. WhatsApp/customer-facing payment options remain limited to methods the remote customer can actually use, such as bank transfer, configured gateways, cash on delivery or pay on pickup as policy allows.
9. Merchant Web manages payment methods and Branch assignments; mobile performs the sale and shift reconciliation using the same governed payment truth.
10. Erroneous cash-in, cash-out or expense activity may be corrected only through an authorised governed correction command. Do not directly edit or delete posted cash-history rows.
11. User-facing **Edit** means supersede the original activity with an audited replacement; user-facing **Remove** means supersede it without a replacement. The original row and correction record remain immutable audit history.
12. Cash correction requires explicit correction authority, Branch authority, writable subscription state, an open shift and a human correction reason. Staff must not receive correction authority merely because they can record ordinary cash activity.
13. Correction commands must be idempotent and drawer totals/read models must use only effective non-superseded cash activity.
14. Closed shifts are historical evidence and are not reopened or rewritten by cash correction; use shift review/follow-up for historical discrepancies.
15. **Cash Out is typed business activity**, not one generic expense bucket. At minimum support **Bank Deposit** and **Owner Withdrawal** as distinct cash-out types.
16. A Bank Deposit reduces drawer cash but is not an operating expense. It must identify the governed Business bank account that received the funds so cash-to-bank movement is auditable.
17. An Owner Withdrawal reduces drawer cash but is not an operating expense. Keep it distinct from both Bank Deposit and Cashier Expense in reporting and shift review.
18. **Cashier Expense** means a cash expense paid from the cashier/open-shift drawer. It belongs to shift cash reconciliation and reduces expected physical drawer cash exactly once.
19. **Business Expense** is management-level expenditure available to Owner/Manager authority and may be funded from Cash, Bank or another approved governed funding source. A Bank-funded expense identifies the Business bank account used.
20. When a Business Expense is funded from an open cash drawer, the expense record and its cash effect must commit atomically/idempotently so the drawer is not reduced twice and the expense is not orphaned from its funding movement.
21. Bank Deposit, Owner Withdrawal, Cashier Expense and Business Expense are separate reporting classifications. Do not count transfers/withdrawals as operating expense or profit reduction unless their business classification actually represents an expense.
22. Cash & Shift detail must expose a governed sold-item summary for the shift, including Product/UOM, sold quantity, returned quantity where applicable, net quantity, sales value and authoritative historical cost/COGS/valuation status where available. Margin may be shown only when the underlying historical cost is authoritative.
23. Cash & Shift detail must also expose the shift transaction register with reference, time, Cashier, customer where applicable, source, payment state/method, subtotal, tax, total, paid and outstanding values supported by transaction truth.
24. Opening transaction items from Cash & Shift review should use an in-place drawer/modal/sheet rather than navigating away from the current shift context. Finalised line snapshots are read-only.

### Money Foundation implementation authority

The current governed Money Foundation implements the rules above with the following shared authority boundaries. Preserve these unless a later explicit product decision replaces them:

1. `sellertray_shift_cash_movements` remains the **single drawer ledger**. Do not create a second cash-balance ledger for Bank Deposit, Owner Withdrawal or Business Expense.
2. `sellertray_cash_movement_classifications` classifies effective drawer movements as `bank_deposit`, `owner_withdrawal` or cash-funded `business_expense` without changing the underlying drawer arithmetic.
3. `sellertray_business_expenses` is the immutable management-level Business Expense record. Cash-funded rows link atomically to exactly one governed shift expense movement; bank-funded rows have no drawer effect.
4. `record_sellertray_typed_cash_out(...)` is the governed typed Cash Out command. Bank Deposit requires an enabled same-Business bank-transfer account; Owner Withdrawal has no Business-bank destination.
5. `record_sellertray_business_expense(...)` is Owner/Manager authority, Branch-scoped, subscription-aware and idempotent. Bank funding requires an enabled same-Business bank account. Cash funding requires an open same-Branch drawer.
6. `money-operation` is the shared authenticated Edge Function gateway used by Mobile and Merchant Web for Money mutations. Clients must not write money tables directly.
7. Cash corrections preserve classification across replacement movements. A classified Bank Deposit or Owner Withdrawal cannot be corrected into an expense, and a cash-funded Business Expense cannot be corrected into a different movement class.
8. Mobile exposes typed Cash Out and capability-aware Owner/Manager Business Expense workflows under More. The current Mobile repository rejects new generic untyped Cash Out submissions and routes users to the typed workflow; the underlying historical RPC remains compatible with previously deployed activity.
9. Merchant Web exposes **Cash & Shifts** and **Business Expenses** as separate permanent entries under the **Money** navigation group. Cash & Shifts owns shift/drawer reconciliation; Business Expenses owns management-level operating expense records. Both consume the same governed Money Foundation and must not create separate financial truth.
10. `get_sellertray_business_expense_management_list(...)` reports Business Expenses only; Bank Deposits, Owner Withdrawals and ordinary Cashier Expenses must not inflate operating-expense totals.

### Tax governance

1. Tax is shared commerce truth and is **settings-governed**. If no tax configuration is active for the Business/transaction context, SellerTray must not calculate or add tax.
2. When tax is configured and active, authoritative server/domain calculation applies the tax to the sale/order total. Mobile, Merchant Web, WhatsApp and AI must not independently reimplement tax arithmetic as separate truth.
3. Posted/finalised transactions snapshot the tax basis, rate/configuration identity where applicable, tax amount and resulting total used at posting time so later settings changes do not rewrite history.
4. Tax display on a receipt/invoice is a separate merchant setting from tax calculation. A merchant may hide the tax breakdown from the printed receipt/invoice only where policy allows; hiding the line must never remove already-applicable tax from the commercial total.
5. Returns/refunds must reverse the corresponding historical tax for the approved returned quantity/value rather than applying today’s settings to rewrite the original tax history.
6. Reporting must distinguish subtotal/revenue basis, tax and gross transaction total as required so collected tax is not silently treated as ordinary sales revenue.

## Approved bank partnership and revenue-sharing direction (2026-12-10)

- Prioritise Kuda, ProvidusUnity and Moniepoint only for the current new merchant banking partnership initiative: low-cost invoice-specific transfer collection, direct bank verification and connected POS as applicable. Deprioritise new Monnify, Paystack, Flutterwave, Wema/ALATPay and NetPlus partnership development. Preserve existing Paystack and Flutterwave merchant payment functionality, historical payment references, and separate platform subscription billing.
- Bank-funded revenue sharing is approved as a commercial negotiation model: SellerTray may receive an agreed portion of the bank's own processing revenue or a bank-funded partnership commission, without increasing the merchant's agreed payment tariff solely to fund SellerTray's share. The bank remains responsible for regulated payment processing and direct merchant settlement; SellerTray must not hold or route merchant customer funds through its operating account.
- Preserve zero SellerTray percentage-of-sales/GMV charges to merchants. A bank-funded commission is distinct from a merchant-facing sales commission. No new merchant-facing flat payment surcharge, revenue-share percentage, minimum commitment or binding commercial agreement is approved by this decision alone.
- Actual bank tariff, revenue-share terms, merchant onboarding and authorisation, regulatory obligations, API access and settlement arrangements must be confirmed before activation. Keep any partnership commission accounting separate from merchant invoice settlement, customer balances, and existing subscription/usage billing.
- Integrate any approved provider through the existing shared payment core, preserving tenant and branch scope, verification and idempotency, partial-payment policy, audit history, and WhatsApp compatibility. This workstream does not supersede ongoing release corrections or authorise production changes.

The new bank-partnership implementation follows C2 release qualification; this policy is not a release prerequisite or authority to activate a new provider.

# 10. Bluetooth printing and hardware

Android mobile printing should support Bluetooth ESC/POS, initially 58mm and 80mm.

Support discovery/pairing, default printer, test print, device/register assignment, auto-print where configured and reprint.

Receipt copy rules:

1. Each printer has a governed receipt-copy profile. Existing printers default to one **Customer Copy** so configuration changes remain backward compatible.
2. A merchant may configure multiple physical copies, with standard types including Customer, Store, Audit, Accounts, Dispatch and Production, plus a Custom type with a merchant-facing label.
3. The configured copy order determines physical print order. Each copy prints the same commercial receipt truth with its configured copy heading; copies must never create duplicate orders, payments, stock effects or financial documents.
4. Copy configuration is management/device authority and is shared merchant truth, not an ungoverned device-local preference. Mobile may expose lightweight configuration to authorised Owners/Managers; Merchant Web remains the richer management surface.
5. Every print attempt snapshots the copy profile and merchant footer used at request time so later configuration changes do not rewrite historical print evidence.
6. A reprint is an explicit audited print attempt and must never replay the sale. Printing failure must never roll back or replay the completed commercial transaction.
7. Merchant receipt footer and SellerTray platform attribution are separate concepts. Do not hard-code ProcessEdge Solutions Limited into merchant receipt content. Thermal output must use printer-safe text and must not expose internal customer sentinels such as `pos:walk-in`.
8. Test prints remain distinct from commercial receipt copies and may identify SellerTray for device verification.

9. Initial Branch setup must allow an authorised Owner/Manager to create a register, assign/configure a Bluetooth printer and receipt-copy profile, and complete a real hardware test print **before** subscription activation; these preparation writes must not unlock selling, shifts, payments or stock posting.
10. ProcessEdge field installers must use a distinct Branch/appointment-scoped, time-limited, audited setup permission with verified Admin capability and AAL2. Never impersonate merchants or bypass tenant/device checks.
11. New setup readiness must link canonical same-Branch register/printer and successful test-print evidence **before** readiness, plus signed equipment handover; historical readiness evidence is immutable. Early appointment completion requires approved recorded exception or rescheduling evidence.

12. A purchased setup Branch may still have `branches.is_active=false` before merchant activation. During genuine pre-C2 Business preparation, an authorised merchant Owner/Manager with device capability may configure registers, printers and print test receipts **only** when the Branch appears on a purchased `branch_setup` line. This setup-only allowance must not modify `sellertray_user_can_operate_branch`, expose an inactive Branch in operational POS/stock/payments, permit commercial receipts or apply to other tenants/retired/suspended Businesses.
13. Merchant Web Branch management and Mobile's dedicated Printer workspace must expose the scoped setup Branch and its devices without switching the app-wide operational Branch. Server-verified native test-print success is required before new readiness; a checked form box cannot substitute for the print-job state. Early appointment completion is an explicit, audited override reason; no invisible advance completion.

Critical invariant:

> A successful sale must never be rolled back because receipt printing failed.

Reprinting must never duplicate the business transaction.

# 11. Reporting

Mobile reporting is concise and operational. Web hosts the full Report Center.

Shared report dimensions should include as applicable: period, branch, staff, product, category, customer, payment method and source channel.

Web reporting should cover sales, inventory, stock movement/valuation, low/out-of-stock, cash/shift, cashier and Business expenses, customers, staff, branch performance, profitability, tax and WhatsApp performance as approved.

Report totals must reconcile to underlying transactions; UOM quantity reporting must normalise correctly where aggregation requires it.

Draft and audit-deleted draft orders are operational work-in-progress, not completed commercial truth. Sales/performance reports must exclude them unless a specific report is explicitly designed to analyse drafts.

## ProcessEdge Business Dashboard (approved 2026-10-21)

Admin Overview is the ProcessEdge Business Dashboard; Platform Operations owns technical/service health. Business KPIs, equal prior-period comparisons, growth/adoption, deterministic actionable insights and bounded merchant-attention reads must be calculated server-side from governed commercial and reporting facts. Browser rendering must not download the merchant estate to reconstruct business KPIs.

Keep ProcessEdge collections, commercial order value, recognised revenue, merchant GMV and platform usage distinct. Never aggregate currencies without approved FX authority. Completed, non-deleted orders measure merchant sales; identify the period timestamp and disclose gross/tax/return treatment. Activation uses governed activation events, not registration or legacy trial dates. Disclose incomplete legacy coverage rather than label partial collections as total revenue. Run-rate, profit, guarantee/refund exposure and installment aging require their own approved authority; do not invent policy.

The bounded dashboard foundation may precede trial-compatibility retirement as an additive read-only slice. Preserve the controlled real commercial lifecycle acceptance gate before retiring compatibility. Keep legacy trial UI unreachable and remove internal phase terminology from active Admin copy. Drill-down should lead to Merchants and governed Billing & Commercial, without creating a second commercial or access engine.

# 12. AI governance

AI is an operational assistant, not an unrestricted database writer.

AI reads/acts through governed SellerTray capabilities and must respect merchant, branch, role, pricing, payment and inventory policies.

Potential AI surfaces include WhatsApp order understanding, Product/UOM resolution, alternatives, availability, merchant sales questions, stock questions, branch comparisons, reorder recommendations, customer reactivation and anomaly summaries.

Do not let AI bypass normal permissions or manipulate business data directly.

# 13. Offline and sync

Offline capability should be added without creating a second business model.

Target offline support includes cached catalogue/pricing/customer context, offline cash sale where allowed, local receipt printing, sync queue, idempotency/duplicate prevention, conflict policy and user-visible sync state.

Operations requiring live verification can remain online-only.

# 14. Permissions

Prefer capability-based authorisation underneath understandable business roles.

### Role naming and compatibility

SellerTray merchant-facing team roles are **Owner**, **Manager** and **Cashier**. The existing internal/database compatibility role value `staff` may remain where changing it would create unnecessary migration or API risk, but merchant-facing invitation, team-management, receipt/operator and permission UI should label that operational role **Cashier**. Do not create a second authority model merely to rename the internal value; `staff` and merchant-facing Cashier refer to the same governed operational role unless a later explicit decision changes the role model.

Example capabilities:

- can_adjust_stock
- can_change_price
- can_give_discount
- can_view_profit
- can_refund_sale
- can_correct_cash_movement
- can_manage_purchasing
- can_close_shift

Rules:

1. Enforce permissions server/domain-side, not only by hiding UI.
2. Test read and write/action separately.
3. Branch scope and capability scope must both pass.
4. Preserve appropriate historical read/audit access when current operational authority changes.
5. Do not infer management authority from a neighbouring operational capability; for example, ordinary stock operation does not imply purchase receiving and ordinary cash entry does not imply cash correction.

### ProcessEdge staff and installers

ProcessEdge staff must have separate authenticated internal accounts and role-based capabilities, not merchant Team membership. **Setup Installer** is an approved narrow role for assigned Branch appointments, with MFA, appointment scope, revoked-access enforcement and immutable device/handover evidence. It may prepare registers and printers and perform test printing before merchant activation, without gaining selling, stock, payment, subscription or legal acceptance rights. Admin manages staff identity and assignment; Mobile supports assigned installation work; Shared Core verifies permissions. See `ADMIN_CAPABILITIES.md` and `ONBOARDING_ACTIVATION.md`.

# 15. Approved implementation phases

Use this order unless an explicit later decision changes it:

## Phase 1 — Mobile UX shell

New app shell, design system, Home, Sell, Orders, Inventory, More, branch switcher, notifications, capability-aware navigation and loading/error/empty/offline states.

## Phase 2 — Shared commerce foundation

Merchant, Branch, Staff/capabilities, Product/category, SKU/barcode, UOM/conversion/pricing, Customer, Order/Sale, Payment, source channel and stock ledger.

## Phase 3 — Mobile POS

Search/grid, barcode, UOM, cart, customer, pricing/discount policy, hold/resume, checkout, payment methods, split payment where enabled, receipt, sale history and reprint.

## Phase 4 — Inventory

Branch stock, ledger, governed purchase receiving, adjustments, returns impact, transfers, counts, low stock, movement history and UOM conversion integrity.

## Phase 5 — Branch + cashier operations

Branch assignment/switching, register/device, opening shift, expenses, cash movements, governed correction, expected cash, closing shift, variance, manager review and permission boundaries.

## Phase 6 — Bluetooth/device layer

Bluetooth ESC/POS, discovery/pairing, 58/80mm rendering, default/test/auto/reprint, scanner support and device/register association.

## Phase 7 — WhatsApp unification

Connect current WhatsApp functionality to the shared customer, Product/UOM, branch availability, cart/order, pricing, payment, fulfilment, receipt, delivery and reporting model.

## Phase 8 — Merchant Web V1

Overview, Sales, Orders, Products, Categories, Units, UOM, Pricing, Inventory, Customers, Branches, Cashiers/Managers, Payments, Cash, Business Expenses, WhatsApp, tenant feedback review and Settings.

## Phase 9 — Purchasing

Suppliers, Purchase Orders, Purchase UOM, receiving, supplier payment/outstanding state as approved and purchase history, feeding the same stock ledger.

## Phase 10 — Report Center

Focused mobile reports plus full web reports on shared dimensions.

## Phase 11 — AI

Governed selling and merchant AI on reliable shared data/services.

## Phase 12 — Offline reliability

Robust offline operation, queueing, sync, idempotency, conflicts and visible status.

Do not casually reorder foundation phases because a UI shortcut is easier. Earlier bounded work is acceptable only when it does not create a second model that later must be discarded.

# 16. Agent implementation workflow

For every SellerTray task:

1. **Re-anchor** — identify phase, surface (mobile/web/shared), approved behaviour to preserve, and branch/UOM/stock/payment/WhatsApp implications.
2. **Inspect before editing** — inspect current code, schema, tests, APIs and integrations. Do not duplicate an implementation because it was not immediately visible.
3. **Bound the slice** — prefer one reviewable business outcome; avoid unrelated cleanup.
4. **Protect invariants** — merchant isolation, branch scope, capability scope, UOM integrity, stock ledger integrity, payment idempotency, WhatsApp compatibility and auditability.
5. **Implement shared behaviour once** — put cross-channel rules in shared/domain services.
6. **Verify** — focused tests plus relevant regression tests. A change without verification is incomplete.
7. **Report accurately** — state what changed, what was preserved, tests run/results, migration/build/deployment requirements, limitations and the next bounded milestone. Never report planned work as completed.

## Environment and resource economy — approved 04/11/2026

Read and apply the normative `ENVIRONMENTS_RESOURCES.md` whenever SellerTray work might incur Vercel previews, Android/Expo native builds, hosted Supabase branches/databases, remote migrations, third-party AI/WhatsApp/payment calls or other rate-limited resources. Run exactly two persistent logical environments: Production remains live for Tandar and all real merchants, Test/Staging hosts synthetic merchants only. Keep unaffected/reusable UI deployment artefacts and exact-SHA previews; create intentional one-per-surface acceptance previews using distinct approved preview branches rather than every feature push. Prefer cheap offline/source/CI checks before any browser, hosted, physical or billable test. Require explicit cost approval for any new paid instance, and never bypass OA5/C2 release gates merely to save quota.

## Live merchant protection and dedicated QA merchants — approved 04/11/2026

SellerTray mobile operational testing, OA5 installation/activation acceptance and C2 lifecycle testing must use **dedicated synthetic test merchants**, test staff, and test Branches in a **separate verified non-production Supabase Test/Staging environment**. Real merchants (including Tandar Oil Solutions) must continue using the existing production-bound mobile app for day-to-day sales, stock, orders, receipts and payments without interruption.

1. Do not run destructive/onboarding/activation/installer/payment/printer QA against a production merchant, even when that merchant volunteers to test. Keep production-bound Build 47 separate from any new staging-bound QA APK and do not treat an existing production-bound APK as a staging build.
2. A Test/Staging merchant is created afresh with synthetic stock, customers, commercial obligations, Branches, roles, registers, transactions and verified test-only AAL2 staff identities. Do not clone production merchant data, auth accounts, Meta/WhatsApp connections, payment credentials, financial records or secrets into staging.
3. Configure separate QA Mobile, Merchant Web and Admin Web targets and independently verify the exact compiled APK endpoint, build SHA, auth redirects, permissions, payment sandbox, email/push sinks, printers and no external live WhatsApp/merchant notification delivery. **Android Test/Staging builds must use a distinct application identifier (`ng.processedge.sellertray.qa`) and visible `SellerTray QA` identity, with separately registered QA Firebase/FCM configuration and no production app-link claiming.** Verify the generated APK identity before distribution so a QA install cannot replace the live SellerTray installation. `apps/mobile/app.config.js` is fail-closed under `SELLERTRAY_APP_VARIANT=qa-staging`; the existing `qa` EAS profile remains production-bound legacy and is not approved for isolated test merchants. No QA client may silently fall back to the production API.
4. Preserve realistic test cases for Owner/Manager/Cashier and ProcessEdge Installer, multi-Branch tenant isolation, POS and cash, offline/replay, UOM/inventory and receipt printing, partial/outstanding payments, agreement/settlement/setup lifecycle, and the future Branch subscription cutover. Test outcomes and immutable QA evidence must never be represented as production merchant records.
5. The existing Agreement Package Test project is only a *candidate* for permanent Test/Staging. Its divergent test-only migration ledger and dependent Vercel previews must be safely archived/reconciled, and the database may be rebuilt only after separate explicit destructive-change approval. Until a verified clean rebuild and reviewed environment attestation, the existing fail-closed QA guard remains in force.
6. New production release requires separate staged rollout approval and migration sequencing. OA5 acceptance remains a prerequisite for C2 runtime cutover. Existing production merchant use remains supported throughout staging preparation.

# 17. Required QA gates

Apply relevant gates to every slice.

## UX gate

Verify information architecture, primary action, branch context, loading/empty/error states, small-screen behaviour, business-facing labels and tap efficiency.

For Merchant Web, verify the approved navigation grouping, SellerTray identity, visible Business/Branch context, collapsible desktop navigation and slide-over/drawer navigation on narrow screens. Do not accept a horizontally scrolling full administration hierarchy as the responsive navigation solution.

For phone POS specifically, verify the Products -> Cart -> Payment stage separation, tile-default catalogue, scalable paging/loading, direct quantity entry, and that large catalogues do not require scrolling through the cart or payment UI.

Where adjustable font sizing is implemented, verify the persisted slider affects the appropriate SellerTray-wide text surfaces without breaking critical layouts.

## Permission gate

Verify representative allowed/denied read, allowed/denied write/action, branch isolation and multi-branch switching.

## UOM gate

Verify Business UOM master creation/selection where touched, Stock UOM, alternate conversion, UOM-specific price, UOM barcode where implemented, fractional policy, persisted conversion factor and correct stock impact. Verify unknown free-text unit names cannot bypass the governed master vocabulary.

## Inventory gate

Verify sale deduction, return restoration, purchase receiving, transfer, adjustment, stock count reconciliation, movement history and retry safety. Verify supplier stock cannot bypass Purchase Receiving and inter-Branch stock cannot bypass Stock Transfer.

## Payment gate

Verify success, pending verification, failure, retry/idempotency, split payment where applicable and refund/reference behaviour. For POS shifts, also verify Branch assignment, per-shift payment-method snapshot, separate cash/non-cash totals, drawer variance isolation, typed Cash Out, expense funding source, retry-safe payment attribution and governed cash correction without destructive history mutation.

## WhatsApp regression gate

When shared commerce changes, verify customer resolution, Product/UOM resolution where applicable, order creation, payment linkage, merchant takeover and receipt/status behaviour. Payment changes must also prove that in-person-only methods such as physical card terminals are never advertised as WhatsApp/customer payment options.

## Printing gate

Verify successful print, unavailable/failing printer after successful sale, reprint without duplication, configured copy headings/order, custom copy labels, merchant footer/platform attribution separation, printer-safe output, and 58/80mm where implemented. When tax is enabled, verify the merchant’s tax-display preference changes presentation only and not the posted total.

## Reporting gate

Verify filters/totals against source transactions, especially period, branch, source channel, UOM-normalised quantity, payment state, tax, expenses and returns/cancellations. Verify shift item summaries use authoritative historical COGS/valuation rather than current Product cost. Verify operational drafts and audit-deleted drafts do not inflate completed sales/performance totals.

## Offline gate

When offline is touched, verify local commit, queued sync, repeated sync, duplicate prevention, conflict outcome and user-visible sync status.

## Feedback gate

When feedback is touched, verify signed-in submission state, repeat submission, tenant isolation, Owner/Manager dashboard access and denial for unauthorised/non-member users.

# 18. Anti-divergence rules

1. Do not fork POS, WhatsApp, web and AI into separate commerce truth.
2. Do not duplicate UOM conversion logic in clients.
3. Do not let reporting invent business rules independently of transaction state.
4. Do not add a second payment model for a new channel.
5. Do not let offline create a parallel permanent database model.
6. Do not expose cross-tenant or cross-branch data for convenience.
7. Do not bypass server/domain validation because the UI already checked something.
8. Do not use generic direct stock receipt where purchasing or transfer receiving is the governed source.
9. Do not destructively edit posted cash history to correct a mistake.
10. Do not let clients invent Category/UOM master records implicitly from unknown Product-form text.
11. Do not classify Bank Deposit or Owner Withdrawal as operating expense merely because they reduce drawer cash.
12. Do not calculate tax independently in Mobile, Web, WhatsApp or AI when the shared commerce authority can govern it once.

# 19. Definition of done

A SellerTray implementation slice is complete only when:

- the approved business behaviour works end to end;
- mobile/web/WhatsApp/AI boundaries remain coherent;
- branch and permission rules are enforced;
- UOM and inventory effects are correct where relevant;
- payment and retry/idempotency rules are preserved;
- offline implications are handled where relevant;
- reporting implications are handled where relevant;
- user-facing language is merchant-facing;
- relevant tests pass;
- WhatsApp regressions are checked when shared commerce changed;
- migrations and deployment steps are documented;
- no known divergence from this governing skill remains unaddressed.

## 08/11/2026 — fixed OA5 hosted Test hostnames and fail-closed activation

The owner approved **Merchant Test = `https://test.sellertray.com`** and
**Admin Test = `https://test-admin.sellertray.com`**, independently of
Production `https://app.sellertray.com` and
`https://admin.sellertray.com`. Both approved Test hostnames have Cloudflare
DNS-only CNAME records to `cname.vercel-dns.com`; DNS correctness is **not**
application binding or deployment approval. No Test hostname may become a
production alias or be served by an unscoped Production Vercel deployment.
Only explicit surface-specific `qa-preview/merchant-*` and
`qa-preview/admin-*` branch bindings are allowed after hosted Test backend
attestation, protected Test credentials, historical Preview preservation and
custom-domain access protection are independently verified. Vercel Merchant
project password/SSO protection is currently disabled and Admin SSO excludes
custom domains; do not expose Test hostnames until reviewed Test-specific
protection applies. A Git branch must never be created solely to make a DNS
assignment succeed ahead of those stop gates.

Test Supabase remains the independent project `iukgsukdoowvnhlfmpml`;
Production `eujxswjspolugrzlsjnn` is never a QA fallback. Auth Test Site
URL `https://test.sellertray.com` and native redirect allowlist
`sellertray-qa://auth-confirm` and `sellertray-qa://reset-password`
were evidenced by owner screenshots. The Test Site URL is not yet
operationally hosted; email/SMTP settings, provider-side callbacks and
login-return functionality require independent verification. Do not claim
hosted Auth acceptance from screenshots or from a CNAME record.

A separately registered Firebase Test project `sellertray-test` and
Android app `ng.processedge.sellertray.qa` have owner screenshot proof,
and the downloaded QA Android client configuration passed exact identity
validation. Firebase Cloud Messaging HTTP v1 is enabled for Test, but
neither Android QA signing/Expo sender credentials nor actual Test push
delivery are accepted. The Expo credential wizard was exited without an
approved QA keystore. Keep mobile QA builds blocked until all backend,
provider, signing and credential gates pass.

# 21. Approved C2 commercial access and release policy (11 December 2026)

Owner explicitly approved policies A–D for candidate implementation and automated verification. These rules supersede earlier unresolved proposals. Current compatibility authority remains active until separate runtime cutover approval. No actual complimentary grant, permanent hosted reconstruction, hosted migration, Production deployment, Build49 replacement or Tandar modification is authorized by this decision.

## A — Controlled recovery after commercial expiry/suspension

- Deny new POS/WhatsApp orders, new sales, purchase orders/receipts, inventory adjustments/posting, opening shifts and operational expenses for commercially restricted Branches. Do not extend this restriction to independently entitled Branches.
- Preserve authorized historical records/reports and receipt reprint, renewal/billing, verified outstanding payment reconciliation, closure of existing shifts, closed-shift review including inactive Branches, safe cancellation of unposted transactions, verified existing supplier obligations, audited supplier payment reversals and historical inventory valuation correction without quantity mutation.
- Require persisted tenant/Branch/transaction identity, current user authorization and appropriate historical/operational scope and capability; no cross-Business/Branch escalation. Preserve audit, immutable financial/stock evidence and idempotent retry; no reversal of posted stock via unposted cancellation, no fabricated evidence, no new selling via recovery. Security-related suspensions, retired Businesses and revoked users must not be bypassed. Separate new open-shift cash corrections from historical review; retain operational access for new drawer mutations. Verified provider evidence must be preserved even when new operations are restricted, without bypassing payment verification.

## B — Independent Branch and shared Business management

- New operational actions use effective entitlement for their actual Branch plus action-specific user capability and Branch permission. Missing terms must not inherit another Branch's subscription. Transfers must enforce relevant source/destination authority.
- Shared products/UOM, customers, suppliers, Business profile/settings, staff and shared configuration use governed Business management authority, commercially eligible when at least one active eligible Branch has effective full entitlement (including valid existing provisional entitlement). This is a commercial prerequisite, not a grant of user authorization or feature/capability. All expired/restricted Branches means Business configuration read-only except separately authorized recovery, security, onboarding and renewal. Historical consolidated reports remain permission-scoped. Do not infer a default Branch or manufacture a Business-wide plan.
- Keep candidate and current authority clearly separate; no runtime activation by implementing a read projection or by CI.

## C — Time-bound Complimentary Access

- Specific Branch and existing published Plan Profile version; purposes testing, demonstration, promotion or commercial concession. Default 30 days; maximum 90 days per grant; extensions require separate explicit approval. No open-ended grants, automatic renewal, merchant self-activation or automatic paid conversion.
- Authorized platform administrator with MFA/AAL2 and scoped approval/revocation capability; record reason, purpose, start/end, actor, immutable event, idempotency and provenance. Reuse canonical Branch term lifecycle, overlap locks and resolver; no separate access flag or fictitious payment. Enforce expiry/revocation, preserve paid terms, agreements, applicable setup and equipment fees and existing obligations. Pending purchases require governed recovery; no silent replacement. Distinguish complimentary from paid revenue and conversions. No grants to real merchants under this implementation approval, including NLM and REV.
- Test only synthetic rollback/disposable fixtures until separate execution authorization. Any effective complimentary access must follow the shared Branch entitlement, roles, WhatsApp, AI and offline expiry rules.

## D — Installed Build49 compatibility and release sequence

- Build49 uses direct tenants profile updates; the candidate removes that obsolete ACL and uses the governed RPC. Coordinate next RPC-capable Mobile release and verified supported-client transition before enforcing restrictive migration in Production. Do not restore bypass, publish APK, force upgrade or change Build49 under this approval.
- Preserve current Production, Tandar, Auth and merchant records. Method B permanent Test reconstruction, isolated hosted deployment, Batch 6 activation, Batch 7 acceptance and Production release are separate evidence-based gates. Verify exact artifact and rollback path before requesting authorization. Reuse already verified rehearsals; no destructive or broad remote push.

## Operation-specific owner approval, 16 December 2026

The owner authorized controlled Method B reconstruction of existing SellerTray Agreement Package Test `iukgsukdoowvnhlfmpml` only. This supersedes the previous Test reconstruction hold for this operation. Reuse verified recovery evidence. Archive required historical evidence before replacing obsolete synthetic merchant records. Preserve historical Auth, Native v4, all recovery archives, Production, Tandar and Build 49. Verify current backup and rollback readiness, provider isolation, scheduler, ledger, reviewed execution path and maintenance controls before destructive work. Populate dedicated synthetic businesses, staff and Branches after reconstruction. Prioritize online acceptance and prepare the exact tested Merchant Web, Admin Web and QA mobile candidate. No live providers, Production deployment or Production cutover. No blanket reapproval required. Approval does not certify execution or waive OA4/OA5 acceptance. See `docs/qa/hosted-test-method-b-20261216.md`.

## Owner-approved service-specific isolation for the Method B rehearsal

For Test `iukgsukdoowvnhlfmpml` only, the owner replaced the blanket HTTPS block with verified service-specific controls for the rollback-only rehearsal. Record and verify the prior Test settings, disable Data API and Realtime, contain all Test Edge entry points and provider sends and callbacks, hold maintenance exclusivity, and verify transaction-scoped protection of historical Auth and Storage. Run the reviewed retirement SQL only after those checks pass and compare the protected state from a fresh session after rollback. Existing permanent authorization remains conditional on rehearsal success and verified protection across each migration commit boundary, or a qualified atomic execution path. Escalate failed safeguards. See `docs/qa/hosted-test-method-b-20261216.md`.

## Owner-approved clean synthetic Test baseline

For `iukgsukdoowvnhlfmpml` only, obsolete synthetic merchants, staff, administrators, transactions and Auth accounts may be removed. This supersedes earlier instructions to preserve those rows in hosted Test. Preserve the verified offline archives and historical evidence, Supabase-managed system schemas, infrastructure, platform configuration, Production, Tandar and Build 49. Qualify the exact 568-migration candidate and use a Test-bound execution path with verified scope, provider isolation and failure recovery. Use dedicated Test credentials and fresh synthetic personas, branches and operating records. Use sandbox or mocked providers and continue independent acceptance when an individual provider is unavailable. No new paid resources or Production cutover.


## 28 December 2026 — approved historical Preview archival substitution
The owner explicitly approved accepting the preserved original five Vercel Preview captures as historical archival evidence, subject to archive integrity verification, and retiring the dependency on continued live availability of those historical deployment IDs and reviewer links. Follow the authoritative implementation boundary in ENVIRONMENTS_RESOURCES.md. Do not confuse archived content with current hosted access, replace original artifacts, or weaken new Test preview protection, provider isolation, or OA4/OA5/C2 sequencing. Existing archival checksum evidence must be revalidated before closing the substituted historical dependency gate.
