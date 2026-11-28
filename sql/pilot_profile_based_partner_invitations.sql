-- Pilot Test only. Run after player-profile and DUPR-lock migrations.
-- Profile-authoritative partner invites. Does not change existing teams or ranks.
BEGIN;

CREATE OR REPLACE FUNCTION public.request_pilot_team_by_email_secure(
  requested_ladder text,
  requested_team_name text,
  requested_partner_email text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  captain record;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;

  SELECT p.display_name, p.dupr, d.division_category
    INTO captain
  FROM public.profiles p
  JOIN private.player_division_profiles d ON d.user_id=p.id
  WHERE p.id=auth.uid();

  IF captain.display_name IS NULL OR captain.display_name='Member'
     OR captain.division_category IS NULL OR captain.division_category='review' THEN
    RAISE EXCEPTION 'Complete your eligible player profile first';
  END IF;

  -- Partner details are deliberately unknown until the invited player
  -- signs in and consents. The existing request function checks club
  -- membership, one-team-per-ladder and duplicate names.
  RETURN public.request_pilot_team_secure(
    requested_ladder => requested_ladder,
    requested_team_name => requested_team_name,
    requested_captain_name => captain.display_name,
    requested_captain_dupr => captain.dupr,
    requested_captain_is_nr => captain.dupr IS NULL,
    requested_partner_name => 'Pending Partner',
    requested_partner_dupr => NULL::numeric,
    requested_partner_is_nr => true,
    requested_partner_email => requested_partner_email
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.respond_pilot_team_by_profile_secure(
  requested_request_id uuid,
  requested_accept boolean
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  invitation private.team_registration_requests%ROWTYPE;
  partner_email text;
  captain_profile record;
  partner_profile record;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in first'; END IF;

  SELECT lower(pg_catalog.btrim(email)) INTO partner_email
    FROM auth.users WHERE id=auth.uid() AND email_confirmed_at IS NOT NULL;

  SELECT * INTO invitation FROM private.team_registration_requests
  WHERE id=requested_request_id FOR UPDATE;

  IF NOT FOUND OR partner_email IS NULL
     OR lower(pg_catalog.btrim(invitation.partner_email))<>partner_email
     OR invitation.captain_id=auth.uid() OR invitation.status<>'pending' THEN
    RAISE EXCEPTION 'Pending invitation not found for this account';
  END IF;

  IF NOT coalesce(requested_accept,false) THEN
    RETURN public.respond_pilot_team_request_secure(requested_request_id,false);
  END IF;

  SELECT p.display_name, p.dupr, d.division_category
    INTO captain_profile
  FROM public.profiles p JOIN private.player_division_profiles d
    ON d.user_id=p.id
  WHERE p.id=invitation.captain_id;

  SELECT p.display_name, p.dupr, d.division_category
    INTO partner_profile
  FROM public.profiles p JOIN private.player_division_profiles d
    ON d.user_id=p.id
  WHERE p.id=auth.uid();

  IF captain_profile.display_name IS NULL OR captain_profile.display_name='Member'
     OR partner_profile.display_name IS NULL OR partner_profile.display_name='Member'
     OR captain_profile.division_category IS NULL
     OR partner_profile.division_category IS NULL
     OR captain_profile.division_category='review'
     OR partner_profile.division_category='review' THEN
    RAISE EXCEPTION 'Both players must complete eligible player profiles';
  END IF;

  IF (invitation.ladder='mens' AND
        (captain_profile.division_category<>'man' OR partner_profile.division_category<>'man'))
     OR (invitation.ladder='womens' AND
        (captain_profile.division_category<>'woman' OR partner_profile.division_category<>'woman'))
     OR (invitation.ladder='mixed' AND
        captain_profile.division_category=partner_profile.division_category) THEN
    RAISE EXCEPTION 'These two player profiles do not meet the ladder eligibility rule';
  END IF;

  -- Both player ratings, NR flags and names are read from their OWN
  -- profiles at acceptance. The existing locked acceptance routine is
  -- responsible for placement and all existing roster checks.
  UPDATE private.team_registration_requests
  SET captain_name=captain_profile.display_name,
      captain_dupr=captain_profile.dupr,
      captain_is_nr=captain_profile.dupr IS NULL,
      partner_name=partner_profile.display_name,
      partner_dupr=partner_profile.dupr,
      partner_is_nr=partner_profile.dupr IS NULL
  WHERE id=invitation.id AND status='pending';

  RETURN public.respond_pilot_team_request_secure(requested_request_id,true);
END;
$function$;

-- Old parameter-based RPCs cannot be called directly by browser users.
-- The new functions above invoke them inside the SECURITY DEFINER context.
REVOKE EXECUTE ON FUNCTION public.request_pilot_team_secure(
  text,text,text,numeric,boolean,text,numeric,boolean,text) FROM PUBLIC,anon,authenticated;
REVOKE EXECUTE ON FUNCTION public.respond_pilot_team_request_secure(
  uuid,boolean) FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.request_pilot_team_by_email_secure(text,text,text)
  FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.request_pilot_team_by_email_secure(text,text,text)
  TO authenticated;
REVOKE ALL ON FUNCTION public.respond_pilot_team_by_profile_secure(uuid,boolean)
  FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.respond_pilot_team_by_profile_secure(uuid,boolean)
  TO authenticated;

COMMIT;

-- Test on a NEW invitation only. Old pending invitations may still be
-- accepted through the new RPC, which replaces their stored profile fields.
-- Existing team rank positions are not changed by this migration.
