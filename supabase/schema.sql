-- Peak Premier League Season 2 auction database
-- Run once in Supabase SQL Editor. Then create your host user in Authentication > Users.
create extension if not exists pgcrypto;

create table if not exists public.teams(
 id uuid primary key default gen_random_uuid(),
 name text not null unique,
 captain_name text not null,
 purse bigint not null check(purse>=0),
 initial_purse bigint not null check(initial_purse>0),
 created_at timestamptz not null default now()
);
create table if not exists public.profiles(
 id uuid primary key references auth.users(id) on delete cascade,
 full_name text not null,
 role text not null default 'captain' check(role in ('host','captain')),
 team_id uuid unique references public.teams(id),
 created_at timestamptz not null default now(),
 check((role='host' and team_id is null) or role='captain')
);
create table if not exists public.players(
 id uuid primary key default gen_random_uuid(),
 name text not null,
 category text default 'Player',
 base_price bigint not null check(base_price>=0),
 status text not null default 'available' check(status in ('available','live','sold','unsold')),
 sold_to_team_id uuid references public.teams(id),
 sold_price bigint,
 created_at timestamptz not null default now(),
 check((status='sold' and sold_to_team_id is not null and sold_price is not null) or status<>'sold')
);
create table if not exists public.bids(
 id uuid primary key default gen_random_uuid(),
 player_id uuid not null references public.players(id),
 team_id uuid not null references public.teams(id),
 amount bigint not null check(amount>0),
 bidder_id uuid not null references auth.users(id),
 created_at timestamptz not null default now()
);
create table if not exists public.auction_state(
 id integer primary key default 1 check(id=1),
 status text not null default 'setup' check(status in ('setup','live','paused','completed','lottery')),
 lottery_active boolean not null default false,
 lottery_round integer not null default 0,
 current_player_id uuid references public.players(id),
 current_bid bigint not null default 0,
 highest_bidder_team_id uuid references public.teams(id),
 updated_at timestamptz not null default now()
);
insert into public.auction_state(id) values(1) on conflict do nothing;
create table if not exists public.auction_sales(
 id uuid primary key default gen_random_uuid(),
 player_id uuid not null references public.players(id),
 team_id uuid not null references public.teams(id),
 amount bigint not null,
 sold_at timestamptz not null default now(),
 reversed_at timestamptz
);

create or replace function public.my_role() returns text language sql stable security definer set search_path=public as $$
 select role from public.profiles where id=auth.uid()
$$;
create or replace function public.is_host() returns boolean language sql stable security definer set search_path=public as $$
 select coalesce(public.my_role()='host',false)
$$;
alter table public.teams enable row level security;
alter table public.profiles enable row level security;
alter table public.players enable row level security;
alter table public.bids enable row level security;
alter table public.auction_state enable row level security;
alter table public.auction_sales enable row level security;

create policy "authenticated read teams" on public.teams for select to authenticated using(true);
create policy "public team list for captain registration" on public.teams for select to anon using(true);
create policy "host manages teams" on public.teams for all to authenticated using(public.is_host()) with check(public.is_host());
create policy "read profiles" on public.profiles for select to authenticated using(true);
create policy "captain profile insert" on public.profiles for insert to authenticated with check(id=auth.uid() and role='captain' and team_id is not null);
create policy "host updates profiles" on public.profiles for update to authenticated using(public.is_host()) with check(public.is_host());
create policy "read players" on public.players for select to authenticated using(true);
create policy "host manages players" on public.players for all to authenticated using(public.is_host()) with check(public.is_host());
create policy "read bids" on public.bids for select to authenticated using(true);
create policy "captain bid insert via rpc only" on public.bids for insert to authenticated with check(false);
create policy "read auction state" on public.auction_state for select to authenticated using(true);
create policy "host controls auction" on public.auction_state for update to authenticated using(public.is_host()) with check(public.is_host());
create policy "read sales" on public.auction_sales for select to authenticated using(true);

create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
 declare v_team uuid; v_name text;
 begin
  v_team := nullif(new.raw_user_meta_data->>'team_id','')::uuid;
  v_name := coalesce(nullif(new.raw_user_meta_data->>'full_name',''),'Captain');
  if v_team is null then raise exception 'Choose a team to register'; end if;
  if exists(select 1 from public.profiles where team_id=v_team) then raise exception 'This team already has a captain account'; end if;
  insert into public.profiles(id,full_name,role,team_id) values(new.id,v_name,'captain',v_team);
  return new;
 end;
$$;
drop trigger if exists on_auth_user_created_spl on auth.users;
create trigger on_auth_user_created_spl after insert on auth.users for each row execute procedure public.handle_new_user();

create or replace function public.place_bid(p_team_id uuid,p_amount bigint) returns void language plpgsql security definer set search_path=public as $$
 declare a public.auction_state%rowtype; t public.teams%rowtype; v_count int;
 begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if not exists(select 1 from public.profiles where id=auth.uid() and role='captain' and team_id=p_team_id) then raise exception 'You can only bid for your own team'; end if;
  select * into a from public.auction_state where id=1 for update;
  if a.status<>'live' or a.current_player_id is null then raise exception 'Bidding is not open'; end if;
  select * into t from public.teams where id=p_team_id for update;
  select count(*) into v_count from public.players where sold_to_team_id=p_team_id;
  if v_count>=9 then raise exception 'Your squad already has 9 players'; end if;
  if p_amount<=a.current_bid then raise exception 'Bid must be higher than current bid'; end if;
  if p_amount>t.purse then raise exception 'Bid exceeds your remaining purse'; end if;
  insert into public.bids(player_id,team_id,amount,bidder_id) values(a.current_player_id,p_team_id,p_amount,auth.uid());
  update public.auction_state set current_bid=p_amount,highest_bidder_team_id=p_team_id,updated_at=now() where id=1;
 end;
