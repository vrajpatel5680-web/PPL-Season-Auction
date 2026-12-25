-- Society Auction Manager: annual, website-configurable auction upgrade
-- Apply ONCE to the existing Supabase project after the original schema.
-- This replaces the older feature-upgrade and delete/restart fix SQL files.
-- It preserves existing teams, users, players, and team logos.

begin;

-- ---------------------------------------------------------------------------
-- 1. Website-managed settings and auditable archives
-- ---------------------------------------------------------------------------
create table if not exists public.auction_settings (
  id smallint primary key default 1 check (id = 1),
  season_name text not null default 'Society Auction',
  required_team_count integer not null default 5 check (required_team_count between 2 and 30),
  max_players integer not null default 45 check (max_players between 1 and 500),
  squad_size integer not null default 9 check (squad_size between 1 and 100),
  max_reauction_rounds integer not null default 2 check (max_reauction_rounds between 0 and 5),
  default_purse bigint not null default 50000 check (default_purse > 0),
  bid_increments bigint[] not null default array[1000,2000,5000]::bigint[],
  updated_at timestamptz not null default now()
);

alter table public.auction_settings add column if not exists max_reauction_rounds integer not null default 2 check (max_reauction_rounds between 0 and 5);
alter table public.auction_settings alter column max_reauction_rounds set default 2;
insert into public.auction_settings(id, season_name, required_team_count, max_players, squad_size, max_reauction_rounds, default_purse)
values (1, 'Society Auction', 5, 45, 9, 2, 50000)
on conflict (id) do nothing;

-- Preserve the old season/run snapshot before a restart or new season.
create table if not exists public.auction_archives (
  id uuid primary key default gen_random_uuid(),
  archived_at timestamptz not null default now(),
  archived_by uuid references auth.users(id),
  snapshot jsonb not null
);

-- Audit destructive host actions so a mistaken deletion can at least be reviewed.
create table if not exists public.auction_admin_audit (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  actor_id uuid references auth.users(id),
  action text not null,
  entity_type text not null,
  entity_id uuid,
  snapshot jsonb not null default '{}'::jsonb
);

alter table public.auction_settings enable row level security;
alter table public.auction_archives enable row level security;
alter table public.auction_admin_audit enable row level security;

drop policy if exists "authenticated read auction settings" on public.auction_settings;
create policy "authenticated read auction settings" on public.auction_settings
  for select to authenticated using (true);

drop policy if exists "host reads auction archives" on public.auction_archives;
create policy "host reads auction archives" on public.auction_archives
  for select to authenticated using (public.is_host());

drop policy if exists "host reads admin audit" on public.auction_admin_audit;
create policy "host reads admin audit" on public.auction_admin_audit
  for select to authenticated using (public.is_host());

grant select on public.auction_settings, public.auction_archives, public.auction_admin_audit to authenticated;
revoke insert, update, delete on public.auction_settings, public.auction_archives, public.auction_admin_audit from anon, authenticated;

-- Anonymous visitors only need team ids/names for the captain registration selector.
create or replace view public.team_registration_list as
select id, name from public.teams;
grant select on public.team_registration_list to anon, authenticated;
revoke select on public.teams from public, anon;
grant select on public.teams to authenticated;
drop policy if exists "public team list for captain registration" on public.teams;

alter table public.teams add column if not exists logo_url text;
alter table public.players add column if not exists reauction_count integer not null default 0;
alter table public.auction_state add column if not exists lottery_active boolean not null default false;
alter table public.auction_state add column if not exists lottery_round integer not null default 0;
alter table public.auction_state drop constraint if exists auction_state_status_check;
alter table public.auction_state add constraint auction_state_status_check
  check (status in ('setup','live','paused','completed','lottery'));
-- The requested flow always runs two complete unsold re-auction passes before lottery.
update public.auction_settings set max_reauction_rounds = 2 where id = 1;
create index if not exists bids_player_created_idx on public.bids(player_id, created_at desc);
create index if not exists bids_team_created_idx on public.bids(team_id, created_at desc);
create index if not exists sales_active_team_idx on public.auction_sales(team_id) where reversed_at is null;

-- Profile role/team assignment must never be editable by a browser client.
revoke update on public.profiles from anon, authenticated;
-- Captains can read only their own profile; the host can read profiles to assign accounts.
drop policy if exists "read profiles" on public.profiles;
drop policy if exists "users read own profile and host reads profiles" on public.profiles;
create policy "users read own profile and host reads profiles" on public.profiles
  for select to authenticated using (id = auth.uid() or public.is_host());

-- Keep the existing team-logo feature working on both existing and fresh projects.
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('team-logos', 'team-logos', true, 3145728, array['image/png','image/jpeg','image/webp'])
on conflict (id) do update set public = true, file_size_limit = 3145728,
  allowed_mime_types = array['image/png','image/jpeg','image/webp'];

drop policy if exists "public can view team logos" on storage.objects;
create policy "public can view team logos" on storage.objects
  for select using (bucket_id = 'team-logos');
drop policy if exists "team members can upload their team logo" on storage.objects;
create policy "team members can upload their team logo" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'team-logos' and (
      public.is_host() or (storage.foldername(name))[1] = (
        select team_id::text from public.profiles where id = auth.uid() and role = 'captain'
      )
    )
  );
drop policy if exists "team members can update their team logo" on storage.objects;
create policy "team members can update their team logo" on storage.objects
  for update to authenticated using (
    bucket_id = 'team-logos' and (
      public.is_host() or (storage.foldername(name))[1] = (
        select team_id::text from public.profiles where id = auth.uid() and role = 'captain'
      )
    )
  ) with check (
    bucket_id = 'team-logos' and (
      public.is_host() or (storage.foldername(name))[1] = (
        select team_id::text from public.profiles where id = auth.uid() and role = 'captain'
      )
    )
  );
drop policy if exists "host can delete team logos" on storage.objects;
create policy "host can delete team logos" on storage.objects
  for delete to authenticated using (bucket_id = 'team-logos' and public.is_host());

