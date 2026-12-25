# Society Auction Manager — release implementation guide

## Changes in this release

- Zero-price registration/editing works in the frontend and database; legacy constraints that require a positive base price are removed and replaced with `base_price >= 0`.
- The automatic unsold lottery begins after exactly two re-auction passes.
- The host has a **Start Lottery Now** button to skip remaining re-auction passes at any time, plus Stop and Resume controls. If a lot is active, it is closed as unsold and its bids remain historical only.
- The host confirms Male/Female for each lottery player in a modal. The host selects the pending player, but never selects the team.
- Female players are prioritized to teams with zero recorded female players. Among eligible teams, each open squad slot contributes one weighted-random ticket.
- Male players cannot consume a missing-female team's last open slot, cannot reduce that team's purse below the highest-priced remaining female-or-unclassified player's base price, and cannot reduce the pool of female-or-unclassified candidates below the number of teams still needing a female. These reserves protect future female assignments.
- The gender confirmation, team selection, capacity/purse/candidate-feasibility checks, purse deduction, player SOLD update, sales-ledger row and lottery round increment are committed in one database transaction. A confirmed unsold-player gender is retained even if that player cannot yet be assigned. The auction-state row serializes simultaneous lottery calls.
- Existing SOLD players must be gender-tagged before the first lottery draw. Unknown gender does not count as female. For an existing/legacy auction whose earlier lottery rounds have already incremented `lottery_round`, previously unclassified SOLD players can still be tagged once; recorded SOLD-player genders are then locked. If the pool ends while any team still lacks a recorded female player, the lottery remains incomplete and the UI names those teams.
- If a player cannot be assigned without breaking eligibility, the backend makes no assignment and returns a clear warning. Zero-price and squad-capacity protections remain in place.
- Individual and bulk Auction History cleanup functions now have explicit `WHERE` clauses on every `DELETE` statement. Bulk cleanup only removes archive snapshots and host audit entries.
- Existing Player Pool price display/order, current-player recent bid filtering, sale history, archive downloads, guest read-only viewing, and Patel's 2027 footer remain in place.

## Existing deployment (current Vercel/Supabase site)

1. Back up Supabase and GitHub.
2. If not already applied, run `supabase/final_auction_bugfix_upgrade.sql` first for the existing auction and zero-price fixes.
3. Run `supabase/smart_gender_lottery_upgrade.sql`. It adds gender tracking and replaces only the lottery start/assignment RPCs; it does not reset auction data.
4. Replace the GitHub repository contents with this project and push to the existing Vercel project.
5. Keep existing `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` settings unchanged.
6. Guest viewing already works; the smart-lottery migration adds the single public read-only `gender` column permission, so do not rerun the guest-access script.

Do not run `schema.sql`, `auction_features_upgrade.sql`, `allow_zero_player_base_price.sql`, or the standalone `history_cleanup_upgrade.sql` as part of this update. They are older setup/helper files; the consolidated migration supersedes them.

## Fresh deployment

Run `supabase/schema.sql` once, then `supabase/annual_auction_upgrade.sql`, then `supabase/guest_viewer_access.sql`, and finally `supabase/smart_gender_lottery_upgrade.sql`.

## Lottery state and safeguards

| Situation | Expected result |
|---|---|
| Existing SOLD players have an unset gender | The host is warned and must tag their gender in Player Pool before the first draw. |
| A female player enters the lottery while one or more teams lack a female | Only capacity- and purse-eligible teams still missing a female are considered; their open slots determine their relative weights. |
| All teams already have a female player | A female player can go to any team with a free slot and sufficient purse, weighted by free slots. |
| A male player is considered for a team still missing a female | The team must have more than one open slot and retain enough purse to afford the highest-priced remaining female-or-unclassified player after the assignment. The draw is blocked if too few female-or-unclassified players would remain to cover all teams still needing a female. |
| Team has exactly one open slot and no female player | It is reserved for a female; a male lottery player cannot take it. |
| A male selection would leave too few possible female candidates | No team is assigned; the host sees a warning and must process a female player or correct the remaining gender classifications. |
| A female selection would leave too few possible female candidates for the other teams | No team is assigned; the host sees a warning that the mandatory rule cannot be met from the current pool. |
| Team has reached squad capacity | It is never eligible. |
| Female player cannot be assigned to a team that still needs one | No assignment is made; the host receives a warning. The algorithm does not send that player to an already-qualified team instead. |
| Two lottery requests arrive simultaneously | The auction-state row lock serializes them. A stale second request cannot assign the same player again. |
| A database write fails during assignment | The PostgreSQL transaction rolls back the purse, player, sale-ledger and auction-state changes together. |
| Lottery pool is exhausted while teams still need a female | The auction remains in lottery/incomplete state and the UI lists the teams still missing a recorded female. |
| Team has zero purse and selected player's price is zero | It may be eligible if it has a safe squad slot. |
| Team has insufficient purse for a positive-price player | It is not eligible. |

The host confirms gender for each pending player. The team is selected entirely by the backend; the host does not manually choose a team. The regular SOLD and UNSOLD RPCs are not replaced by this migration.

## Verification checklist

- [ ] Host can register a player priced at ₹0.
- [ ] Host can edit an unsold player's price to ₹0.
- [ ] Negative and decimal base prices are rejected.
- [ ] A positive-price lottery player is never allocated to a team with insufficient remaining purse.
- [ ] A ₹0 lottery player may be allocated to a team with ₹0 remaining, if it has an open squad slot.
- [ ] A team at its squad limit is never eligible.
- [ ] Female players prioritize teams with zero female players; within that group more open slots mean higher draw weight.
- [ ] Male players cannot take the last available slot from a team that still needs a female. They are also blocked if their assignment would leave fewer female-or-unclassified lottery candidates than teams still needing a female.
- [ ] Male assignments preserve enough purse to afford the highest-priced remaining female-or-unclassified candidate for teams still needing a female.
- [ ] Female assignments are blocked when the remaining female-or-unclassified candidate pool cannot cover the other teams still needing a female.
- [ ] A team that already has a female is counted from its recorded SOLD roster.
- [ ] A team with one slot remaining can receive a female but not a male if it still needs a female.
- [ ] A maxed-out team is never selected.
- [ ] If the female quota cannot be met from remaining players/capacity, the UI shows a warning and leaves the lottery incomplete.
- [ ] Two simultaneous calls for the same player cannot create duplicate assignments or duplicate purse deductions.
- [ ] Simulated database write failure leaves player, purse, sale ledger and auction-state values unchanged.
- [ ] Lottery starts automatically after two unsold re-auction passes.
- [ ] Host can manually start the lottery early, including during an active lot; the active player is closed as unsold and its bids remain historical only.
- [ ] Host can stop and resume the lottery.
- [ ] If the selected player has no safe eligible team, the modal shows a warning and the player remains unsold; the confirmed gender is retained for later eligibility checks.
- [ ] Bulk history cleanup deletes archives and audit records with explicit `WHERE` predicates only.
- [ ] Individual archive and audit deletion still work.
- [ ] Active players, teams, bids, sales, purses and captain accounts remain unchanged by history cleanup.
- [ ] Vercel uses the same Supabase project where the migration was run.

## Build and local test

```bash
cp .env.example .env
npm install
npm run dev
npm run build
```

A successful frontend build does not verify a live Supabase deployment. Test the migration in the intended Supabase project and run the checklist with temporary test data before the real auction.
