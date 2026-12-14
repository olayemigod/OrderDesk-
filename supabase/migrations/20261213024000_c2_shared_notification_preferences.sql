begin;

-- Mobile writes a narrow set of notification preferences directly under
-- RLS. Keep the grants, original subscription trigger and message worker.
-- Scope to UPDATE only so creation of a new Business retains its defaults.
create function sellertray_private.guard_shared_notification_preferences()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if sellertray_private.management_candidate_enforced() then
   if new.tenant_id is distinct from old.tenant_id then
     raise exception 'Notification settings belong to the original Business' using errcode='42501';
   end if;
   perform sellertray_private.check_shared_management(old.tenant_id,auth.uid(),false);
 end if;
 return new;
end
$guard$;
revoke all on function sellertray_private.guard_shared_notification_preferences()
 from public,anon,authenticated,service_role;

create trigger guard_tenant_notification_preferences
 before update on public.tenant_notification_settings
 for each row execute function sellertray_private.guard_shared_notification_preferences();
commit;
