begin;
-- Both supported merchant clients now use save_sellertray_business_profile.
-- Remove the historical direct-update lane, including column-level grants:
-- table-level REVOKE UPDATE alone does not revoke independent column grants.
revoke update on table public.tenants from public,anon,authenticated;
revoke update (name,business_email,business_phone,business_type,logo_url,currency,timezone)
  on table public.tenants from public,anon,authenticated;
-- Read policy, membership, service writes and the governed RPC remain intact.
commit;
