-- PaddleLadder Pilot Test only: read-only administrator player directory.
-- No changes to existing teams, player ratings, memberships or rankings.
BEGIN;

CREATE OR REPLACE FUNCTION public.admin_pilot_player_directory_secure()
RETURNS TABLE (
  user_id uuid,
  email text,
  player_name text,
  dupr numeric,
  division_category text,
  membership_status text,
  team_assignments text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_app_admin() THEN
    RAISE EXCEPTION 'Only ladder administrators may view the player directory';
  END IF;

  RETURN QUERY
  SELECT
    u.id,
    u.email::text,
    coalesce(p.display_name, 'Member')::text,
    p.dupr,
    coalesce(d.division_category, 'not set')::text,
    cm.status::text,
    coalesce(rosters.assignments, 'No team')::text
  FROM public.club_memberships cm
  JOIN public.clubs c ON c.id = cm.club_id AND c.active = true
  JOIN auth.users u ON u.id = cm.user_id
  LEFT JOIN public.profiles p ON p.id = u.id
  LEFT JOIN private.player_division_profiles d ON d.user_id = u.id
  LEFT JOIN LATERAL (
    SELECT pg_catalog.string_agg(
      CASE m.ladder
        WHEN 'mens' THEN 'Men''s'
        WHEN 'womens' THEN 'Women''s'
        WHEN 'mixed' THEN 'Mixed'
        ELSE m.ladder
      END || ': ' || t.name || ' (#' || t.rank_position::text || ')',
      ', ' ORDER BY m.ladder, t.rank_position
    ) AS assignments
    FROM private.team_members m
    JOIN public.ladder_teams t ON t.id = m.team_id AND t.club_id = m.club_id
    WHERE m.club_id = cm.club_id
      AND (m.user_id = u.id
        OR (m.user_id IS NULL AND lower(m.email) = lower(u.email)))
  ) rosters ON true
  ORDER BY lower(coalesce(p.display_name, 'Member')), lower(u.email);
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_pilot_player_directory_secure()
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_pilot_player_directory_secure()
  TO authenticated;
COMMIT;
