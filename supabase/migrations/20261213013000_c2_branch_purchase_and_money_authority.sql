begin;

-- Apply the existing private candidate predicate only to new work.
-- Preserve exact receipt, cash and expense replays before the new checks.
do $patch$
declare
 spec record;
 body text;
begin
 for spec in select * from (values
  ('save_sellertray_purchase_order(uuid,uuid,uuid,uuid,text,date,text,jsonb)',
   'if p_purchase_order_id is null then','p_branch_id,v_user_id'),
  ('save_sellertray_purchase_order(uuid,uuid,uuid,uuid,text,date,text,jsonb)',
   'if v_po.status<>''draft'' then','v_po.branch_id,v_user_id'),
  ('place_sellertray_purchase_order(uuid,uuid)',
   'update public.sellertray_purchase_orders','v_po.branch_id,v_user_id'),
  ('receive_sellertray_purchase_order(uuid,uuid,text,text,jsonb)',
   'if v_po.status not in (''ordered'',''partially_received'') then','v_po.branch_id,v_user_id'),
  ('record_sellertray_shift_cash_movement(uuid,uuid,text,numeric,text,text,text,text,uuid)',
   'insert into public.sellertray_shift_cash_movements(','v_shift.branch_id,p_actor_user_id'),
  ('correct_sellertray_shift_cash_movement(uuid,uuid,uuid,text,text,text,text,numeric,text,text,text,uuid)',
   'select * into v_original','v_shift.branch_id,p_actor_user_id'),
  ('record_sellertray_business_expense(uuid,uuid,text,uuid,uuid,text,numeric,text,text,text,uuid)',
   'if v_source=''bank'' then','p_branch_id,p_actor_user_id')
 ) as commands(signature,anchor,args)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,spec.anchor,''))<>length(spec.anchor)
      or strpos(body,'orderdesk_subscription_can_write')=0 then
     raise exception 'Unexpected money command % at %',spec.signature,spec.anchor;
   end if;
   execute replace(body,spec.anchor,format('perform sellertray_private.check_sale_operation(p_tenant_id,%s);',spec.args)
      ||chr(10)||'  '||spec.anchor);
 end loop;
end
$patch$;

-- Infinity means no additional restriction. NULL means no recovery authority.
-- A finite cutoff is exclusively for established obligations and allocations.
create function sellertray_private.finance_branch_cutoff(p_tenant uuid,p_branch uuid)
returns timestamptz language plpgsql stable security invoker set search_path='' as $fn$
declare
 access_record jsonb;
 term_end timestamptz;
begin
 if not sellertray_private.management_candidate_enforced() then return 'infinity'; end if;
 if p_branch is null or not exists(select from public.tenants where id=p_tenant and retired_at is null)
    or exists(select from public.tenant_subscriptions where tenant_id=p_tenant and status='suspended')
    then return null; end if;
 access_record:=public.resolve_sellertray_branch_entitlement(p_tenant,p_branch,now());
 if access_record->>'accessMode'='full' then return 'infinity'; end if;
 if access_record->>'effectiveStatus'='expired' then
   term_end:=(access_record->>'entitlementPeriodEnd')::timestamptz;
   if term_end<=now() then return term_end; end if;
 end if;
 return null;
end
$fn$;
revoke all on function sellertray_private.finance_branch_cutoff(uuid,uuid) from public,anon,authenticated,service_role;

-- When both authorities restrict a transaction the earlier cutoff wins.
-- Do not let a missing, suspended or cancelled legacy term become recoverable.
create function sellertray_private.finance_recovery_cutoff(p_tenant uuid,p_branch uuid,p_legacy timestamptz)
returns timestamptz language plpgsql stable security invoker set search_path='' as $fn$
declare
 branch_end timestamptz:=sellertray_private.finance_branch_cutoff(p_tenant,p_branch);
begin
 if branch_end is null then return null; end if;
 if public.orderdesk_subscription_can_write(p_tenant) is true then return nullif(branch_end,'infinity'); end if;
 if p_legacy is null or p_legacy>now() then return null; end if;
 return least(branch_end,p_legacy);
end
$fn$;
revoke all on function sellertray_private.finance_recovery_cutoff(uuid,uuid,timestamptz)
 from public,anon,authenticated,service_role;

do $patch$
declare
 spec record;
 body text;
 anchor text:='for share of s,t;';
begin
 for spec in select * from (values
   ('purchase_expiry_recovery_allowed(public.sellertray_purchase_orders,uuid,text)','p_order'),
   ('expired_receivable_allowed(public.orders,public.order_payments,uuid)','sale')
 ) as recovery(signature,rec)
 loop
   body:=pg_get_functiondef(('sellertray_private.'||spec.signature)::regprocedure);
   if length(body)-length(replace(body,anchor,''))<>length(anchor) then raise exception 'Unexpected recovery baseline %',spec.signature; end if;
   execute replace(body,anchor,anchor||format('
 if not found then return false; end if;
 cutoff:=sellertray_private.finance_recovery_cutoff(%1$s.tenant_id,%1$s.branch_id,cutoff);',spec.rec));
 end loop;
end
$patch$;

do $patch$
declare
 spec record;
 body text;
 guard text;
begin
 for spec in select * from (values
  ('record_sellertray_supplier_payment(uuid,uuid,text,text,numeric,timestamptz,text)','p_tenant_id','v_po.branch_id','purchase_expiry_recovery_allowed'),
  ('reverse_sellertray_supplier_payment(uuid,uuid,text)','p_tenant_id','v_po.branch_id','purchase_expiry_recovery_allowed'),
  ('cancel_sellertray_purchase_order(uuid,uuid,text)','p_tenant_id','v_po.branch_id','purchase_expiry_recovery_allowed'),
  ('collect_sellertray_customer_receivable(uuid,uuid,uuid,numeric,uuid)','p_tenant_id','v_order.branch_id','expired_receivable_allowed'),
  ('confirm_sellertray_offline_payment(uuid,uuid,text)','v_payment.tenant_id','v_order.branch_id','expired_receivable_allowed')
 ) as commands(signature,tenant,branch,helper)
 loop
   body:=pg_get_functiondef(('public.'||spec.signature)::regprocedure);
   guard:=format('public.orderdesk_subscription_can_write(%s) is not true',spec.tenant);
   if strpos(body,spec.helper)=0 or strpos(body,guard)=0 then raise exception 'Unexpected recovery path %',spec.signature; end if;
   -- Only the first guard decides whether evidence is required. The second
   -- guard on confirmation owns a legacy trigger proof only for legacy expiry.
   body:=overlay(body placing format('(%s or sellertray_private.finance_branch_cutoff(%s,%s) is distinct from ''infinity''::timestamptz)',
      guard,spec.tenant,spec.branch) from strpos(body,guard) for length(guard));
   execute body;
 end loop;
end
$patch$;
commit;
