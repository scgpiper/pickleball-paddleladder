-- PILOT TEST only. Apply to PaddleLadder Pilot Test (never production).
-- An INSERT into private.team_registration_requests creates a small outbox event.
-- Existing requests are NOT replayed. No existing team/rank/score is updated.
BEGIN;

CREATE TABLE IF NOT EXISTS public.pilot_partner_invitation_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  request_id uuid NOT NULL UNIQUE
    REFERENCES private.team_registration_requests(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.pilot_partner_invitation_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.pilot_partner_invitation_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.pilot_partner_invitation_events TO service_role;

CREATE TABLE IF NOT EXISTS public.pilot_partner_invitation_email_notices (
  request_id uuid NOT NULL
    REFERENCES private.team_registration_requests(id) ON DELETE CASCADE,
  email text NOT NULL,
  sent_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (request_id,email)
);
ALTER TABLE public.pilot_partner_invitation_email_notices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.pilot_partner_invitation_email_notices FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON public.pilot_partner_invitation_email_notices TO service_role;

CREATE OR REPLACE FUNCTION private.queue_pilot_partner_invitation_email()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status='pending' THEN
    INSERT INTO public.pilot_partner_invitation_events(request_id)
    VALUES(NEW.id) ON CONFLICT(request_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.queue_pilot_partner_invitation_email()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS pilot_partner_invitation_email_queued ON private.team_registration_requests;
CREATE TRIGGER pilot_partner_invitation_email_queued
AFTER INSERT ON private.team_registration_requests
FOR EACH ROW EXECUTE FUNCTION private.queue_pilot_partner_invitation_email();

CREATE OR REPLACE FUNCTION public.pilot_partner_invitation_notification_secure(
  requested_event_id uuid
)
RETURNS TABLE(
  request_id uuid,
  partner_email text,
  captain_name text,
  team_name text,
  ladder text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT r.id,
         lower(pg_catalog.btrim(r.partner_email))::text,
         r.captain_name::text,
         r.team_name::text,
         r.ladder::text
  FROM public.pilot_partner_invitation_events e
  JOIN private.team_registration_requests r ON r.id=e.request_id
  JOIN public.clubs c ON c.id=r.club_id AND c.active=true
  WHERE e.id=requested_event_id
    AND r.status='pending'
    AND r.created_team_id IS NULL
    AND EXISTS (
      SELECT 1 FROM public.club_memberships cm
      WHERE cm.club_id=r.club_id
        AND cm.user_id=r.captain_id AND cm.status='active'
    )
    AND pg_catalog.btrim(r.partner_email)<>''
    -- Never expose invitation addresses via an authenticated or anonymous call.
    AND auth.role()='service_role'
  LIMIT 1;
$function$;
REVOKE ALL ON FUNCTION public.pilot_partner_invitation_notification_secure(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.pilot_partner_invitation_notification_secure(uuid)
  TO service_role;
COMMIT;

-- Read-only deployment check:
-- SELECT to_regprocedure('public.pilot_partner_invitation_notification_secure(uuid)');
