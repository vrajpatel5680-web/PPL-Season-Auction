-- Society Auction Manager: public read-only guest access
-- Apply ONCE after schema.sql and annual_auction_upgrade.sql.
-- Guests use the Supabase anon role. They can read current public auction data only.
-- They cannot read profiles, bidder user IDs, archives, audit records, or perform writes.

begin;

grant usage on schema public to anon;

-- Ensure RLS is active even if this migration is applied to a partially upgraded project.
alter table public.teams enable row level security;
alter table public.players enable row level security;
alter table public.bids enable row level security;
alter table public.auction_state enable row level security;
alter table public.auction_settings enable row level security;

-- Remove any broad PUBLIC/anon table grants first. Re-grant only the columns that
-- the public viewer needs. Authenticated app users retain read access for the app.
revoke all on table public.teams, public.players, public.bids,
  public.auction_state, public.auction_settings
  from public, anon;

revoke all on table public.profiles, public.auction_archives,
  public.auction_admin_audit, public.auction_sales
  from public, anon;

-- Preserve the signed-in host/captain app's read access; RLS continues to limit rows.
grant select on table public.profiles, public.auction_archives,
  public.auction_admin_audit to authenticated;

-- Public team standings/details.
grant select (id, name, captain_name, purse, initial_purse, logo_url, created_at)
  on table public.teams to anon;
grant select on table public.teams to authenticated;

drop policy if exists "anonymous guests can view teams" on public.teams;
create policy "anonymous guests can view teams" on public.teams
  for select to anon using (true);

-- Public player pool and sale status.
grant select (id, name, category, base_price, status, sold_to_team_id,
  sold_price, created_at, reauction_count)
  on table public.players to anon;
grant select on table public.players to authenticated;

drop policy if exists "anonymous guests can view players" on public.players;
create policy "anonymous guests can view players" on public.players
  for select to anon using (true);

-- Public recent bid activity. bidder_id is deliberately NOT granted to anon.
revoke select (bidder_id) on table public.bids from public, anon;
grant select (id, player_id, team_id, amount, created_at)
  on table public.bids to anon;
grant select on table public.bids to authenticated;

drop policy if exists "anonymous guests can view bids" on public.bids;
create policy "anonymous guests can view bids" on public.bids
  for select to anon using (true);

-- Current lot and live auction status.
grant select (id, status, current_player_id, current_bid,
  highest_bidder_team_id, lottery_active, lottery_round, updated_at)
  on table public.auction_state to anon;
grant select on table public.auction_state to authenticated;

drop policy if exists "anonymous guests can view auction state" on public.auction_state;
create policy "anonymous guests can view auction state" on public.auction_state
  for select to anon using (true);

-- Public-facing configuration only; no archives or audit data.
grant select (id, season_name, required_team_count, max_players, squad_size,
  max_reauction_rounds, default_purse, bid_increments)
  on table public.auction_settings to anon;
grant select on table public.auction_settings to authenticated;

drop policy if exists "anonymous guests can view auction settings" on public.auction_settings;
create policy "anonymous guests can view auction settings" on public.auction_settings
  for select to anon using (true);

-- Explicitly ensure the anonymous role cannot mutate any auction records.
revoke insert, update, delete, truncate, references, trigger
  on table public.teams, public.players, public.bids,
  public.auction_state, public.auction_settings
  from public, anon;

-- The pre-existing registration view remains limited to team IDs and names.
grant select on public.team_registration_list to anon;

notify pgrst, 'reload schema';
commit;
