-- Check the settlement reserve before a human Sneaky Klaus card becomes
-- pending and opens its event. The bot RPC and final games trigger already
-- enforce the same limits. No existing game/card rows are changed.
do $migration$
declare
  definition text := pg_get_functiondef('public.play_klaus_card(uuid,uuid,jsonb)'::regprocedure);
  anchor constant text := '  elsif card_row.card_type=''sneaky'' then';
  guard constant text := $guard$  elsif card_row.card_type='sneaky' then
    if (
      select count(*)
      from jsonb_array_elements(coalesce(game_row.state->'settlements','[]'::jsonb)) building
      where (building->>'player')::integer=player_row.player_index
        and coalesce(building->>'building','settlement')='settlement'
    ) >= (
      case when coalesce(game_row.victory_target,10)>=13 then 6 else 5 end
      + case when coalesce(game_row.victory_target,10) between 7 and 9 then 0
             else coalesce(player_row.settlement_limit_bonus,0) end
    ) then
      raise exception 'Du hast keine Siedlung mehr übrig.';
    end if;$guard$;
begin
  if strpos(definition, 'Du hast keine Siedlung mehr übrig.') > 0 then
    raise exception 'Sneaky-Reserveprüfung ist bereits installiert';
  end if;
  if (length(definition)-length(replace(definition,anchor,''))) / length(anchor) <> 1 then
    raise exception 'Sneaky-Klaus-Zweig nicht eindeutig gefunden';
  end if;
  execute replace(replace(definition,anchor,guard),
    'Dieser Spieler ist vom Ritterfeld nicht betroffen',
    'Dieser Spieler ist vom Klausfeld nicht betroffen');
end
$migration$;