-- ---------------------------------------------------------------------------
-- 2. Host-only configuration and CRUD functions
-- ---------------------------------------------------------------------------
drop function if exists public.update_auction_settings(text,integer,integer,integer,bigint,bigint[]);
drop function if exists public.update_auction_settings(text,integer,integer,integer,integer,bigint,bigint[]);
create or replace function public.update_auction_settings(
  p_season_name text,
  p_required_team_count integer,
  p_max_players integer,
  p_squad_size integer,
  p_max_reauction_rounds integer,
  p_default_purse bigint,
  p_bid_increments bigint[]
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_team_count integer;
  v_player_count integer;
  v_max_squad integer;
  v_step bigint;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if nullif(trim(p_season_name), '') is null then raise exception 'Season name is required'; end if;
  if p_required_team_count not between 2 and 30 then raise exception 'Team count must be between 2 and 30'; end if;
  if p_max_players not between 1 and 500 then raise exception 'Maximum players must be between 1 and 500'; end if;
  if p_squad_size not between 1 and 100 or p_squad_size > p_max_players then raise exception 'Invalid squad size'; end if;
  if p_max_reauction_rounds is distinct from 2 then raise exception 'Lottery starts after exactly two unsold re-auction rounds'; end if;
  if p_default_purse <= 0 then raise exception 'Default purse must be greater than zero'; end if;
  if coalesce(cardinality(p_bid_increments), 0) < 1 or cardinality(p_bid_increments) > 8 then
    raise exception 'Enter between 1 and 8 bid increments';
  end if;
  foreach v_step in array p_bid_increments loop
    if v_step <= 0 then raise exception 'Bid increments must be positive'; end if;
  end loop;
  if (select count(distinct step) from unnest(p_bid_increments) as t(step)) <> cardinality(p_bid_increments) then
    raise exception 'Bid increments must be unique';
  end if;

  select count(*) into v_team_count from public.teams;
  select count(*) into v_player_count from public.players;
  if p_required_team_count < v_team_count then
    raise exception 'Delete extra teams before reducing the required team count';
  end if;
  if p_max_players < v_player_count then
    raise exception 'Delete extra players before reducing the maximum player count';
  end if;
  select coalesce(max(c), 0) into v_max_squad
  from (select count(*) as c from public.players where status = 'sold' group by sold_to_team_id) s;
  if p_squad_size < v_max_squad then
    raise exception 'Squad size cannot be lower than a team squad already purchased';
  end if;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close or clear the current player before changing auction settings';
  end if;

  update public.auction_settings
  set season_name = trim(p_season_name),
      required_team_count = p_required_team_count,
      max_players = p_max_players,
      squad_size = p_squad_size,
      max_reauction_rounds = p_max_reauction_rounds,
      default_purse = p_default_purse,
      bid_increments = p_bid_increments,
      updated_at = now()
  where id = 1;
end;
$$;

create or replace function public.add_auction_team(
  p_name text, p_captain_name text, p_initial_purse bigint default null
) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_settings public.auction_settings%rowtype;
  v_id uuid;
  v_count integer;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the current lot before adding teams';
  end if;
  select count(*) into v_count from public.teams;
  if v_count >= v_settings.required_team_count then raise exception 'Configured team limit reached'; end if;
  if nullif(trim(p_name), '') is null or nullif(trim(p_captain_name), '') is null then
    raise exception 'Team and captain names are required';
  end if;
  if coalesce(p_initial_purse, v_settings.default_purse) <= 0 then raise exception 'Purse must be greater than zero'; end if;
  insert into public.teams(name, captain_name, purse, initial_purse)
  values(trim(p_name), trim(p_captain_name), coalesce(p_initial_purse, v_settings.default_purse),
         coalesce(p_initial_purse, v_settings.default_purse))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.update_auction_team(
  p_team_id uuid, p_name text, p_captain_name text, p_initial_purse bigint
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_spent bigint;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the active lot before editing team details';
  end if;
  if nullif(trim(p_name), '') is null or nullif(trim(p_captain_name), '') is null then
    raise exception 'Team and captain names are required';
  end if;
  if p_initial_purse <= 0 then raise exception 'Purse must be greater than zero'; end if;
  select coalesce(sum(amount), 0) into v_spent
  from public.auction_sales where team_id = p_team_id and reversed_at is null;
  if not exists (select 1 from public.teams where id = p_team_id) then raise exception 'Team not found'; end if;
  if p_initial_purse < v_spent then raise exception 'Starting purse cannot be lower than this team''s active purchases'; end if;

  update public.teams
  set name = trim(p_name), captain_name = trim(p_captain_name),
      initial_purse = p_initial_purse, purse = p_initial_purse - v_spent
  where id = p_team_id;
end;
$$;

create or replace function public.assign_team_captain(p_team_id uuid, p_profile_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close the active lot before changing captain assignment';
  end if;
  if not exists (select 1 from public.teams where id = p_team_id) then raise exception 'Team not found'; end if;
  if p_profile_id is not null then
    if not exists (
      select 1 from public.profiles
      where id = p_profile_id and role = 'captain' and (team_id is null or team_id = p_team_id)
    ) then
      raise exception 'Choose an unassigned captain account or the current team captain';
    end if;
  end if;
  update public.profiles set team_id = null where team_id = p_team_id and id is distinct from p_profile_id;
  if p_profile_id is not null then
    update public.profiles set team_id = p_team_id where id = p_profile_id and role = 'captain';
  end if;
end;
$$;

create or replace function public.delete_auction_team(p_team_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_team jsonb;
  v_profiles jsonb;
  v_players jsonb;
  v_sales jsonb;
  v_bids jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id is not null) then
    raise exception 'Close or clear the active lot before deleting a team';
  end if;
  select to_jsonb(t) into v_team from public.teams t where t.id = p_team_id for update;
  if v_team is null then raise exception 'Team not found'; end if;
  select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) into v_profiles
    from public.profiles p where p.team_id = p_team_id;
  select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) into v_players
    from public.players p where p.sold_to_team_id = p_team_id;
  select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) into v_sales
    from public.auction_sales s where s.team_id = p_team_id
      or s.player_id in (select id from public.players where sold_to_team_id = p_team_id);
  select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) into v_bids
    from public.bids b where b.team_id = p_team_id
      or b.player_id in (select id from public.players where sold_to_team_id = p_team_id);
  insert into public.auction_admin_audit(actor_id, action, entity_type, entity_id, snapshot)
  values (auth.uid(), 'delete', 'team', p_team_id,
          jsonb_build_object('team', v_team, 'profiles', v_profiles, 'players', v_players, 'sales', v_sales, 'bids', v_bids));

  -- Remove bids for players being released as well as bids submitted by the deleted team.
  delete from public.bids b
  using public.players p
  where b.player_id = p.id and p.sold_to_team_id = p_team_id;
  delete from public.auction_sales s
  using public.players p
  where s.player_id = p.id and p.sold_to_team_id = p_team_id;
  update public.players
  set status = 'available', sold_to_team_id = null, sold_price = null
  where sold_to_team_id = p_team_id;
  update public.profiles set team_id = null where team_id = p_team_id;
  delete from public.bids where team_id = p_team_id;
  delete from public.auction_sales where team_id = p_team_id;
  delete from public.teams where id = p_team_id;
end;
$$;

create or replace function public.add_auction_player(
  p_name text, p_category text, p_base_price bigint
) returns uuid
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_max_players integer;
  v_count integer;
  v_id uuid;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select max_players into v_max_players from public.auction_settings where id = 1;
  select count(*) into v_count from public.players;
  if v_count >= v_max_players then raise exception 'Configured player limit reached'; end if;
  if nullif(trim(p_name), '') is null then raise exception 'Player name is required'; end if;
  if p_base_price is null or p_base_price < 0 then raise exception 'Base price must be zero or greater'; end if;
  if exists (select 1 from public.auction_state where id = 1 and (current_player_id is not null or status = 'lottery')) then
    raise exception 'Close the current lot or finish the unsold lottery before adding players';
  end if;
  insert into public.players(name, category, base_price, status)
  values(trim(p_name), coalesce(nullif(trim(p_category), ''), 'Player'), p_base_price, 'available')
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.update_auction_player(
  p_player_id uuid, p_name text, p_category text, p_base_price bigint
) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if nullif(trim(p_name), '') is null or p_base_price is null or p_base_price < 0 then raise exception 'Valid player name and a base price of zero or more are required'; end if;
  if exists (select 1 from public.players where id = p_player_id and status = 'sold') then
    raise exception 'Sold player details are locked; delete and re-register if required';
  end if;
  if exists (select 1 from public.auction_state where id = 1 and current_player_id = p_player_id) then
    raise exception 'Close or clear the current lot before editing this player';
  end if;
  update public.players
  set name = trim(p_name), category = coalesce(nullif(trim(p_category), ''), 'Player'), base_price = p_base_price
  where id = p_player_id;
  if not found then raise exception 'Player not found'; end if;
end;
$$;

