-- DEPRECATED as a separate step: final_auction_bugfix_upgrade.sql now handles
-- legacy base_price CHECK constraints (including differently named constraints)
-- and replaces the player registration/edit RPCs. Run that consolidated file
-- instead of this helper on an existing deployment.
do $$ begin
  raise notice 'Zero-price support is included in final_auction_bugfix_upgrade.sql; no separate migration is needed.';
end $$;
