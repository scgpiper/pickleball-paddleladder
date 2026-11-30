# North Okanagan PaddleLadder — Pilot Launch Checklist

**Scope:** isolated PaddleLadder Pilot Test database and Vercel Preview only. Do not promote to Production or invite the public until the checks below pass. Tests should use expendable accounts, and tests that affect rank positions must be coordinated.

## Proven with pilot test accounts (Nov 28, 2026)
- [x] Verified users register and join the one active pilot club without manual allowlisting.
- [x] User name and division eligibility saved in a player profile.
- [x] Frank (test2) has Men's Batty #4 and can see Mixed Ladder without automatically joining it.
- [x] Saved player DUPR carries across ladders; Frank 4.25 and Suzzy 4.10 are displayed as locked.
- [x] Captain invites by partner email; the recipient creates an account and sees the invitation in Mixed.
- [x] Profile-based team acceptance creates Trail mix: Frank / Suzzy, combined DUPR 8.35, at #2; Brats remains #1.
- [x] Creation form hidden when there is a pending invitation **on the selected ladder** (code committed, needs UI check).

## Must verify before inviting a pilot group
- [ ] Vercel Preview and Supabase Pilot Test URL correspond. Recheck after changes to deployment configuration.
- [ ] Both database migrations and web Preview match the same branch version.
- [ ] Email confirmation works for a brand-new account (settings and actual verification link).
- [ ] A player can receive, accept, and decline team invitations; see pending invitations from any selected ladder.
- [ ] Ineligible mixed/mens/womens pair is rejected; an existing member cannot join a second team on the same ladder.
- [ ] NR + NR new team starts at bottom. **DUPR gives a starting placement, not a verified rating.**
- [ ] Complete two-team challenge: challenge received, 48-hour response, accept/decline, match scheduling and notifications, score entry and confirmation, correct position movement, and match record.
- [ ] 7-day overdue and 14-day challenge-acceptance enforcement behavior checked safely on disposable test data.
- [ ] Score dispute and administrative cancellation paths checked.
- [ ] Phone layout and links work on iOS and Android; password-reset flow tested.
- [ ] Admin can see enough player/team context to resolve reports without SQL (not yet built).
- [ ] Email notifications for **team invitations** (not yet implemented). Until then, give users clear instructions to check in-app invitations; do not claim email delivery.

## Before wider release
- [ ] Implement appropriate administrator correction workflow for player DUPR and division eligibility; the DUPR lock currently prevents self-edits and SQL-level changes without modifying the rule.
- [ ] Review privacy and access grants for profiles, invitations, and team membership data.
- [ ] Add moderation/reporting procedure for inappropriate team names.
- [ ] Decide how and when fictional Pilot Test data will be cleared, and make a backup before cleaning.
- [ ] Release reviewed migrations and code into Production only after explicit authorization.
- [ ] Prepare club-branded signup link, QR code, simple rules, and a participant welcome message.

## Suggested first session
1. Two fresh participants register with confirmed email, one chooses NR.
2. Each completes profile and checks team eligibility.
3. One creates a team by inviting partner email; partner opens the correct Preview and accepts.
4. Team challenges an available opponent; both parties schedule and play.
5. Confirm score, standings, and notification behavior with the admin observing.
6. Record any bug before inviting more players.

**Never share Supabase service-role keys, SMTP credentials, or Vercel secret values with pilot players.**