-- A sold player can be removed. Any active sale is refunded before the player,
-- bids, and sale rows are removed; the complete pre-delete snapshot is audited.
create or replace function public.delete_auction_player(p_player_id uuid)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_player jsonb;
  v_bids jsonb;
  v_sales jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select to_jsonb(p) into v_player from public.players p where p.id = p_player_id for update;
  if v_player is null then raise exception 'Player not found'; end if;
  select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) into v_bids
    from public.bids b where b.player_id = p_player_id;
  select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) into v_sales
    from public.auction_sales s where s.player_id = p_player_id;
  insert into public.auction_admin_audit(actor_id, action, entity_type, entity_id, snapshot)
  values (auth.uid(), 'delete', 'player', p_player_id,
          jsonb_build_object('player', v_player, 'bids', v_bids, 'sales', v_sales));

  -- Refund this player's active sale amount to the purchasing team(s).
  update public.teams t
  set purse = least(t.initial_purse, t.purse + refunds.total_amount)
  from (
    select team_id, sum(amount)::bigint as total_amount
    from public.auction_sales
    where player_id = p_player_id and reversed_at is null
    group by team_id
  ) refunds
  where t.id = refunds.team_id;

  update public.auction_state
  set status = case when status in ('live', 'completed') then 'paused' else status end,
      current_player_id = null, current_bid = 0, highest_bidder_team_id = null, updated_at = now()
  where id = 1 and (current_player_id = p_player_id or status = 'completed');

  delete from public.bids where player_id = p_player_id;
  delete from public.auction_sales where player_id = p_player_id;
  delete from public.players where id = p_player_id;
  if not found then raise exception 'Player could not be deleted'; end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Auction runtime: configurable team/player/squad limits and bid increments
-- ---------------------------------------------------------------------------
create or replace function public.place_bid(p_team_id uuid, p_amount bigint)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  t public.teams%rowtype;
  v_count integer;
  v_settings public.auction_settings%rowtype;
  v_increment bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'captain' and team_id = p_team_id) then
    raise exception 'You can only bid for your own team';
  end if;
  select * into a from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  if a.status <> 'live' or a.current_player_id is null then raise exception 'Bidding is not open'; end if;
  if a.highest_bidder_team_id = p_team_id then raise exception 'Another team must bid before your next bid'; end if;
  v_increment := p_amount - a.current_bid;
  if not (v_increment = any(v_settings.bid_increments)) then
    raise exception 'Choose one of the configured bid increments';
  end if;
  select * into t from public.teams where id = p_team_id for update;
  if not found then raise exception 'Team not found'; end if;
  select count(*) into v_count from public.players where sold_to_team_id = p_team_id;
  if v_count >= v_settings.squad_size then raise exception 'Your squad has reached its configured size'; end if;
  if p_amount > t.purse then raise exception 'Bid exceeds your remaining purse'; end if;
  insert into public.bids(player_id, team_id, amount, bidder_id)
  values (a.current_player_id, p_team_id, p_amount, auth.uid());
  update public.auction_state set current_bid = p_amount, highest_bidder_team_id = p_team_id, updated_at = now()
  where id = 1;
end;
$$;

create or replace function public.start_auction()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_teams integer;
  v_players integer;
  v_sold integer;
  v_next public.players%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  select count(*) into v_teams from public.teams;
  select count(*) into v_players from public.players;
  select count(*) into v_sold from public.players where status = 'sold';
  if v_teams <> v_settings.required_team_count then
    raise exception 'Create exactly % teams before starting', v_settings.required_team_count;
  end if;
  if v_players < 1 then raise exception 'Register at least one player before starting'; end if;
  if v_players > v_settings.max_players then raise exception 'Configured player limit exceeded'; end if;

  if a.status = 'lottery' then
    if exists (select 1 from public.players where status = 'unsold') then
      update public.auction_state set lottery_active = true, updated_at = now() where id = 1;
    else
      update public.auction_state set status = 'completed', lottery_active = false, updated_at = now() where id = 1;
    end if;
    return;
  end if;

  if v_sold >= v_players then
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, lottery_active = false, updated_at = now() where id = 1;
    return;
  end if;
  if a.current_player_id is not null then
    update public.auction_state set status = 'live', updated_at = now() where id = 1;
    return;
  end if;
  if not exists (select 1 from public.players where status = 'available') then
    update public.players set status = 'available', reauction_count = reauction_count + 1
    where status = 'unsold' and sold_to_team_id is null and reauction_count < v_settings.max_reauction_rounds;
  end if;
  select * into v_next from public.players where status = 'available' order by random() limit 1;
  if not found then
    if exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null) then
      update public.auction_state set status = 'lottery', current_player_id = null,
        current_bid = 0, highest_bidder_team_id = null, lottery_active = true,
        lottery_round = 0, updated_at = now() where id = 1;
    else
      update public.auction_state set status = 'completed', current_player_id = null,
        current_bid = 0, highest_bidder_team_id = null, lottery_active = false, updated_at = now() where id = 1;
    end if;
    return;
  end if;
  update public.players set status = 'live' where id = v_next.id;
  update public.auction_state set status = 'live', current_player_id = v_next.id,
    current_bid = v_next.base_price, highest_bidder_team_id = null,
    lottery_active = false, updated_at = now() where id = 1;
end;
$$;

create or replace function public.close_lot(p_sold boolean default true)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_count integer;
  v_sold integer;
  v_total_players integer;
  v_next public.players%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id = 1 for update;
  select * into v_settings from public.auction_settings where id = 1;
  if a.current_player_id is null then raise exception 'No player on the block'; end if;
  if p_sold and a.highest_bidder_team_id is null then
    raise exception 'No bid recorded; mark this player unsold instead';
  end if;
  if p_sold and a.highest_bidder_team_id is not null then
    select count(*) into v_count from public.players where sold_to_team_id = a.highest_bidder_team_id;
    if v_count >= v_settings.squad_size then raise exception 'Winning team already has its configured squad size'; end if;
    update public.teams set purse = purse - a.current_bid
    where id = a.highest_bidder_team_id and purse >= a.current_bid;
    if not found then raise exception 'Winning team purse is insufficient'; end if;
    update public.players set status = 'sold', sold_to_team_id = a.highest_bidder_team_id,
      sold_price = a.current_bid where id = a.current_player_id;
    insert into public.auction_sales(player_id, team_id, amount)
    values (a.current_player_id, a.highest_bidder_team_id, a.current_bid);
  else
    update public.players set status = 'unsold', sold_to_team_id = null, sold_price = null
    where id = a.current_player_id;
  end if;

  select count(*) into v_sold from public.players where status = 'sold';
  select count(*) into v_total_players from public.players;
  if v_total_players = 0 or v_sold >= v_total_players then
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, lottery_active = false, updated_at = now() where id = 1;
    return;
  end if;

  if not exists (select 1 from public.players where status = 'available') then
    update public.players set status = 'available', reauction_count = reauction_count + 1
    where status = 'unsold' and sold_to_team_id is null and reauction_count < v_settings.max_reauction_rounds;
  end if;
  select * into v_next from public.players where status = 'available' order by random() limit 1;
  if found then
    update public.players set status = 'live' where id = v_next.id;
    update public.auction_state set status = 'live', current_player_id = v_next.id,
      current_bid = v_next.base_price, highest_bidder_team_id = null,
      lottery_active = false, updated_at = now() where id = 1;
  elsif exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null) then
    update public.auction_state set status = 'lottery', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, lottery_active = true,
      lottery_round = 0, updated_at = now() where id = 1;
  else
    update public.auction_state set status = 'completed', current_player_id = null,
      current_bid = 0, highest_bidder_team_id = null, lottery_active = false, updated_at = now() where id = 1;
  end if;
