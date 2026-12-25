-- Smart gender-based lottery upgrade for Society Auction Manager.
-- Apply AFTER final_auction_bugfix_upgrade.sql on the existing project.
-- This migration preserves SOLD/UNSOLD procedures and upgrades only lottery/gender handling.
-- Both male and female draws are blocked if the remaining candidate pool cannot still cover the female quota.

begin;

-- Gender is optional for players until the host records it. The lottery RPC
-- always requires an explicit gender and persists it atomically with assignment.
alter table public.players
  add column if not exists gender text;

alter table public.players
  drop constraint if exists players_gender_check;

alter table public.players
  add constraint players_gender_check
  check (gender is null or gender in ('male', 'female'));

create index if not exists players_sold_team_gender_idx
  on public.players (sold_to_team_id, gender)
  where status = 'sold';

-- Host can tag existing SOLD players before the first lottery assignment.
-- For legacy auctions that already have lottery_round > 0, an unclassified SOLD
-- player can still be tagged once; a recorded SOLD gender cannot be changed.
create or replace function public.set_auction_player_gender(
  p_player_id uuid,
  p_gender text
) returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_state public.auction_state%rowtype;
  v_player_status text;
  v_existing_gender text;
  v_gender text;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  v_gender := lower(nullif(trim(p_gender), ''));
  if v_gender is not null and v_gender not in ('male', 'female') then
    raise exception 'Gender must be Male, Female, or unset';
  end if;

  select * into v_state
  from public.auction_state
  where id = 1
  for update;

  if not found then
    raise exception 'Auction state is not initialized';
  end if;

  select status, gender into v_player_status, v_existing_gender
  from public.players
  where id = p_player_id
  for update;

  if not found then
    raise exception 'Player not found';
  end if;

  if v_player_status = 'sold'
     and v_state.lottery_round > 0
     and v_existing_gender is not null
     and v_gender is distinct from v_existing_gender then
    raise exception 'A recorded sold-player gender cannot be changed after lottery assignments have begun';
  end if;

  update public.players
  set gender = v_gender
  where id = p_player_id;
end;
$$;

-- Manual/early lottery start. Existing sold players must be classified first,
-- otherwise the system cannot reliably know which teams already have a female.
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
  v_unclassified_sold integer;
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

  select * into v_settings
  from public.auction_settings
  where id = 1;

  if not found then
    raise exception 'Auction settings are not initialized';
  end if;

  select count(*) into v_unclassified_sold
  from public.players
  where status = 'sold' and gender is null;

  if v_unclassified_sold > 0 then
    raise exception 'Set Male/Female for all % already-sold player(s) in Player Pool before starting the lottery', v_unclassified_sold;
  end if;

  -- A host may force-start during a live lot. The active lot is closed as
  -- UNSOLD exactly as before; its bid history is retained by the existing flow.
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
    select 1
    from public.players
    where status in ('available', 'unsold', 'live')
      and sold_to_team_id is null
  ) then
    raise exception 'There are no remaining players to assign';
  end if;

  update public.players
  set status = 'unsold', sold_to_team_id = null, sold_price = null
  where status in ('available', 'unsold', 'live')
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
      else 'Unsold lottery started. Select each pending player gender to continue.'
    end
  );
end;
$$;

-- Atomic smart lottery assignment.
-- Male players cannot consume a team's final open slot when that team still
-- needs a female. They also cannot spend that team's purse below the highest
-- remaining player's base price, preserving the ability to afford a future
-- female regardless of which remaining player is later identified as female.
-- Female players are assigned first to teams with zero recorded female players;
-- within the eligible group, each free squad slot is one weighted draw ticket.
-- The auction_state row serializes concurrent calls. Team and player rows are
-- locked in the same transaction; any failure rolls back purse, player and sale changes.
drop function if exists public.run_unsold_lottery_round();

create or replace function public.run_unsold_lottery_round(
  p_player_id uuid,
  p_gender text
) returns jsonb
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
  v_max_remaining_price bigint;
  v_missing_female_count integer;
  v_total_free_slots integer;
  v_potential_female_remaining integer;
  v_remaining_female_candidates integer;
  v_unclassified_sold integer;
  v_remaining_unsold boolean;
  v_round integer;
  v_remaining_missing_female integer;
  v_gender text;
