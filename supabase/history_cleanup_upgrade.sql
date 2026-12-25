-- Society Auction Manager: host-only history cleanup migration.
-- Superseded in normal deployments by final_auction_bugfix_upgrade.sql,
-- which includes these same functions plus the player-price and lottery fixes.
-- This standalone file is retained for older deployments that need cleanup only.
-- Every DELETE intentionally has an explicit WHERE clause.

begin;

create or replace function public.delete_auction_archive(p_archive_id uuid)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_deleted integer;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  delete from public.auction_archives where id = p_archive_id;
  get diagnostics v_deleted = row_count;
  if v_deleted = 0 then raise exception 'Archived auction or season not found'; end if;
end;
$$;

create or replace function public.delete_auction_audit_entry(p_audit_id uuid)
returns void
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_deleted integer;
begin
  if not public.is_host() then raise exception 'Host only'; end if;
  delete from public.auction_admin_audit where id = p_audit_id;
  get diagnostics v_deleted = row_count;
  if v_deleted = 0 then raise exception 'Host action audit entry not found'; end if;
end;
$$;

create or replace function public.clear_auction_history()
returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_archives_deleted integer := 0;
  v_audit_deleted integer := 0;
begin
  if not public.is_host() then raise exception 'Host only'; end if;

  delete from public.auction_archives where id is not null;
  get diagnostics v_archives_deleted = row_count;

  delete from public.auction_admin_audit where id is not null;
  get diagnostics v_audit_deleted = row_count;

  return jsonb_build_object(
    'archives_deleted', v_archives_deleted,
    'audit_records_deleted', v_audit_deleted
  );
end;
$$;

revoke all on function public.delete_auction_archive(uuid) from public, anon;
revoke all on function public.delete_auction_audit_entry(uuid) from public, anon;
revoke all on function public.clear_auction_history() from public, anon;
grant execute on function public.delete_auction_archive(uuid) to authenticated;
grant execute on function public.delete_auction_audit_entry(uuid) to authenticated;
grant execute on function public.clear_auction_history() to authenticated;

notify pgrst, 'reload schema';
commit;
