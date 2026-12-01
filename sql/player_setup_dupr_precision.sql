BEGIN;

-- Widen the original production team rating column without reducing its range.
DO $precision$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'ladder_teams'
      AND column_name = 'dupr' AND data_type = 'numeric'
      AND numeric_precision = 5 AND numeric_scale = 2
  ) THEN
    ALTER TABLE public.ladder_teams ALTER COLUMN dupr TYPE numeric(6,3);
  END IF;
END;
$precision$;

-- Keep existing ratings, roster snapshots, and rank positions.
DO $check$
DECLARE
  acceptance_sql text := pg_get_functiondef(
    'public.respond_pilot_team_request_secure(uuid,boolean)'::regprocedure
  );
  rounded_sum constant text := 'pg_catalog.round(r.captain_dupr + r.partner_dupr, 2)';
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE (table_schema, table_name, column_name) IN (
      ('public', 'profiles', 'dupr'),
      ('public', 'ladder_teams', 'dupr'),
      ('private', 'team_registration_requests', 'captain_dupr'),
      ('private', 'team_registration_requests', 'partner_dupr')
    )
    AND numeric_scale < 3
  ) THEN
    RAISE EXCEPTION 'A DUPR column needs a precision migration before enabling three decimals';
  END IF;

  IF strpos(acceptance_sql, rounded_sum) = 0 THEN
    RAISE EXCEPTION 'Review the installed team acceptance function before changing DUPR precision';
  END IF;
  EXECUTE replace(acceptance_sql, rounded_sum,
    'pg_catalog.round(r.captain_dupr + r.partner_dupr, 3)');
END;
$check$;

CREATE OR REPLACE FUNCTION private.lock_self_reported_dupr()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.dupr IS DISTINCT FROM OLD.dupr THEN
    IF NEW.dupr IS NOT NULL AND
      (NEW.dupr < 0.01 OR NEW.dupr > 10 OR
       NEW.dupr <> pg_catalog.round(NEW.dupr, 3)) THEN
      RAISE EXCEPTION 'DUPR must be between 0.01 and 10.00, with at most 3 decimal places';
    END IF;

    IF OLD.dupr IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM private.pilot_profile_correction_authorizations a
      WHERE a.transaction_id = pg_catalog.txid_current()
        AND a.target_user_id = OLD.id
        AND a.actor_id = auth.uid()
        AND public.is_app_admin()
    ) THEN
      RAISE EXCEPTION
        'Your DUPR rating is locked. Contact the ladder administrator to request a correction.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_correct_pilot_player_profile_secure(
  requested_user_id uuid,
  requested_name text,
  requested_dupr numeric,
  requested_reason text
)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  before_profile public.profiles%ROWTYPE;
  after_name text;
  after_dupr numeric;
  reason_clean text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_app_admin() THEN
    RAISE EXCEPTION 'Administrator access required';
  END IF;
  IF requested_user_id IS NULL THEN
    RAISE EXCEPTION 'Select a registered player';
  END IF;
  IF NOT EXISTS (
    SELECT 1
    FROM public.club_memberships cm
    JOIN public.clubs c ON c.id=cm.club_id AND c.active=true
    WHERE cm.user_id=requested_user_id
  ) THEN
    RAISE EXCEPTION 'Player is not registered in the active pilot club';
  END IF;

  SELECT * INTO before_profile FROM public.profiles
  WHERE id=requested_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Player profile not found'; END IF;

  after_name := coalesce(NULLIF(pg_catalog.btrim(requested_name), ''), before_profile.display_name);
  after_dupr := coalesce(requested_dupr, before_profile.dupr);
  reason_clean := pg_catalog.btrim(coalesce(requested_reason, ''));

  IF pg_catalog.char_length(after_name) NOT BETWEEN 2 AND 80
     OR after_name !~ '^[[:alnum:]][[:alnum:] .''-]*$' THEN
    RAISE EXCEPTION 'Player name must contain 2–80 valid characters';
  END IF;
  IF after_dupr IS NOT NULL AND
     (after_dupr < 0.01 OR after_dupr > 10 OR
      after_dupr <> pg_catalog.round(after_dupr, 3)) THEN
    RAISE EXCEPTION 'DUPR must be 0.01 to 10.00, with at most three decimal places';
  END IF;
  IF pg_catalog.char_length(reason_clean) NOT BETWEEN 10 AND 500 THEN
    RAISE EXCEPTION 'Please provide a reason of 10–500 characters';
  END IF;
  IF after_name IS NOT DISTINCT FROM before_profile.display_name
     AND after_dupr IS NOT DISTINCT FROM before_profile.dupr THEN
    RAISE EXCEPTION 'There is no change to save';
  END IF;

  INSERT INTO private.pilot_profile_correction_authorizations
    (transaction_id,target_user_id,actor_id)
  VALUES (pg_catalog.txid_current(), requested_user_id, auth.uid());

  UPDATE public.profiles
  SET display_name=after_name,
      dupr=after_dupr,
      updated_at=now()
  WHERE id=requested_user_id;

  INSERT INTO private.pilot_profile_correction_audit
    (target_user_id,actor_id,old_name,new_name,old_dupr,new_dupr,reason)
  VALUES
    (requested_user_id,auth.uid(),before_profile.display_name,after_name,
     before_profile.dupr,after_dupr,reason_clean);

  DELETE FROM private.pilot_profile_correction_authorizations
  WHERE transaction_id=pg_catalog.txid_current()
    AND target_user_id=requested_user_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_correct_pilot_player_profile_secure(uuid,text,numeric,text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_correct_pilot_player_profile_secure(uuid,text,numeric,text)
  TO authenticated;


CREATE OR REPLACE FUNCTION public.complete_player_setup_secure(
  requested_name text,
  requested_category text,
  requested_dupr numeric
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM public.complete_pilot_player_profile_secure(requested_name, requested_category);

  IF requested_dupr IS NOT NULL THEN
    UPDATE public.profiles
    SET dupr = requested_dupr, updated_at = now()
    WHERE id = auth.uid() AND dupr IS NULL;
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.complete_player_setup_secure(text,text,numeric)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.complete_player_setup_secure(text,text,numeric)
  TO authenticated;

COMMIT;