$$;

create or replace function public.close_lot(p_sold boolean default true) returns void language plpgsql security definer set search_path=public as $$
 declare a public.auction_state%rowtype; v_count int;
 begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into a from public.auction_state where id=1 for update;
  if a.current_player_id is null then raise exception 'No player nominated'; end if;
  if p_sold and a.highest_bidder_team_id is not null then
   select count(*) into v_count from public.players where sold_to_team_id=a.highest_bidder_team_id;
   if v_count>=9 then raise exception 'Winning team already has 9 players'; end if;
   update public.teams set purse=purse-a.current_bid where id=a.highest_bidder_team_id and purse>=a.current_bid;
   if not found then raise exception 'Winning team purse is insufficient'; end if;
   update public.players set status='sold',sold_to_team_id=a.highest_bidder_team_id,sold_price=a.current_bid where id=a.current_player_id;
   insert into public.auction_sales(player_id,team_id,amount) values(a.current_player_id,a.highest_bidder_team_id,a.current_bid);
  else
   update public.players set status='unsold',sold_to_team_id=null,sold_price=null where id=a.current_player_id;
  end if;
  update public.auction_state set current_player_id=null,current_bid=0,highest_bidder_team_id=null,updated_at=now() where id=1;
 end;
$$;

create or replace function public.undo_last_sale() returns void language plpgsql security definer set search_path=public as $$
 declare s public.auction_sales%rowtype;
 begin
  if not public.is_host() then raise exception 'Host only'; end if;
  select * into s from public.auction_sales where reversed_at is null order by sold_at desc limit 1 for update;
  if not found then raise exception 'No sale to undo'; end if;
  update public.teams set purse=purse+s.amount where id=s.team_id;
  update public.players set status='available',sold_to_team_id=null,sold_price=null where id=s.player_id;
  update public.auction_sales set reversed_at=now() where id=s.id;
 end;
$$;
grant execute on function public.place_bid(uuid,bigint) to authenticated;
grant execute on function public.close_lot(boolean) to authenticated;
grant execute on function public.undo_last_sale() to authenticated;

-- Realtime publication: enable for all auction tables in Supabase Dashboard > Database > Replication


-- Team logo uploads (host only); public read so every captain can see each badge.
alter table public.teams add column if not exists logo_url text;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('team-logos','team-logos',true,3145728,array['image/png','image/jpeg','image/webp','image/svg+xml'])
on conflict(id) do update set public=true,file_size_limit=3145728;
create policy "public can view team logos" on storage.objects for select using(bucket_id='team-logos');
create policy "team members can upload their team logo" on storage.objects for insert to authenticated with check(bucket_id='team-logos' and (public.is_host() or (storage.foldername(name))[1]=(select team_id::text from public.profiles where id=auth.uid() and role='captain')));
create policy "team members can update their team logo" on storage.objects for update to authenticated using(bucket_id='team-logos' and (public.is_host() or (storage.foldername(name))[1]=(select team_id::text from public.profiles where id=auth.uid() and role='captain'))) with check(bucket_id='team-logos' and (public.is_host() or (storage.foldername(name))[1]=(select team_id::text from public.profiles where id=auth.uid() and role='captain')));
create policy "host can delete team logos" on storage.objects for delete to authenticated using(bucket_id='team-logos' and public.is_host());

create or replace function public.set_team_logo(p_team_id uuid,p_logo_url text) returns void language plpgsql security definer set search_path=public as $$
begin
 if not (public.is_host() or exists(select 1 from public.profiles where id=auth.uid() and role='captain' and team_id=p_team_id)) then
  raise exception 'You can only update your own team logo';
 end if;
 if p_logo_url not like '%/storage/v1/object/public/team-logos/%' then raise exception 'Invalid team logo URL'; end if;
 update public.teams set logo_url=p_logo_url where id=p_team_id;
 if not found then raise exception 'Team not found'; end if;
end;
$$;
grant execute on function public.set_team_logo(uuid,text) to authenticated;


-- Host accounts must be promoted manually by an administrator in SQL Editor.
-- Never trust client-supplied user metadata to grant the host role.
-- After creating the host in Authentication > Users, run:
-- insert into public.profiles(id,full_name,role,team_id)
-- values ('AUTH_USER_UUID','PPL Host','host',null);

-- Team registration page needs to list team names before login.
grant select on public.teams to anon;

-- Realtime publication (safe to run once on a fresh Supabase project).
do $$
declare tbl text;
begin
 foreach tbl in array array['teams','players','bids','auction_state','auction_sales'] loop
  if not exists (
   select 1 from pg_publication_tables
   where pubname='supabase_realtime' and schemaname='public' and tablename=tbl
  ) then
   execute format('alter publication supabase_realtime add table public.%I',tbl);
  end if;
 end loop;
end $$;