end;
$$;

-- Each call assigns one unsold player at base price. Team selection is random,
-- weighted by the number of open squad places (more space = higher probability).
create or replace function public.run_unsold_lottery_round()
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  a public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_player public.players%rowtype;
  v_team_id uuid;
  v_team_name text;
  v_remaining boolean;
  v_unsold_remaining boolean;
  v_next_round integer;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id = 1 for update;
  if a.status <> 'lottery' or not a.lottery_active then
    return jsonb_build_object('active', false, 'assigned', false, 'message', 'Lottery is not active');
  end if;
  select * into v_settings from public.auction_settings where id = 1;

  select p.* into v_player
  from public.players p
  where p.status = 'unsold' and p.sold_to_team_id is null
    and exists (
      select 1 from public.teams t
      where t.purse >= p.base_price
        and (select count(*) from public.players sp where sp.sold_to_team_id = t.id and sp.status = 'sold') < v_settings.squad_size
    )
  order by random()
  limit 1
  for update;

  if not found then
    if exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null) then
      update public.auction_state set lottery_active = false, status = 'lottery', updated_at = now() where id = 1;
      return jsonb_build_object('active', false, 'assigned', false, 'message', 'Unsold players remain, but no team has an affordable open squad place');
    else
      update public.auction_state set lottery_active = false, status = 'completed', updated_at = now() where id = 1;
      return jsonb_build_object('active', false, 'assigned', false, 'message', 'All players have been sold');
    end if;
  end if;

  with capacities as (
    select t.id, (v_settings.squad_size - count(p.id))::integer as free_slots
    from public.teams t
    left join public.players p on p.sold_to_team_id = t.id and p.status = 'sold'
    where t.purse >= v_player.base_price
    group by t.id, t.purse
    having count(p.id) < v_settings.squad_size
  ), ranked as (
    select id, sum(free_slots) over (order by id) as cumulative_slots from capacities
  ), total as (
    select sum(free_slots) as total_slots from capacities
  ), draw as (
    select floor(random() * total_slots)::integer + 1 as slot_number from total where total_slots > 0
  )
  select ranked.id into v_team_id
  from ranked cross join draw
  where ranked.cumulative_slots >= draw.slot_number
  order by ranked.cumulative_slots
  limit 1;

  if v_team_id is null then
    if exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null) then
      update public.auction_state set lottery_active = false, status = 'lottery', updated_at = now() where id = 1;
      return jsonb_build_object('active', false, 'assigned', false, 'message', 'Unsold players remain, but no team has an affordable open squad place');
    else
      update public.auction_state set lottery_active = false, status = 'completed', updated_at = now() where id = 1;
      return jsonb_build_object('active', false, 'assigned', false, 'message', 'All players have been sold');
    end if;
  end if;

  select name into v_team_name from public.teams where id = v_team_id;
  update public.teams set purse = purse - v_player.base_price where id = v_team_id;
  update public.players set status = 'sold', sold_to_team_id = v_team_id, sold_price = v_player.base_price where id = v_player.id;
  insert into public.auction_sales(player_id, team_id, amount) values (v_player.id, v_team_id, v_player.base_price);

  select exists (
    select 1 from public.players p
    where p.status = 'unsold' and p.sold_to_team_id is null
      and exists (
        select 1 from public.teams t
        where t.purse >= p.base_price
          and (select count(*) from public.players sp where sp.sold_to_team_id = t.id and sp.status = 'sold') < v_settings.squad_size
      )
  ) into v_remaining;
  select exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null)
    into v_unsold_remaining;
  update public.auction_state
  set lottery_round = lottery_round + 1,
      lottery_active = v_remaining,
      status = case when v_remaining or v_unsold_remaining then 'lottery' else 'completed' end,
      updated_at = now()
  where id = 1
  returning lottery_round into v_next_round;

  return jsonb_build_object(
    'active', v_remaining, 'assigned', true, 'remaining_unsold', v_unsold_remaining,
    'player_name', v_player.name, 'team_name', v_team_name,
    'price', v_player.base_price, 'round', v_next_round
  );
end;
$$;

create or replace function public.stop_unsold_lottery()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if not exists (select 1 from public.auction_state where id = 1 and status = 'lottery') then
    raise exception 'Lottery is not active';
  end if;
  update public.auction_state set lottery_active = false, updated_at = now() where id = 1;
end;
$$;

create or replace function public.undo_last_sale()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  s public.auction_sales%rowtype;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select * into s from public.auction_sales
  where reversed_at is null order by sold_at desc limit 1 for update;
  if not found then raise exception 'No sale to undo'; end if;
  update public.teams set purse = purse + s.amount where id = s.team_id;
  update public.players set status = 'available', sold_to_team_id = null, sold_price = null
  where id = s.player_id;
  update public.auction_sales set reversed_at = now() where id = s.id;
end;
$$;

create or replace function public.pause_auction()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  if not exists (select 1 from public.auction_state where id = 1 and status = 'live') then
    raise exception 'Auction is not currently live';
  end if;
  update public.auction_state set status = 'paused', updated_at = now() where id = 1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Restart current auction or create a fresh season from the website
-- ---------------------------------------------------------------------------
create or replace function public.restart_auction()
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_snapshot jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select jsonb_build_object(
    'archive_type', 'auction_restart', 'season_name', (select season_name from public.auction_settings where id = 1),
    'archived_at', now(),
    'settings', (select to_jsonb(s) from public.auction_settings s where id = 1),
    'teams', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.teams t),
    'players', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.players p),
    'bids', (select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) from public.bids b),
    'sales', (select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) from public.auction_sales s),
    'auction_state', (select to_jsonb(a) from public.auction_state a where id = 1)
  ) into v_snapshot;
  insert into public.auction_archives(archived_by, snapshot) values (auth.uid(), v_snapshot);

  update public.auction_state set status = 'setup', current_player_id = null,
    current_bid = 0, highest_bidder_team_id = null, lottery_active = false, lottery_round = 0, updated_at = now() where id = 1;
  delete from public.bids where id is not null;
  delete from public.auction_sales where id is not null;
  update public.players set status = 'available', sold_to_team_id = null, sold_price = null,
    reauction_count = 0 where id is not null;
  update public.teams set purse = initial_purse where id is not null;
end;
$$;

create or replace function public.start_new_auction_season(p_season_name text)
returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_snapshot jsonb;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  if nullif(trim(p_season_name), '') is null then raise exception 'Enter the new season name'; end if;
  perform 1 from public.auction_state where id = 1 for update;
  select jsonb_build_object(
    'archive_type', 'new_season', 'season_name', (select season_name from public.auction_settings where id = 1),
    'archived_at', now(),
    'settings', (select to_jsonb(s) from public.auction_settings s where id = 1),
    'teams', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.teams t),
    'players', (select coalesce(jsonb_agg(to_jsonb(p)), '[]'::jsonb) from public.players p),
    'bids', (select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) from public.bids b),
    'sales', (select coalesce(jsonb_agg(to_jsonb(s)), '[]'::jsonb) from public.auction_sales s),
    'auction_state', (select to_jsonb(a) from public.auction_state a where id = 1)
  ) into v_snapshot;
  insert into public.auction_archives(archived_by, snapshot) values (auth.uid(), v_snapshot);

  update public.auction_state set status = 'setup', current_player_id = null,
    current_bid = 0, highest_bidder_team_id = null, lottery_active = false, lottery_round = 0, updated_at = now() where id = 1;
  delete from public.bids where id is not null;
  delete from public.auction_sales where id is not null;
  delete from public.players where id is not null;
  update public.teams set purse = initial_purse where id is not null;
  update public.auction_settings set season_name = trim(p_season_name), updated_at = now() where id = 1;
