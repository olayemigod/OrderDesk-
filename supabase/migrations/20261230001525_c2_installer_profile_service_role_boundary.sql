-- The installer Edge Function authenticates the bearer and passes only its own
-- verified Auth user id to this service-role-only RPC. The previous invoker
-- profile repeated a direct auth.users join, which service_role must not read.
-- Reuse the existing narrowly scoped reserved-identity predicate instead.
-- Staff role is constrained to setup_installer and user_id is unique; any
-- reserved identity without a staff row is therefore pending.
create or replace function public.get_sellertray_setup_installer_profile(
  p_actor_user_id uuid
) returns jsonb language sql stable security invoker set search_path='' as $profile$
  with account_profile as (
    select public.sellertray_user_is_reserved_setup_installer(p_actor_user_id) as is_installer
  )
  select jsonb_build_object(
    'isInstaller',a.is_installer,
    'status',coalesce(
      (select s.status from public.sellertray_internal_setup_staff s
        where s.user_id=p_actor_user_id and s.staff_role='setup_installer'),
      case when a.is_installer then 'pending'::text end
    )
  ) from account_profile a;
$profile$;
revoke all on function public.get_sellertray_setup_installer_profile(uuid)
  from public,anon,authenticated;
grant execute on function public.get_sellertray_setup_installer_profile(uuid)
  to service_role;
