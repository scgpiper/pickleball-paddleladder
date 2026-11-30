-- PILOT TEST ONLY: run on PaddleLadder Pilot Test, never production without review.
-- Queues dispute-related status transitions; does not change score/ranking functions.
BEGIN;
CREATE TABLE IF NOT EXISTS public.match_dispute_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  challenge_id uuid NOT NULL REFERENCES public.challenges(id) ON DELETE CASCADE,
  event_type text NOT NULL CHECK (event_type IN ('disputed','reopened','resubmitted')),
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.match_dispute_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.match_dispute_events FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.match_dispute_events TO service_role;

CREATE TABLE IF NOT EXISTS public.match_dispute_email_notices (
  event_id uuid NOT NULL REFERENCES public.match_dispute_events(id) ON DELETE CASCADE,
  email text NOT NULL,
  sent_at timestamptz,
  PRIMARY KEY (event_id,email)
);
ALTER TABLE public.match_dispute_email_notices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.match_dispute_email_notices FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.match_dispute_email_notices TO service_role;

CREATE OR REPLACE FUNCTION private.queue_match_dispute_event()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $fn$
DECLARE kind text;
BEGIN
  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
  IF OLD.status = 'Awaiting Confirmation' AND NEW.status = 'Disputed' THEN
    kind := 'disputed';
  ELSIF OLD.status = 'Disputed' AND NEW.status = 'Accepted' THEN
    kind := 'reopened';
  ELSIF OLD.status = 'Accepted' AND NEW.status = 'Awaiting Confirmation'
    AND EXISTS (
      SELECT 1 FROM public.match_dispute_events e
      WHERE e.challenge_id = NEW.id AND e.event_type = 'reopened'
    ) THEN
    kind := 'resubmitted';
  END IF;
  IF kind IS NOT NULL THEN
    INSERT INTO public.match_dispute_events (challenge_id,event_type)
    VALUES (NEW.id,kind);
  END IF;
  RETURN NEW;
END;
$fn$;
REVOKE ALL ON FUNCTION private.queue_match_dispute_event() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS queue_match_dispute_event ON public.challenges;
CREATE TRIGGER queue_match_dispute_event
AFTER UPDATE OF status ON public.challenges
FOR EACH ROW EXECUTE FUNCTION private.queue_match_dispute_event();

-- Called only by the server. The administrator's address is held in Vercel.
CREATE OR REPLACE FUNCTION public.match_dispute_notification_secure(requested_event_id uuid)
RETURNS TABLE(
  event_type text, challenge_id uuid, challenger_name text,
  challenged_name text, ladder text, scores text, recipient_email text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $fn$
 SELECT e.event_type::text, c.id,
        ct.name::text, dt.name::text, c.ladder::text,
        COALESCE(c.scores::text,'') AS scores,
        CASE WHEN e.event_type='disputed' THEN NULL::text
             ELSE pg_catalog.lower(pg_catalog.btrim(m.email))::text END AS recipient_email
 FROM public.match_dispute_events e
 JOIN public.challenges c ON c.id=e.challenge_id
 JOIN public.ladder_teams ct ON ct.id=c.challenger_team_id AND ct.club_id=c.club_id
 JOIN public.ladder_teams dt ON dt.id=c.challenged_team_id AND dt.club_id=c.club_id
 LEFT JOIN private.team_members m
   ON e.event_type <> 'disputed'
   AND m.club_id=c.club_id AND m.ladder=c.ladder
   AND m.team_id IN (c.challenger_team_id,c.challenged_team_id)
   AND (e.event_type <> 'resubmitted' OR m.team_id <> c.submitted_by_team_id)
   AND m.email IS NOT NULL AND pg_catalog.btrim(m.email)<>''
 WHERE e.id=requested_event_id
 ORDER BY recipient_email NULLS FIRST;
$fn$;
REVOKE ALL ON FUNCTION public.match_dispute_notification_secure(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.match_dispute_notification_secure(uuid) TO service_role;
COMMIT;
NOTIFY pgrst, 'reload schema';