end;
$$;

-- Existing logo-upload RPC, retained for compatibility with the current frontend.
create or replace function public.set_team_logo(p_team_id uuid, p_logo_url text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if not (public.is_host() or exists (
    select 1 from public.profiles where id = auth.uid() and role = 'captain' and team_id = p_team_id
  )) then
    raise exception 'You can only update your own team logo';
  end if;
  if p_logo_url not like '%/storage/v1/object/public/team-logos/%' then raise exception 'Invalid team logo URL'; end if;
  update public.teams set logo_url = p_logo_url where id = p_team_id;
  if not found then raise exception 'Team not found'; end if;
end;
$$;

-- Add host-visible configuration and archive tables to Realtime when available.
do $$
declare
  tbl text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach tbl in array array['teams','players','bids','auction_state','auction_sales','auction_settings','auction_archives','auction_admin_audit'] loop
      if not exists (
        select 1 from pg_publication_tables
        where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = tbl
      ) then
        execute format('alter publication supabase_realtime add table public.%I', tbl);
      end if;
    end loop;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 5. Lock down table writes and RPC execution.
-- Browser clients read the tables; all auction mutations go through host-checked
-- SECURITY DEFINER functions. Captain registration writes profiles via the
-- trusted auth trigger, not a browser table insert.
-- ---------------------------------------------------------------------------
drop policy if exists "host manages teams" on public.teams;
drop policy if exists "host manages players" on public.players;
drop policy if exists "captain profile insert" on public.profiles;
drop policy if exists "host updates profiles" on public.profiles;
drop policy if exists "captain bid insert via rpc only" on public.bids;
drop policy if exists "host controls auction" on public.auction_state;
revoke insert, update, delete, truncate on public.teams, public.profiles, public.players,
  public.bids, public.auction_state, public.auction_sales from public, anon, authenticated;

revoke all on function public.update_auction_settings(text,integer,integer,integer,integer,bigint,bigint[]) from public, anon;
revoke all on function public.add_auction_team(text,text,bigint) from public, anon;
revoke all on function public.update_auction_team(uuid,text,text,bigint) from public, anon;
revoke all on function public.assign_team_captain(uuid,uuid) from public, anon;
revoke all on function public.delete_auction_team(uuid) from public, anon;
revoke all on function public.add_auction_player(text,text,bigint) from public, anon;
revoke all on function public.update_auction_player(uuid,text,text,bigint) from public, anon;
revoke all on function public.delete_auction_player(uuid) from public, anon;
revoke all on function public.place_bid(uuid,bigint) from public, anon;
revoke all on function public.start_auction() from public, anon;
revoke all on function public.close_lot(boolean) from public, anon;
revoke all on function public.run_unsold_lottery_round() from public, anon;
revoke all on function public.stop_unsold_lottery() from public, anon;
revoke all on function public.undo_last_sale() from public, anon;
revoke all on function public.pause_auction() from public, anon;
revoke all on function public.restart_auction() from public, anon;
revoke all on function public.start_new_auction_season(text) from public, anon;
revoke all on function public.set_team_logo(uuid,text) from public, anon;

grant execute on function public.update_auction_settings(text,integer,integer,integer,integer,bigint,bigint[]) to authenticated;
grant execute on function public.add_auction_team(text,text,bigint) to authenticated;
grant execute on function public.update_auction_team(uuid,text,text,bigint) to authenticated;
grant execute on function public.assign_team_captain(uuid,uuid) to authenticated;
grant execute on function public.delete_auction_team(uuid) to authenticated;
grant execute on function public.add_auction_player(text,text,bigint) to authenticated;
grant execute on function public.update_auction_player(uuid,text,text,bigint) to authenticated;
grant execute on function public.delete_auction_player(uuid) to authenticated;
grant execute on function public.place_bid(uuid,bigint) to authenticated;
grant execute on function public.start_auction() to authenticated;
grant execute on function public.close_lot(boolean) to authenticated;
grant execute on function public.run_unsold_lottery_round() to authenticated;
grant execute on function public.stop_unsold_lottery() to authenticated;
grant execute on function public.undo_last_sale() to authenticated;
grant execute on function public.pause_auction() to authenticated;
grant execute on function public.restart_auction() to authenticated;
grant execute on function public.start_new_auction_season(text) to authenticated;
grant execute on function public.set_team_logo(uuid,text) to authenticated;

notify pgrst, 'reload schema';

commit;

# Society Auction Manager — release implementation guide

## Changes in this release

- Zero-price registration/editing works in the frontend and database; legacy constraints that require a positive base price are removed and replaced with `base_price >= 0`.
- The automatic unsold lottery begins after exactly two re-auction passes.
- The host has a **Start Lottery Now** button to skip remaining re-auction passes when no player is currently on the block, plus Stop and Resume controls.
- Lottery assignment requires both an open squad place and sufficient remaining purse for the specific player's base price. Teams with more eligible open slots receive proportionally higher random selection weight.
- Lottery assignments charge and record the player's base price. Zero-price players can be assigned to a team with zero remaining purse; positive-price players cannot be assigned to a team that cannot afford them.
- If no unsold player can be afforded by an eligible team, lottery state is paused and the player remains unsold. The app does not silently overdraw a purse or exceed squad size.
- Individual and bulk Auction History cleanup functions now have explicit `WHERE` clauses on every `DELETE` statement. Bulk cleanup only removes archive snapshots and host audit entries.
- Existing Player Pool price display/order, current-player recent bid filtering, sale history, archive downloads, guest read-only viewing, and Patel's 2027 footer remain in place.

## Existing deployment (current Vercel/Supabase site)

1. Back up Supabase and GitHub.
2. Run **only** `supabase/final_auction_bugfix_upgrade.sql` in Supabase SQL Editor. This migration includes the zero-price constraint repair, replacement player/auction/lottery RPCs, manual lottery start RPC, and corrected history cleanup functions.
3. Replace the GitHub repository contents with this project and push to the existing Vercel project.
4. Keep existing `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` settings unchanged.
5. Since guest viewing is already working, do not rerun the guest-access script unless its permissions were separately changed.

Do not run `schema.sql`, `auction_features_upgrade.sql`, `allow_zero_player_base_price.sql`, or the standalone `history_cleanup_upgrade.sql` as part of this update. They are older setup/helper files; the consolidated migration supersedes them.

## Fresh deployment

Run `supabase/schema.sql` once, then `supabase/annual_auction_upgrade.sql`, then `supabase/guest_viewer_access.sql`. The annual upgrade file includes the consolidated fixes at its end, so a separate final bug-fix migration is not required on a fresh database.

## Lottery state and safeguards

| Situation | Expected result |
|---|---|
| All players in a pass have been processed, unsold players remain, and fewer than two re-auction passes have run | Remaining unsold players are made available for the next re-auction pass. |
| The second re-auction pass is exhausted | Database changes the auction state to `lottery` and sets `lottery_active = true`. |
| Host starts lottery early with no active lot | Every remaining non-sold player is moved into the lottery pool; the re-auction passes are skipped. |
| Team has an open slot and purse >= selected player's base price | Team is eligible for the weighted random draw. |
| Team has zero purse and selected player's base price is positive | Team is not eligible. |
| Team has zero purse and selected player's base price is zero | Team is eligible if it has an open slot. |
| No remaining team can afford an unsold player and has an open slot | Lottery pauses; player remains unsold. Host can adjust purse/squad capacity and resume. |
| Host stops an active lottery | `lottery_active` becomes false; host can resume with the lottery button. |

Manual start is available even while a player is on the block. The host must confirm; the active lot is closed as unsold, current bids remain in the bid history but do not count as a sale, and every remaining non-sold player enters the lottery pool.

## Verification checklist

- [ ] Host can register a player priced at ₹0.
- [ ] Host can edit an unsold player's price to ₹0.
- [ ] Negative and decimal base prices are rejected.
- [ ] A positive-price lottery player is never allocated to a team with insufficient remaining purse.
- [ ] A ₹0 lottery player may be allocated to a team with ₹0 remaining, if it has an open squad slot.
- [ ] A team at its squad limit is never eligible.
- [ ] Teams with more eligible vacant places have higher random lottery weight.
- [ ] Lottery starts automatically after two unsold re-auction passes.
- [ ] Host can manually start the lottery early when no lot is active.
- [ ] Host can stop and resume the lottery.
- [ ] If no team can afford a remaining unsold player, lottery pauses without making an invalid sale.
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

-- Society Auction Manager: consolidated production bug-fix migration
-- Apply ONCE to an existing project after the annual auction upgrade.
-- This migration fixes zero-price registration, lottery affordability/capacity,
-- automatic lottery transition, manual host lottery start/resume, and history cleanup.
-- It does not delete or reset any current auction data.

begin;

-- ---------------------------------------------------------------------------
-- 1. Ensure player base prices may be zero, while rejecting negatives.
-- Drop every CHECK constraint on players whose expression mentions base_price.
-- This also removes differently named legacy constraints from earlier schemas.
-- ---------------------------------------------------------------------------
do $migration$
declare
  v_constraint record;
begin
  for v_constraint in
    select conname
    from pg_constraint
    where conrelid = 'public.players'::regclass
      and contype = 'c'
      and pg_get_constraintdef(oid) ilike '%base_price%'
  loop
    execute format('alter table public.players drop constraint %I', v_constraint.conname);
  end loop;
end
$migration$;

alter table public.players
  add constraint players_base_price_nonnegative_check check (base_price >= 0);

-- Keep the round and lottery columns available on upgraded installations.
alter table public.players
  add column if not exists reauction_count integer not null default 0;
alter table public.auction_state
  add column if not exists lottery_active boolean not null default false;
alter table public.auction_state
  add column if not exists lottery_round integer not null default 0;
alter table public.auction_state drop constraint if exists auction_state_status_check;
alter table public.auction_state
  add constraint auction_state_status_check
  check (status in ('setup','live','paused','completed','lottery'));

update public.auction_settings
set max_reauction_rounds = 2
where id = 1;

-- ---------------------------------------------------------------------------
-- 2. Player registration/edit RPCs: zero is valid; NULL/negative is invalid.
-- ---------------------------------------------------------------------------
create or replace function public.add_auction_player(
  p_name text,
  p_category text,
  p_base_price bigint
) returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_max_players integer;
  v_count integer;
  v_player_id uuid;
  v_state public.auction_state%rowtype;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if not found then
    raise exception 'Auction state is not initialized';
  end if;

  select max_players into v_max_players
  from public.auction_settings
  where id = 1;

  if v_max_players is null then
    raise exception 'Auction settings are not initialized';
  end if;

  select count(*) into v_count from public.players;
  if v_count >= v_max_players then
    raise exception 'Configured player limit reached';
  end if;

  if nullif(trim(p_name), '') is null then
    raise exception 'Player name is required';
  end if;

  if p_base_price is null or p_base_price < 0 then
    raise exception 'Base price must be zero or greater';
  end if;

  if v_state.current_player_id is not null or v_state.status = 'lottery' then
    raise exception 'Close the current lot or finish/stop the unsold lottery before adding players';
  end if;

  insert into public.players(name, category, base_price, status, reauction_count)
  values (
    trim(p_name),
    coalesce(nullif(trim(p_category), ''), 'Player'),
    p_base_price,
    'available',
    0
  )
  returning id into v_player_id;

  return v_player_id;
end;
$$;

create or replace function public.update_auction_player(
  p_player_id uuid,
  p_name text,
  p_category text,
  p_base_price bigint
) returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_state public.auction_state%rowtype;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if nullif(trim(p_name), '') is null then
    raise exception 'Player name is required';
  end if;

  if p_base_price is null or p_base_price < 0 then
    raise exception 'Base price must be zero or greater';
  end if;

  if exists (
    select 1 from public.players
    where id = p_player_id and status = 'sold'
  ) then
    raise exception 'Sold player details are locked; delete and re-register if required';
  end if;

  if v_state.current_player_id = p_player_id then
    raise exception 'Close or clear the current lot before editing this player';
  end if;

  update public.players
  set name = trim(p_name),
      category = coalesce(nullif(trim(p_category), ''), 'Player'),
      base_price = p_base_price
  where id = p_player_id;

  if not found then
    raise exception 'Player not found';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Auction progression. Re-auction exactly two complete unsold passes,
-- then enter the lottery automatically when no further re-auction players remain.
-- ---------------------------------------------------------------------------
create or replace function public.start_auction()
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_state public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_team_count integer;
  v_player_count integer;
  v_sold_count integer;
  v_next_player public.players%rowtype;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if not found then
    raise exception 'Auction state is not initialized';
  end if;

  select * into v_settings from public.auction_settings where id = 1;
  if not found then
    raise exception 'Auction settings are not initialized';
  end if;

  select count(*) into v_team_count from public.teams;
  select count(*) into v_player_count from public.players;
  select count(*) into v_sold_count from public.players where status = 'sold';

  if v_team_count <> v_settings.required_team_count then
    raise exception 'Create exactly % teams before starting', v_settings.required_team_count;
  end if;
  if v_player_count < 1 then
    raise exception 'Register at least one player before starting';
  end if;
  if v_player_count > v_settings.max_players then
    raise exception 'Configured player limit exceeded';
  end if;

  -- A paused active lot resumes without nominating a different player.
  if v_state.current_player_id is not null then
    update public.auction_state
    set status = 'live', updated_at = now()
    where id = 1 and status = 'paused';
    return;
  end if;

  -- A paused lottery resumes through the same state, then the host browser runs draws.
  if v_state.status = 'lottery' then
    if exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null) then
      update public.auction_state
      set lottery_active = true, updated_at = now()
      where id = 1;
    else
      update public.auction_state
      set status = 'completed', lottery_active = false, updated_at = now()
      where id = 1;
    end if;
    return;
  end if;

  if v_sold_count >= v_player_count then
    update public.auction_state
    set status = 'completed', current_player_id = null, current_bid = 0,
        highest_bidder_team_id = null, lottery_active = false, updated_at = now()
    where id = 1;
    return;
  end if;

  -- At the end of an auction pass, release the remaining unsold players for
  -- the next re-auction pass. reauction_count 0 -> 1 -> 2.
  if not exists (select 1 from public.players where status = 'available') then
    update public.players
    set status = 'available', reauction_count = reauction_count + 1
    where status = 'unsold'
      and sold_to_team_id is null
      and reauction_count < v_settings.max_reauction_rounds;
  end if;

  select * into v_next_player
  from public.players
  where status = 'available' and sold_to_team_id is null
  order by random()
  limit 1
  for update;

  if not found then
    if exists (select 1 from public.players where status = 'unsold' and sold_to_team_id is null) then
      update public.auction_state
      set status = 'lottery', current_player_id = null, current_bid = 0,
          highest_bidder_team_id = null, lottery_active = true, lottery_round = 0,
          updated_at = now()
      where id = 1;
    else
      update public.auction_state
      set status = 'completed', current_player_id = null, current_bid = 0,
          highest_bidder_team_id = null, lottery_active = false, updated_at = now()
      where id = 1;
    end if;
    return;
  end if;

  update public.players set status = 'live' where id = v_next_player.id;
  update public.auction_state
  set status = 'live', current_player_id = v_next_player.id,
      current_bid = v_next_player.base_price, highest_bidder_team_id = null,
      lottery_active = false, updated_at = now()
  where id = 1;
