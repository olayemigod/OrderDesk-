# Direct write surface census — verified baseline

Exact candidate `de37bfdff10807699e8bc3fcc25595e3c5542674`; Database CI 48803942930. 8 grant records, 12 write policies, 82 non-internal table triggers. Metadata only; this is not an effective attack-path proof. The grant rows below are pre-correction. Trigger rows are an inventory, not all individually accepted.

| Kind | Identity | Subject | Flags |
|---|---|---|---|
| CLIENT_WRITE_GRANT | public.merchant_conversation_reads | authenticated | kind=r,rls=true,forced=false,insert_table,update_table,delete |
| CLIENT_WRITE_GRANT | public.merchant_notification_reads | authenticated | kind=r,rls=true,forced=false,insert_table,update_table,delete |
| CLIENT_WRITE_GRANT | public.merchant_notifications | authenticated | kind=r,rls=true,forced=false,update_column_only |
| CLIENT_WRITE_GRANT | public.merchant_push_devices | authenticated | kind=r,rls=true,forced=false,insert_table,update_table,delete |
| CLIENT_WRITE_GRANT | public.sellertray_feedback | anon | kind=r,rls=true,forced=false,truncate |
| CLIENT_WRITE_GRANT | public.sellertray_feedback | authenticated | kind=r,rls=true,forced=false,insert_table,truncate |
| CLIENT_WRITE_GRANT | public.tenant_notification_settings | authenticated | kind=r,rls=true,forced=false,update_column_only |
| CLIENT_WRITE_GRANT | public.tenants | authenticated | kind=r,rls=true,forced=false,update_column_only |
| TABLE_TRIGGER | public.catalog_item_aliases / guard_subscription_catalog_aliases | public.guard_orderdesk_subscription_write() | enabled=O,type_bits=31,security_definer=false |
| TABLE_TRIGGER | public.catalog_items / advance_orderdesk_catalogue_onboarding | public.advance_orderdesk_catalogue_onboarding() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.catalog_items / capture_sellertray_product_activity | public.capture_sellertray_product_activity() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.catalog_items / guard_subscription_catalog_items | public.guard_orderdesk_subscription_write() | enabled=O,type_bits=31,security_definer=false |
| TABLE_TRIGGER | public.catalog_items / sync_sellertray_stock_uom_row | public.sync_sellertray_stock_uom_row() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.inventory_movements / prevent_sellertray_inventory_movement_delete | public.prevent_sellertray_inventory_movement_mutation() | enabled=O,type_bits=11,security_definer=false |
| TABLE_TRIGGER | public.inventory_movements / prevent_sellertray_inventory_movement_update | public.prevent_sellertray_inventory_movement_mutation() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.inventory_movements / rebuild_sellertray_inventory_valuation_after_movement | public.rebuild_sellertray_inventory_valuation_from_movement() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.inventory_movements / validate_sellertray_inventory_movement | public.validate_sellertray_inventory_movement() | enabled=O,type_bits=7,security_definer=false |
| TABLE_TRIGGER | public.merchant_notifications / apply_sellertray_merchant_notification_branch | public.apply_sellertray_merchant_notification_branch() | enabled=O,type_bits=23,security_definer=true |
| TABLE_TRIGGER | public.merchant_notifications / queue_sellertray_merchant_push_dispatches | public.queue_sellertray_merchant_push_dispatches() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.order_items / audit_sellertray_order_item_commercial_change | public.audit_sellertray_order_item_commercial_change() | enabled=O,type_bits=29,security_definer=true |
| TABLE_TRIGGER | public.order_items / guard_invoiced_order_items | public.guard_invoiced_order_items() | enabled=O,type_bits=31,security_definer=false |
| TABLE_TRIGGER | public.order_items / guard_subscription_order_items | public.guard_orderdesk_subscription_write() | enabled=O,type_bits=31,security_definer=false |
| TABLE_TRIGGER | public.order_items / queue_sellertray_order_item_catalogue_candidate | public.queue_sellertray_order_item_catalogue_candidate() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.order_items / refresh_sellertray_order_review_reasons | public.refresh_sellertray_order_review_reasons_trigger() | enabled=O,type_bits=29,security_definer=true |
| TABLE_TRIGGER | public.order_items / snapshot_sellertray_order_item_uom | public.snapshot_sellertray_order_item_uom() | enabled=O,type_bits=23,security_definer=false |
| TABLE_TRIGGER | public.order_items / sync_sellertray_order_total | public.sync_sellertray_order_total_from_items() | enabled=O,type_bits=29,security_definer=true |
| TABLE_TRIGGER | public.order_items / sync_sellertray_unpaid_invoice_after_item_change | public.sync_sellertray_unpaid_invoice_after_item_change() | enabled=O,type_bits=29,security_definer=true |
| TABLE_TRIGGER | public.order_payments / audit_sellertray_payment_outcome | public.audit_sellertray_payment_outcome() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.order_payments / capture_sellertray_shift_cash_sale | public.capture_sellertray_shift_cash_sale() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.order_payments / capture_sellertray_shift_payment | public.capture_sellertray_shift_payment() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.order_payments / guard_sellertray_payment_provider_mode | public.guard_sellertray_payment_provider_mode() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.order_payments / guard_sellertray_payment_transition | public.guard_sellertray_payment_transition() | enabled=O,type_bits=23,security_definer=true |
| TABLE_TRIGGER | public.order_payments / queue_sellertray_payment_merchant_notification | public.queue_sellertray_payment_merchant_notification() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.order_payments / snapshot_sellertray_payment_provider_mode | public.snapshot_sellertray_payment_provider_mode() | enabled=O,type_bits=7,security_definer=false |
| TABLE_TRIGGER | public.order_payments / sync_sellertray_order_payment_state | public.sync_sellertray_order_payment_state() | enabled=O,type_bits=29,security_definer=true |
| TABLE_TRIGGER | public.order_payments / zy_cancel_sellertray_competing_payment_attempts | public.cancel_sellertray_competing_payment_attempts() | enabled=O,type_bits=21,security_definer=true |
| TABLE_TRIGGER | public.order_payments / zz_queue_sellertray_payment_confirmation | public.queue_sellertray_payment_confirmation() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / apply_sellertray_order_branch | public.apply_sellertray_order_branch() | enabled=O,type_bits=23,security_definer=true |
| TABLE_TRIGGER | public.orders / audit_sellertray_order_status_transition | public.audit_sellertray_order_status_transition() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / guard_order_status_transition | public.guard_order_status_transition() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_fulfillment_policy | public.guard_sellertray_fulfillment_policy() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_offline_tax_context | public.guard_sellertray_offline_tax_context() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_order_public_id | public.guard_sellertray_order_public_id() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_order_return_projection | public.guard_sellertray_order_return_projection() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_payment_projection | public.guard_sellertray_payment_projection() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_pos_operator_snapshot | public.guard_sellertray_pos_operator_snapshot() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_receipt_cache | public.guard_sellertray_receipt_cache() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_sellertray_tax_snapshot | public.guard_sellertray_tax_snapshot() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.orders / guard_subscription_orders | public.guard_orderdesk_subscription_write() | enabled=O,type_bits=31,security_definer=false |
| TABLE_TRIGGER | public.orders / issue_sellertray_invoice_on_acceptance | public.issue_sellertray_invoice_on_acceptance() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / orders_record_ai_usage | public.record_orderdesk_ai_usage() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.orders / orders_snapshot_branch_name | public.snapshot_sellertray_order_branch_name() | enabled=O,type_bits=23,security_definer=true |
| TABLE_TRIGGER | public.orders / prevent_sellertray_deleted_draft_mutation | public.prevent_sellertray_deleted_draft_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.orders / queue_orderdesk_notification_on_create | public.queue_orderdesk_notification() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.orders / queue_orderdesk_notification_on_status | public.queue_orderdesk_notification() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / queue_sellertray_fulfillment_notification_on_status | public.queue_sellertray_fulfillment_notification() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / queue_sellertray_new_order_merchant_notification | public.queue_sellertray_new_order_merchant_notification() | enabled=O,type_bits=5,security_definer=false |
| TABLE_TRIGGER | public.orders / queue_sellertray_payment_gate_notification | public.queue_sellertray_payment_gate_notification() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / record_order_status_created | public.record_order_status_event() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.orders / record_order_status_transition | public.record_order_status_event() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.orders / set_sellertray_order_public_id | sellertray_private.assign_order_reference() | enabled=O,type_bits=7,security_definer=true |
| TABLE_TRIGGER | public.orders / void_sellertray_invoice_on_cancellation | public.void_sellertray_invoice_on_cancellation() | enabled=O,type_bits=17,security_definer=true |
| TABLE_TRIGGER | public.payment_refunds / capture_sellertray_shift_cash_refund | public.capture_sellertray_shift_cash_refund() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.payment_refunds / prevent_payment_refunds_update | public.prevent_sellertray_return_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sale_returns / enforce_sellertray_sale_return_authority | public.enforce_sellertray_sale_return_authority() | enabled=O,type_bits=7,security_definer=true |
| TABLE_TRIGGER | public.sale_returns / normalize_sale_return_settlement_compatibility | public.normalize_sale_return_settlement_compatibility() | enabled=O,type_bits=7,security_definer=false |
| TABLE_TRIGGER | public.sale_returns / prevent_sale_returns_update | public.prevent_sellertray_return_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_cash_shifts / guard_sellertray_cash_shift_history | public.guard_sellertray_cash_shift_history() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_cash_shifts / snapshot_sellertray_shift_payment_methods | public.snapshot_sellertray_shift_payment_methods() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.sellertray_inventory_cost_basis_evidence / prevent_sellertray_inventory_cost_basis_evidence_mutation | public.prevent_sellertray_inventory_cost_basis_evidence_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_inventory_cost_basis_evidence / rebuild_sellertray_inventory_valuation_after_cost_basis | public.rebuild_sellertray_inventory_valuation_from_cost_basis() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.sellertray_purchase_orders / guard_sellertray_purchase_cancellation_with_payment | public.guard_sellertray_purchase_cancellation_with_payment() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.sellertray_purchase_receipt_items / prevent_sellertray_purchase_receipt_cost_mutation | public.prevent_sellertray_purchase_receipt_cost_mutation() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.sellertray_purchase_receipt_items / rebuild_sellertray_inventory_valuation_after_receipt_item | public.rebuild_sellertray_inventory_valuation_from_receipt_item() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.sellertray_purchase_receipt_items / snapshot_sellertray_purchase_receipt_cost | public.snapshot_sellertray_purchase_receipt_cost() | enabled=O,type_bits=7,security_definer=true |
| TABLE_TRIGGER | public.sellertray_purchase_receipts / sellertray_purchase_receipts_management_guard | public.enforce_sellertray_purchase_receipt_management() | enabled=O,type_bits=7,security_definer=true |
| TABLE_TRIGGER | public.sellertray_shift_cash_movements / guard_sellertray_cash_movement_history | public.guard_sellertray_cash_movement_history() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_shift_cash_movements / resolve_sellertray_cash_expense_category | public.resolve_sellertray_cash_expense_category() | enabled=O,type_bits=7,security_definer=false |
| TABLE_TRIGGER | public.sellertray_shift_cash_refunds / prevent_sellertray_shift_cash_refunds_mutation | public.prevent_sellertray_cash_history_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_shift_cash_sales / prevent_sellertray_shift_cash_sales_mutation | public.prevent_sellertray_cash_history_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_supplier_payment_reversals / prevent_sellertray_supplier_payment_reversal_mutation | public.prevent_sellertray_supplier_payment_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.sellertray_supplier_payments / prevent_sellertray_supplier_payment_mutation | public.prevent_sellertray_supplier_payment_mutation() | enabled=O,type_bits=27,security_definer=false |
| TABLE_TRIGGER | public.tenant_notification_settings / guard_subscription_notification_settings | public.guard_orderdesk_subscription_write() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.tenants / ensure_orderdesk_notification_settings | public.ensure_orderdesk_notification_settings() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.tenants / ensure_orderdesk_subscription | public.ensure_orderdesk_subscription() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.tenants / ensure_sellertray_catalogue_master_defaults | public.ensure_sellertray_catalogue_master_defaults() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.tenants / ensure_sellertray_default_branch | public.ensure_sellertray_default_branch() | enabled=O,type_bits=5,security_definer=true |
| TABLE_TRIGGER | public.tenants / guard_sellertray_merchant_code | public.guard_sellertray_merchant_code() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.tenants / guard_sellertray_tenant_retirement | public.guard_sellertray_tenant_retirement() | enabled=O,type_bits=19,security_definer=false |
| TABLE_TRIGGER | public.tenants / touch_tenant_updated_at | public.touch_tenant_updated_at() | enabled=O,type_bits=19,security_definer=false |
| WRITE_POLICY | public.merchant_conversation_reads / merchant_conversation_reads_own | authenticated | cmd=*,permissive=true,using=true,with_check=true,predicate_names=sellertray_current_user_can_read_branch,uid |
| WRITE_POLICY | public.merchant_notification_reads / merchant_notification_reads_own | authenticated | cmd=*,permissive=true,using=true,with_check=true,predicate_names=and,any,exists,from,now,on,or,sellertray_current_user_can_access_notification_scope,uid,where |
| WRITE_POLICY | public.merchant_notifications / merchant_notifications_update_member | authenticated | cmd=w,permissive=true,using=true,with_check=true,predicate_names=and,any,exists,now,or,sellertray_current_user_can_access_notification_scope,uid,where |
| WRITE_POLICY | public.merchant_push_devices / merchant_push_devices_own | authenticated | cmd=*,permissive=true,using=true,with_check=true,predicate_names=uid |
| WRITE_POLICY | public.order_items / order_items_delete_member | authenticated | cmd=d,permissive=true,using=true,with_check=false,predicate_names=and,exists,sellertray_current_user_can_access_branch,where |
| WRITE_POLICY | public.order_items / order_items_insert_member | authenticated | cmd=a,permissive=true,using=false,with_check=true,predicate_names=and,exists,sellertray_current_user_can_access_branch,where |
| WRITE_POLICY | public.order_items / order_items_update_member | authenticated | cmd=w,permissive=true,using=true,with_check=true,predicate_names=and,exists,sellertray_current_user_can_access_branch,where |
| WRITE_POLICY | public.orders / orders_insert_member | authenticated | cmd=a,permissive=true,using=false,with_check=true,predicate_names=sellertray_current_user_can_access_branch |
| WRITE_POLICY | public.orders / orders_update_member | authenticated | cmd=w,permissive=true,using=true,with_check=true,predicate_names=sellertray_current_user_can_access_branch |
| WRITE_POLICY | public.sellertray_feedback / sellertray_feedback_insert_own | authenticated | cmd=a,permissive=true,using=false,with_check=true,predicate_names=and,exists,sellertray_current_user_can_read_branch,uid,where |
| WRITE_POLICY | public.tenant_notification_settings / tenant_notification_settings_update_owner_manager | authenticated | cmd=w,permissive=true,using=true,with_check=true,predicate_names=and,any,exists,uid,where |
| WRITE_POLICY | public.tenants / tenants_update_owner_manager | authenticated | cmd=w,permissive=true,using=true,with_check=true,predicate_names=and,any,exists,uid,where |
