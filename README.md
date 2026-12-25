# Society Auction Manager

A responsive React + Supabase auction website with host/captain accounts, public read-only guest viewing, configurable seasons, team purses, player pools, auction history, and an unsold-player lottery.

## Upgrade an existing website (recommended for your current Vercel project)

Use this path when the website is already connected to your existing Supabase project and guest viewing currently works.

1. **Back up first.** Make a copy of the GitHub repository and take a Supabase database backup.
2. If it has not already been applied, run `supabase/final_auction_bugfix_upgrade.sql` first. It contains the previous zero-price, auction progression, weighted lottery and history-cleanup fixes. It does not reset or delete current auction data.
3. Run `supabase/smart_gender_lottery_upgrade.sql` in Supabase → **SQL Editor**. This adds player gender tracking, a host-only gender update RPC, and replaces the old lottery assignment RPC with the transaction-safe gender-aware version. It does not reset or delete current teams, players, bids, sales, purses, archives, or profiles.
4. Wait for both required migrations to report success. If a migration reports an error, stop and resolve that exact error before deploying the matching frontend. Do not run the older helper migrations to try to fix it.
5. Replace the existing GitHub project files with this package. Keep your existing Vercel project and the same `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` environment variables.
6. Commit and push. Check that Vercel completes deployment successfully.
7. Sign in as host, refresh the website, and test with a few dummy players/teams before the real auction.

**Do not execute these older files for this upgrade:** `schema.sql`, `auction_features_upgrade.sql`, `allow_zero_player_base_price.sql`, or `history_cleanup_upgrade.sql`. The consolidated migration supersedes them. The legacy `auction_features_upgrade.sql` and the standalone helper files are retained only for reference and are marked deprecated. Because guest view already works, do not rerun `guest_viewer_access.sql` unless you intentionally need to restore guest permissions after changing database grants.

## Brand-new Supabase project

1. Create a Supabase project and enable Email authentication.
2. Run `supabase/schema.sql` once.
3. Run `supabase/annual_auction_upgrade.sql` once. This file includes the current zero-price, lottery, and history-cleanup fixes at its end.
4. Run `supabase/guest_viewer_access.sql` once to enable read-only guest viewing.
5. Seed the teams before creating the host account, because the captain signup trigger requires a team. Example for the default five teams:

```sql
insert into public.teams(name, captain_name, purse, initial_purse) values
  ('Team 1', 'Captain 1', 50000, 50000),
  ('Team 2', 'Captain 2', 50000, 50000),
  ('Team 3', 'Captain 3', 50000, 50000),
  ('Team 4', 'Captain 4', 50000, 50000),
  ('Team 5', 'Captain 5', 50000, 50000);
```

6. Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in `.env` for local development and in Vercel project settings. Never expose the Supabase `service_role` key in the browser.
7. Add the local/deployed website URLs under Supabase Authentication URL Configuration.
8. Register a normal account, sign in once, and promote its profile to host (replace the email):

```sql
update public.profiles
set role = 'host', team_id = null
where id = (select id from auth.users where email = 'HOST_EMAIL');
```

9. Sign out and sign in again. Host controls will appear.

## Auction behaviour