end;
$$;

create or replace function public.close_lot(p_sold boolean default true)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_state public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_player public.players%rowtype;
  v_team_player_count integer;
  v_sold_count integer;
  v_total_players integer;
  v_next_player public.players%rowtype;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if v_state.current_player_id is null then
    raise exception 'No player on the block';
  end if;

  select * into v_settings from public.auction_settings where id = 1;
  if not found then
    raise exception 'Auction settings are not initialized';
  end if;
  select * into v_player
  from public.players
  where id = v_state.current_player_id
  for update;

  if not found then
    raise exception 'Current player was not found';
  end if;

  if p_sold and v_state.highest_bidder_team_id is null then
    raise exception 'No bid recorded; mark this player unsold instead';
  end if;

  if p_sold then
    select count(*) into v_team_player_count
    from public.players
    where sold_to_team_id = v_state.highest_bidder_team_id
      and status = 'sold';

    if v_team_player_count >= v_settings.squad_size then
      raise exception 'Winning team already has its configured squad size';
    end if;

    update public.teams
    set purse = purse - v_state.current_bid
    where id = v_state.highest_bidder_team_id
      and purse >= v_state.current_bid;

    if not found then
      raise exception 'Winning team purse is insufficient';
    end if;

    update public.players
    set status = 'sold', sold_to_team_id = v_state.highest_bidder_team_id,
        sold_price = v_state.current_bid
    where id = v_state.current_player_id;

    insert into public.auction_sales(player_id, team_id, amount)
    values (v_state.current_player_id, v_state.highest_bidder_team_id, v_state.current_bid);
  else
    update public.players
    set status = 'unsold', sold_to_team_id = null, sold_price = null
    where id = v_state.current_player_id;
  end if;

  select count(*) into v_sold_count from public.players where status = 'sold';
  select count(*) into v_total_players from public.players;

  if v_total_players = 0 or v_sold_count >= v_total_players then
    update public.auction_state
    set status = 'completed', current_player_id = null, current_bid = 0,
        highest_bidder_team_id = null, lottery_active = false, updated_at = now()
    where id = 1;
    return;
  end if;

  -- When the current pass is exhausted, release all remaining unsold players
  -- for the next re-auction pass. When two passes have already run, no rows
  -- are released and the lottery starts automatically below.
  if not exists (select 1 from public.players where status = 'available') then
    update public.players
    set status = 'available', reauction_count = reauction_count + 1
    where status = 'unsold'
      and sold_to_team_id is null
      and reauction_count < v_settings.max_reauction_rounds;
  end if;

  select * into v_next_player
  from public.players
  where status = 'available' and sold_to_team_id is null
  order by random()
  limit 1
  for update;

  if found then
    update public.players set status = 'live' where id = v_next_player.id;
    update public.auction_state
    set status = 'live', current_player_id = v_next_player.id,
        current_bid = v_next_player.base_price, highest_bidder_team_id = null,
        lottery_active = false, updated_at = now()
    where id = 1;
  elsif exists (
    select 1 from public.players
    where status = 'unsold' and sold_to_team_id is null
  ) then
    update public.auction_state
    set status = 'lottery', current_player_id = null, current_bid = 0,
        highest_bidder_team_id = null, lottery_active = true, lottery_round = 0,
        updated_at = now()
    where id = 1;
  else
    update public.auction_state
    set status = 'completed', current_player_id = null, current_bid = 0,
        highest_bidder_team_id = null, lottery_active = false, updated_at = now()
    where id = 1;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Host can start the lottery early, even while a lot is active, or resume a
