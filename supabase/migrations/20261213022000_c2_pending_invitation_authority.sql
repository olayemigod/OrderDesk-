begin;

-- A pending offer can outlive both the selling term and the authority of
-- its sender. Check the locked invitation only on the new membership path.
do $patch$
declare
 body text:=pg_get_functiondef('public.accept_orderdesk_team_invitation(uuid,uuid)'::regprocedure);
 anchor text:='insert into public.tenant_members (tenant_id, user_id, role)';
begin
 if length(body)-length(replace(body,anchor,''))<>length(anchor)
    or strpos(body,'if invitation.expires_at <= now()') not between 1 and strpos(body,anchor)
    or strpos(body,'for update') not between 1 and strpos(body,anchor) then
   raise exception 'Unexpected pending team acceptance path';
 end if;
 execute replace(body,anchor,$guard$if sellertray_private.management_candidate_enforced() then
    perform 1 from public.tenant_members m
      where m.tenant_id=invitation.tenant_id and m.user_id=invitation.invited_by_user_id
        and invitation.role in ('manager','staff')
        and (m.role='owner' or (m.role='manager' and invitation.role='staff'))
      for share;
    if not found then
      raise exception 'Invitation requires a current authorised sender' using errcode='42501';
    end if;
    perform sellertray_private.check_shared_management(
      invitation.tenant_id,invitation.invited_by_user_id,false);
  end if;

  $guard$||anchor);

 -- An absent membership produces NULL. Cancellation still requires a
 -- current Owner or Manager even though it grants no new permission.
 body:=pg_get_functiondef('public.cancel_orderdesk_team_invitation(uuid,uuid,uuid)'::regprocedure);
 anchor:='if actor_role not in';
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then
   raise exception 'Unexpected invitation cancellation path';
 end if;
 execute replace(body,anchor,'if actor_role is null or actor_role not in');
end
$patch$;

commit;
