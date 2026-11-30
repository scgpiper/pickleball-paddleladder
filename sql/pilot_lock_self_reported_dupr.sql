-- PaddleLadder Pilot Test only. Apply after player-profile migration.
-- First non-NULL DUPR entry is final for self-service users.
-- A missing/NR rating can be entered once. Correcting a rated value
-- requires a separate, audited administrator process (not provided here).
-- Never updates ladder_teams, positions, or team registration requests.
BEGIN;

CREATE OR REPLACE FUNCTION private.lock_self_reported_dupr()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $function$
BEGIN
  IF NEW.dupr IS DISTINCT FROM OLD.dupr THEN
    IF OLD.dupr IS NOT NULL THEN
      RAISE EXCEPTION
        'Your DUPR rating is locked. Contact the ladder administrator to request a correction.';
    END IF;
    IF NEW.dupr IS NOT NULL AND
      (NEW.dupr < 0.01 OR NEW.dupr > 10 OR
       NEW.dupr <> pg_catalog.round(NEW.dupr,2)) THEN
      RAISE EXCEPTION 'DUPR must be between 0.01 and 10.00, with at most 2 decimal places.';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS player_profile_dupr_lock ON public.profiles;
CREATE TRIGGER player_profile_dupr_lock
  BEFORE UPDATE OF dupr ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION private.lock_self_reported_dupr();

COMMIT;