-- paused lottery. An active lot is closed as unsold; its bids remain historical
-- records but are not treated as a sale. All remaining players enter the lottery pool.
-- ---------------------------------------------------------------------------
create or replace function public.start_unsold_lottery()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_state public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_team_count integer;
  v_changed integer;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if not found then
    raise exception 'Auction state is not initialized';
  end if;

  select * into v_settings from public.auction_settings where id = 1;
  if not found then
    raise exception 'Auction settings are not initialized';
  end if;

  -- A host may force-start during a live lot. Mark the current player unsold,
  -- retain the bid records for audit/history, and clear the active lot state.
  if v_state.current_player_id is not null then
    update public.players
    set status = 'unsold', sold_to_team_id = null, sold_price = null
    where id = v_state.current_player_id and status <> 'sold';
    if not found then
      raise exception 'The active player could not be moved into the lottery pool';
    end if;
  end if;

  select count(*) into v_team_count from public.teams;
  if v_team_count <> v_settings.required_team_count then
    raise exception 'Create exactly % teams before starting the lottery', v_settings.required_team_count;
  end if;

  if not exists (
    select 1 from public.players
    where status in ('available','unsold','live')
      and sold_to_team_id is null
  ) then
    raise exception 'There are no remaining players to assign';
  end if;

  update public.players
  set status = 'unsold', sold_to_team_id = null, sold_price = null
  where status in ('available','unsold','live')
    and sold_to_team_id is null;
  get diagnostics v_changed = row_count;

  update public.auction_state
  set status = 'lottery', current_player_id = null, current_bid = 0,
      highest_bidder_team_id = null, lottery_active = true,
      lottery_round = case when v_state.status = 'lottery' then v_state.lottery_round else 0 end,
      updated_at = now()
  where id = 1;

  return jsonb_build_object(
    'active', true,
    'players_added_to_lottery', v_changed,
    'message', case
      when v_state.status = 'lottery' then 'Unsold lottery resumed by host.'
      else 'Unsold lottery started early by host. Remaining players will be assigned at base price where teams have enough purse and squad space.'
    end
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. Safe weighted lottery. A team is eligible ONLY if it has both a free squad
-- place and purse >= that player's base price. ₹0 players can go to a ₹0 purse;
-- positive-price players can never be assigned to a team that cannot afford them.
-- Team draw probability is weighted by the number of eligible free squad slots.
-- ---------------------------------------------------------------------------
create or replace function public.run_unsold_lottery_round()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_state public.auction_state%rowtype;
  v_settings public.auction_settings%rowtype;
  v_player public.players%rowtype;
  v_team_id uuid;
  v_team_name text;
  v_team_purse bigint;
  v_team_player_count integer;
  v_unsold_remaining boolean;
  v_eligible_remaining boolean;
  v_next_round integer;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if not found then
    raise exception 'Auction state is not initialized';
  end if;

  if v_state.status <> 'lottery' or not v_state.lottery_active then
    return jsonb_build_object(
      'active', false,
      'assigned', false,
      'message', 'Lottery is not active'
    );
  end if;

  select * into v_settings from public.auction_settings where id = 1;
  if not found then
    raise exception 'Auction settings are not initialized';
  end if;

  -- Pick randomly only from unsold players for whom at least one team can afford
  -- the base price and has an open place in its configured squad.
  select p.* into v_player
  from public.players p
  where p.status = 'unsold'
    and p.sold_to_team_id is null
    and exists (
      select 1
      from public.teams t
      where t.purse >= p.base_price
        and (
          select count(*)
          from public.players sp
          where sp.sold_to_team_id = t.id and sp.status = 'sold'
        ) < v_settings.squad_size
    )
  order by random()
  limit 1
  for update of p;

  if not found then
    select exists (
      select 1 from public.players
      where status = 'unsold' and sold_to_team_id is null
    ) into v_unsold_remaining;

    update public.auction_state
    set status = case when v_unsold_remaining then 'lottery' else 'completed' end,
        lottery_active = false,
        updated_at = now()
    where id = 1;

    return jsonb_build_object(
      'active', false,
      'assigned', false,
      'message', case
        when v_unsold_remaining then 'Lottery paused: no remaining unsold player can be purchased by a team with both sufficient purse and an open squad place. Increase a team purse or squad size, then resume.'
        else 'All players have been allocated.'
      end
    );
  end if;

  -- Expand each eligible team into one draw ticket per free squad slot. This
  -- gives teams with more open places a proportionally higher chance, without
  -- ever including a team that cannot afford this particular player's price.
  with eligible_team_space as (
    select
      t.id,
      (v_settings.squad_size - count(sp.id))::integer as free_slots
    from public.teams t
    left join public.players sp
      on sp.sold_to_team_id = t.id and sp.status = 'sold'
    where t.purse >= v_player.base_price
    group by t.id, t.purse
    having count(sp.id) < v_settings.squad_size
  ), weighted_teams as (
    select ets.id
    from eligible_team_space ets
    cross join lateral generate_series(1, ets.free_slots) as slot(slot_number)
  )
  select wt.id into v_team_id
  from weighted_teams wt
  order by random()
  limit 1;

  if v_team_id is null then
    raise exception 'Lottery safety check failed: no eligible team was found for the selected player';
  end if;

  select t.name, t.purse into v_team_name, v_team_purse
  from public.teams t
  where t.id = v_team_id
  for update;

  if not found or v_team_purse < v_player.base_price then
    raise exception 'Selected team no longer has enough purse for this player';
  end if;

  select count(*) into v_team_player_count
  from public.players
  where sold_to_team_id = v_team_id and status = 'sold';

  if v_team_player_count >= v_settings.squad_size then
    raise exception 'Selected team has no remaining squad place';
  end if;

  update public.teams
  set purse = purse - v_player.base_price
  where id = v_team_id and purse >= v_player.base_price;

  if not found then
    raise exception 'Selected team cannot afford this player; no assignment was made';
  end if;

  update public.players
  set status = 'sold', sold_to_team_id = v_team_id, sold_price = v_player.base_price
  where id = v_player.id
    and status = 'unsold'
    and sold_to_team_id is null;

  if not found then
    raise exception 'Selected player is no longer available for lottery assignment';
  end if;

  insert into public.auction_sales(player_id, team_id, amount)
  values (v_player.id, v_team_id, v_player.base_price);

  -- Decide whether another automatic draw is possible. If only unaffordable or
  -- capacity-blocked players remain, stop safely rather than assigning wrongly.
  select exists (
    select 1
    from public.players p
    where p.status = 'unsold'
      and p.sold_to_team_id is null
      and exists (
        select 1
        from public.teams t
        where t.purse >= p.base_price
          and (
            select count(*)
            from public.players sp
            where sp.sold_to_team_id = t.id and sp.status = 'sold'
          ) < v_settings.squad_size
      )
  ) into v_eligible_remaining;

  select exists (
    select 1 from public.players
    where status = 'unsold' and sold_to_team_id is null
  ) into v_unsold_remaining;

  update public.auction_state
  set lottery_round = lottery_round + 1,
      lottery_active = v_eligible_remaining,
      status = case when v_unsold_remaining then 'lottery' else 'completed' end,
      updated_at = now()
  where id = 1
  returning lottery_round into v_next_round;

  return jsonb_build_object(
    'active', v_eligible_remaining,
    'assigned', true,
    'remaining_unsold', v_unsold_remaining,
    'player_name', v_player.name,
    'team_name', v_team_name,
    'price', v_player.base_price,
    'round', v_next_round,
    'message', case
      when v_eligible_remaining then format('%s assigned to %s at base price %s.', v_player.name, v_team_name, v_player.base_price)
      when v_unsold_remaining then format('%s assigned to %s. Lottery paused because the remaining players cannot be afforded by a team with an open squad place.', v_player.name, v_team_name)
      else 'All remaining players have been allocated.'
    end
  );
end;
$$;

create or replace function public.stop_unsold_lottery()
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  perform 1 from public.auction_state where id = 1 for update;
  if not exists (
    select 1 from public.auction_state where id = 1 and status = 'lottery'
  ) then
    raise exception 'Lottery is not active';
  end if;

  update public.auction_state
  set lottery_active = false, updated_at = now()
  where id = 1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. Host-only history cleanup. Every DELETE has an explicit WHERE clause.
-- Bulk cleanup touches ONLY archive snapshots and audit records.
-- ---------------------------------------------------------------------------
create or replace function public.delete_auction_archive(p_archive_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_deleted integer;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  delete from public.auction_archives
  where id = p_archive_id;
  get diagnostics v_deleted = row_count;

  if v_deleted = 0 then
    raise exception 'Archived auction or season not found';
  end if;
end;
$$;

create or replace function public.delete_auction_audit_entry(p_audit_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_deleted integer;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  delete from public.auction_admin_audit
  where id = p_audit_id;
  get diagnostics v_deleted = row_count;

  if v_deleted = 0 then
    raise exception 'Host action audit entry not found';
  end if;
end;
$$;

create or replace function public.clear_auction_history()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_archives_deleted integer := 0;
  v_audit_deleted integer := 0;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  -- Explicit predicates satisfy database safety guards and match restart_auction.
  -- These two statements cannot remove teams, players, bids, sales or profiles.
  delete from public.auction_archives
  where id is not null;
  get diagnostics v_archives_deleted = row_count;

  delete from public.auction_admin_audit
  where id is not null;
  get diagnostics v_audit_deleted = row_count;

  return jsonb_build_object(
    'archives_deleted', v_archives_deleted,
    'audit_records_deleted', v_audit_deleted
  );
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. Explicit function permissions. Mutations remain host-only inside each RPC.
-- ---------------------------------------------------------------------------
revoke all on function public.add_auction_player(text,text,bigint) from public, anon;
revoke all on function public.update_auction_player(uuid,text,text,bigint) from public, anon;
revoke all on function public.start_auction() from public, anon;
revoke all on function public.close_lot(boolean) from public, anon;
revoke all on function public.start_unsold_lottery() from public, anon;
revoke all on function public.run_unsold_lottery_round() from public, anon;
revoke all on function public.stop_unsold_lottery() from public, anon;
revoke all on function public.delete_auction_archive(uuid) from public, anon;
revoke all on function public.delete_auction_audit_entry(uuid) from public, anon;
revoke all on function public.clear_auction_history() from public, anon;

grant execute on function public.add_auction_player(text,text,bigint) to authenticated;
grant execute on function public.update_auction_player(uuid,text,text,bigint) to authenticated;
grant execute on function public.start_auction() to authenticated;
grant execute on function public.close_lot(boolean) to authenticated;
grant execute on function public.start_unsold_lottery() to authenticated;
grant execute on function public.run_unsold_lottery_round() to authenticated;
grant execute on function public.stop_unsold_lottery() to authenticated;
grant execute on function public.delete_auction_archive(uuid) to authenticated;
grant execute on function public.delete_auction_audit_entry(uuid) to authenticated;
grant execute on function public.clear_auction_history() to authenticated;

notify pgrst, 'reload schema';

commit;
