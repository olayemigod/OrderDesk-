-- Rehearsal only. Run after both migration histories in disposable CI.
-- C1 order_kind is SQL NULL. Ordinary <> comparisons yield UNKNOWN.
do $compat$
declare
  r record;
  body text;
  marker text:='order_kind<>''branch_commercial_v2''';
begin
  for r in select * from (values
    ('validate_sellertray_c2_order_form_confirm_installments',1),
    ('guard_sellertray_c2_confirmed_form_supersession',1),
    ('register_sellertray_c2_confirmed_branch_commitments',1),
    ('guard_sellertray_initial_purchase_installment_checkout',1),
    ('sellertray_branch_requires_commercial_setup',3)
  ) as expected(fn,hits)
  loop
    select pg_get_functiondef(p.oid) into strict body
    from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname='public' and p.proname=r.fn;
    if length(body)-length(replace(body,marker,''))<>r.hits*length(marker) then
      raise exception 'Unexpected order kind guard in %',r.fn;
    end if;
    -- The only legal kinds in the pinned schema are NULL and branch_commercial_v2.
    -- Require explicit legacy identity for setup waiver payment attribution.
    if r.fn='sellertray_branch_requires_commercial_setup' then
      body:=replace(body,marker,'order_kind is null');
    else
      body:=replace(body,marker,'order_kind is distinct from ''branch_commercial_v2''');
    end if;
    execute body;
  end loop;
end
$compat$;