- The host can configure the season name, team count, player registration limit, squad size, default purse, and bid increments.
- The auction can start when the configured team count exists and at least one player is registered. The player limit is a maximum, not a minimum.
- Player prices are whole rupee amounts. **₹0 is valid** for registration and editing; negative values, blank values, and decimals are rejected. The database removes legacy `base_price > 0` checks and enforces `base_price >= 0`.
- Player Pool displays **Price**: sold players show the actual sold price; unsold/available players show base price. The list is sorted from highest to lowest price.
- Recent bids are shown only for the player currently on the block; the panel clears visually when the next player is nominated.
- Unsold players receive exactly two re-auction passes. Once the second pass is exhausted, the database automatically activates the lottery.
- The host can also choose **Start Lottery Now** before the two passes finish. This deliberately skips remaining re-auction passes and moves all non-sold players into the lottery pool. When used during a live lot, the current player is marked unsold, the active lot is closed, and its bids are retained only as historical records (they are not treated as a sale). A paused lottery can be resumed by the host, and an active lottery can be stopped by the host.
- The host confirms the gender of each selected unsold player in a modal. The player can be chosen from the pending lottery pool; the host never chooses a team. Team selection and eligibility are calculated by the backend. A male assignment is blocked when it would leave too few female-or-unclassified pending players to cover all teams still needing a female. A female assignment is also blocked when, after assigning her, too few female-or-unclassified candidates would remain for the other teams still needing one.
- Female players are assigned first to teams that currently have zero recorded female players. Among those teams, each available squad slot is a weighted lottery ticket. Teams that already have a female player are not selected while a team still needing a female can safely accept the current female player.
- For male players, all teams with safe capacity and sufficient purse can be considered. A team still needing a female has its final open squad slot reserved; the male assignment must also leave enough purse to afford the highest-priced remaining female-or-unclassified player and preserve at least one female-or-unclassified pending player for every team still needing a female. Its weighted tickets are therefore its safely usable slots, not its reserved female slot.
- Every assignment updates the player gender/status/team, deducts base price, creates the sales record, increments the lottery round and refreshes team counts in one PostgreSQL transaction. The auction-state row serializes simultaneous lottery calls. A duplicate/stale request cannot sell the same player twice.
- Existing sold players must have gender tagged in **Player Pool** before the first lottery assignment. Unknown genders are not counted as female. The host can tag these players before the first draw; once a sold player's gender is recorded and lottery assignments have begun, that recorded value is locked. Legacy sold players with a null gender can still be classified once even when the old auction had already run lottery rounds. A gender confirmation for an unsold player is saved even when no eligible team can accept that player yet, so the next draw can use the known gender information.
- If no safe eligible team exists for the selected player, no team assignment, purse deduction, or sale is made; the confirmed gender is retained and the host gets a clear warning. If the pool is exhausted while a team still has no recorded female player, the lottery remains incomplete/paused and the website lists the teams that still need a female. A final roster check also warns when the regular auction sells every player before the lottery and a team still lacks a recorded female.
- A ₹0 player can be assigned to a team with ₹0 remaining if it has a safe open squad slot; a positive-price player cannot be assigned to a team that cannot afford it. Teams at maximum squad capacity are never eligible.
- **Restart same auction** archives the run, clears its bids/sales, returns registered players to the pool, and restores team purses. Teams and player registrations remain.
- **Start a new season** archives the current season, removes its player list and auction activity, restores team purses, and retains teams/captain accounts.
- Auction History allows individual archive/audit deletion or a confirmed **Clear all old history** action. Every deletion query has an explicit `WHERE` clause. Cleanup affects only `auction_archives` and `auction_admin_audit`; active auction data is untouched.
- The site footer credits Patel's development team through 2027.

## Smart gender-based lottery workflow

1. Before the lottery begins, open **Player Pool** and set Male/Female for every player already marked SOLD. This lets the backend correctly count female players already on each team. Players still awaiting lottery can be classified in the modal.
2. Start or resume the lottery. The host sees **Select Player Gender**, the player being processed, and Male/Female choices.
3. Confirm the gender. The backend selects the team automatically. A team with more safe remaining slots has a higher weighted probability; no team can exceed its configured squad capacity or spend below the protected female-player purse reserve.
4. The player becomes SOLD at base price, the team's purse and roster update, and the UI displays the assigned team. The next player prompt appears only after the previous transaction succeeds.
5. If the selected player cannot be assigned without breaking the female-player rule, the modal shows a warning and makes no assignment. Choose another pending player or review team purse/capacity. Pause/resume remains available.

The mandatory female rule is checked using the recorded `players.gender` value. Unknown gender is never assumed to be female. Male lottery assignments cannot reduce the count of female-or-unclassified pending players below the number of teams still needing a female. If the lottery pool ends—or the regular auction sells every player—before every team has a recorded female player, the app explicitly reports the teams that remain short rather than presenting the roster as compliant.

## Guest viewer (read-only)

The sign-in page includes **Continue as Guest · View Only**. Guests can view public team standings, player pool, current auction state, public bid activity (without bidder account IDs), and public season settings. Guests cannot bid, edit data, manage teams, or access profiles, archives, sales ledger rows, or host audit records.

For a new database, run `supabase/guest_viewer_access.sql` after the annual upgrade. For an existing deployment where guest mode already works, do not rerun it unnecessarily.

## Security and operational notes

- Use only the Supabase publishable/anon key in Vite frontend settings. Never expose the `service_role` key.
- All sensitive mutations run through `SECURITY DEFINER` RPCs that verify `public.is_host()` or the captain's own team. Browser clients do not receive direct write permissions to core auction tables.
- Keep the host login private and retain regular database backups. The audit log is useful for review, but it is not a substitute for a database backup.
- Test with dummy data before a live event, especially a zero-price player, an unaffordable lottery candidate, a team with zero purse, the manual lottery button, and history cleanup.

## Local development

```bash
cp .env.example .env
npm install
npm run dev
```

Production build:

```bash
npm run build
```