begin
  if not public.is_host() then
    raise exception 'Host only';
  end if;

  if p_player_id is null then
    raise exception 'Choose a player for the lottery';
  end if;

  v_gender := lower(nullif(trim(p_gender), ''));
  if v_gender is null or v_gender not in ('male', 'female') then
    raise exception 'Select Male or Female before confirming the lottery';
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

  select * into v_settings
  from public.auction_settings
  where id = 1
  for share;

  if not found then
    raise exception 'Auction settings are not initialized';
  end if;

  -- A host may have reached the lottery automatically after the second pass.
  -- Allow the host to classify existing SOLD players before the first draw.
  select count(*) into v_unclassified_sold
  from public.players
  where status = 'sold' and gender is null;

  if v_unclassified_sold > 0 then
    return jsonb_build_object(
      'active', true,
      'assigned', false,
      'message', format('Before assigning lottery players, set Male/Female for the %s already-sold player(s) in Player Pool.', v_unclassified_sold)
    );
  end if;

  -- Serialize all team purse/capacity decisions and concurrent lottery attempts.
  perform 1 from public.teams order by id for update;

  select * into v_player
  from public.players
  where id = p_player_id
    and status = 'unsold'
    and sold_to_team_id is null
  for update;

  if not found then
    raise exception 'This player is no longer in the unsold lottery pool. Refresh and choose another player.';
  end if;

  -- Persist the host's gender confirmation even if this player cannot yet be
  -- allocated. This lets later draws reason about the remaining known genders.
  update public.players
  set gender = v_gender
  where id = v_player.id;

  -- Current roster counts, female counts, and total remaining capacity.
  with team_rosters as (
    select
      t.id,
      count(p.id)::integer as player_count,
      count(p.id) filter (where p.gender = 'female')::integer as female_count
    from public.teams t
    left join public.players p
      on p.sold_to_team_id = t.id and p.status = 'sold'
    group by t.id
  )
  select
    count(*) filter (where female_count = 0)::integer,
    coalesce(sum(greatest(0, v_settings.squad_size - player_count)), 0)::integer
  into v_missing_female_count, v_total_free_slots
  from team_rosters;

  if v_total_free_slots < v_missing_female_count then
    return jsonb_build_object(
      'active', true,
      'assigned', false,
      'message', format('Lottery blocked: %s team(s) still need a female player, but only %s squad slot(s) remain. Increase squad capacity or correct the roster before continuing. No team assignment was made.', v_missing_female_count, v_total_free_slots),
      'female_teams_remaining', v_missing_female_count,
      'free_slots_remaining', v_total_free_slots
    );
  end if;

  -- A male assignment must leave at least one possible female candidate for
  -- every team that still needs one. A pending player is considered possible
  -- when already tagged female or not yet classified; known males are excluded.
  select count(*) filter (where gender = 'female' or gender is null)::integer
  into v_potential_female_remaining
  from public.players
  where status = 'unsold'
    and sold_to_team_id is null
    and id <> v_player.id;

  if v_gender = 'female'
     and v_missing_female_count > 0
     and v_potential_female_remaining < (v_missing_female_count - 1) then
    return jsonb_build_object(
      'active', true,
      'assigned', false,
      'player_name', v_player.name,
      'gender', v_gender,
      'female_teams_remaining', v_missing_female_count,
      'possible_female_players_remaining', v_potential_female_remaining,
      'message', format('Female-player assignment blocked: after assigning this player, only %s female or unclassified player(s) would remain for %s team(s) still needing a female. The mandatory rule cannot be met with the current pool. No team assignment was made.', v_potential_female_remaining, v_missing_female_count - 1)
    );
  end if;

  if v_gender = 'male' and v_potential_female_remaining < v_missing_female_count then
    return jsonb_build_object(
      'active', true,
      'assigned', false,
      'player_name', v_player.name,
      'gender', v_gender,
      'female_teams_remaining', v_missing_female_count,
      'possible_female_players_remaining', v_potential_female_remaining,
      'message', format('Male-player assignment blocked: only %s unassigned player(s) are female or not yet classified, but %s team(s) still need a female. Assign a female player first or review the remaining gender classifications. No team assignment was made.', v_potential_female_remaining, v_missing_female_count)
    );
  end if;

  -- Reserve enough purse for the highest-priced remaining female-or-unclassified
  -- candidate, so a male assignment cannot make a future female unaffordable.
  select max(base_price) into v_max_remaining_price
  from public.players
  where status = 'unsold'
    and sold_to_team_id is null
    and id <> v_player.id
    and (gender = 'female' or gender is null);

  -- Weighted random team selection, after filtering by gender-specific safety.
  -- Female: teams missing a female are the exclusive priority while any exist.
  -- Male: missing-female teams must retain one slot and enough purse for a
  -- remaining possible female; already-qualified teams may use all free slots.
  with team_rosters as (
    select
      t.id,
      t.name,
      t.purse,
      count(p.id)::integer as player_count,
      count(p.id) filter (where p.gender = 'female')::integer as female_count
    from public.teams t
    left join public.players p
      on p.sold_to_team_id = t.id and p.status = 'sold'
    group by t.id, t.name, t.purse
  ), eligible_teams as (
    select
      id,
      case
        when v_gender = 'male' and female_count = 0
          then (v_settings.squad_size - player_count - 1)::integer
        else (v_settings.squad_size - player_count)::integer
      end as draw_weight
    from team_rosters
    where purse >= v_player.base_price
      and player_count < v_settings.squad_size
      and (
        (
          v_gender = 'female'
          and (v_missing_female_count = 0 or female_count = 0)
        )
        or
        (
          v_gender = 'male'
          and (
            female_count > 0
            or (
              (v_settings.squad_size - player_count) > 1
              and v_max_remaining_price is not null
              and (purse - v_player.base_price) >= v_max_remaining_price
            )
          )
        )
      )
  ), weighted_teams as (
    select et.id
    from eligible_teams et
    cross join lateral generate_series(1, et.draw_weight) as slot(slot_number)
    where et.draw_weight > 0
  )
  select wt.id into v_team_id
  from weighted_teams wt
  order by random()
  limit 1;

  if v_team_id is null then
    return jsonb_build_object(
      'active', true,
      'assigned', false,
      'player_name', v_player.name,
      'gender', v_gender,
      'female_teams_remaining', v_missing_female_count,
      'message', case
        when v_gender = 'female' and v_missing_female_count > 0 then
          'Female-player assignment blocked: no team still needing a female has both an open squad slot and enough purse for this player. No assignment was made.'
        when v_gender = 'male' and v_missing_female_count > 0 then
          'Male-player assignment blocked: assigning this player would use a reserved female slot or leave a team without enough purse for a remaining player. No assignment was made. Choose another pending player or review team purse/capacity.'
        else
          'Lottery assignment blocked: no team has both enough remaining purse and an open squad slot for this player. No assignment was made.'
      end
    );
  end if;

  select name, purse into v_team_name, v_team_purse
  from public.teams
  where id = v_team_id;

  if v_team_purse < v_player.base_price then
    raise exception 'Selected team no longer has enough purse; no assignment was made';
  end if;

  update public.teams
  set purse = purse - v_player.base_price
  where id = v_team_id and purse >= v_player.base_price;

  if not found then
    raise exception 'Selected team cannot afford this player; no assignment was made';
  end if;

  update public.players
  set status = 'sold',
      sold_to_team_id = v_team_id,
      sold_price = v_player.base_price,
      gender = v_gender
  where id = v_player.id
    and status = 'unsold'
    and sold_to_team_id is null;

  if not found then
    raise exception 'Selected player is no longer available for lottery assignment';
  end if;

  insert into public.auction_sales(player_id, team_id, amount)
  values (v_player.id, v_team_id, v_player.base_price);

  -- Recalculate the rule from the committed-in-transaction roster state.
  with team_rosters as (
    select
      t.id,
      count(p.id)::integer as player_count,
      count(p.id) filter (where p.gender = 'female')::integer as female_count
    from public.teams t
    left join public.players p
      on p.sold_to_team_id = t.id and p.status = 'sold'
    group by t.id
  )
  select count(*) filter (where female_count = 0)::integer
  into v_remaining_missing_female
  from team_rosters;

  select exists (
    select 1 from public.players
    where status = 'unsold' and sold_to_team_id is null
  ) into v_remaining_unsold;

  select count(*) filter (where gender = 'female' or gender is null)::integer
  into v_remaining_female_candidates
  from public.players
  where status = 'unsold' and sold_to_team_id is null;

  update public.auction_state
  set lottery_round = lottery_round + 1,
      lottery_active = v_remaining_unsold,
      status = case
        when v_remaining_unsold then 'lottery'
        when v_remaining_missing_female > 0 then 'lottery'
        else 'completed'
      end,
      updated_at = now()
  where id = 1
  returning lottery_round into v_round;

  return jsonb_build_object(
    'active', v_remaining_unsold,
    'assigned', true,
    'remaining_unsold', v_remaining_unsold,
    'player_name', v_player.name,
    'team_name', v_team_name,
    'gender', v_gender,
    'price', v_player.base_price,
    'round', v_round,
    'female_teams_remaining', v_remaining_missing_female,
    'message', case
      when not v_remaining_unsold and v_remaining_missing_female > 0 then
        format('WARNING: %s was assigned to %s, but no unsold players remain and %s team(s) still do not have a recorded female player. The mandatory rule is not satisfied.', v_player.name, v_team_name, v_remaining_missing_female)
      when not v_remaining_unsold then
        'All remaining players have been allocated. Every team has at least one female player.'
      when v_remaining_female_candidates < v_remaining_missing_female then
        format('WARNING: %s was assigned to %s, but only %s remaining player(s) are female or unclassified for %s team(s) still needing a female. The mandatory rule may no longer be achievable.', v_player.name, v_team_name, v_remaining_female_candidates, v_remaining_missing_female)
      else
        format('%s assigned to %s at base price %s.', v_player.name, v_team_name, v_player.base_price)
    end
  );
end;
$$;

-- The old no-argument function is removed so clients cannot bypass gender checks.
revoke all on function public.set_auction_player_gender(uuid, text) from public, anon;
revoke all on function public.start_unsold_lottery() from public, anon;
revoke all on function public.run_unsold_lottery_round(uuid, text) from public, anon;

grant execute on function public.set_auction_player_gender(uuid, text) to authenticated;
grant execute on function public.start_unsold_lottery() to authenticated;
grant execute on function public.run_unsold_lottery_round(uuid, text) to authenticated;

-- The guest viewer may display gender labels but still has read-only access.
grant select (gender) on table public.players to anon;

notify pgrst, 'reload schema';

commit;
