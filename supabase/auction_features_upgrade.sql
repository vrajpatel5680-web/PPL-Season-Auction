-- DEPRECATED: this legacy migration is retained only for reference.
-- Do NOT execute it. It is superseded by annual_auction_upgrade.sql and
-- final_auction_bugfix_upgrade.sql. The legacy file contains older auction
-- function definitions and must not overwrite the current zero-price/lottery
-- implementation.
do $$ begin
  raise notice 'This migration is deprecated. Use final_auction_bugfix_upgrade.sql for an existing database.';
end $$;
