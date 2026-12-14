-- New Katan v66: Fischbonus für die zweite Startsiedlung.
-- Einmal vollständig in Supabase > SQL Editor ausführen.

begin;

create or replace function public.place_setup_road(
  p_game_id uuid, p_edge integer, p_vertex_a integer, p_vertex_b integer
)
returns public.games
language plpgsql
security definer
set search_path = public
as $$
declare
  game_row public.games;
  my_index integer;
  expected_index integer;
  step_index integer;
  settlement_vertex integer;
  total_steps integer;
begin
  select * into game_row from public.games where id = p_game_id for update;
  select player_index into my_index
  from public.game_players where game_id = p_game_id and user_id = auth.uid();

  if my_index is null then raise exception 'Du gehörst nicht zu diesem Spiel'; end if;
  if game_row.status not in ('setup', 'playing') or game_row.state->>'phase' <> 'setup_road' then
    raise exception 'Jetzt kann keine Straße gesetzt werden';
  end if;

  step_index := (game_row.state->>'setup_step')::integer;
  expected_index := (game_row.state->'setup_order'->>step_index)::integer;
  if my_index <> expected_index then raise exception 'Ein anderer Spieler ist am Zug'; end if;

  select (item->>'vertex')::integer into settlement_vertex
  from jsonb_array_elements(game_row.state->'settlements') with ordinality as placed(item, position)
  where (item->>'player')::integer = my_index
  order by position desc limit 1;

  if settlement_vertex <> p_vertex_a and settlement_vertex <> p_vertex_b then
    raise exception 'Die Straße muss an die neue Siedlung grenzen';
  end if;
  if exists (
    select 1 from jsonb_array_elements(game_row.state->'roads') road
    where (road->>'edge')::integer = p_edge
  ) then raise exception 'Dieser Weg ist bereits belegt'; end if;

  -- Die Startrohstoffe vergibt der Trigger aus den tatsächlichen Landfeldern.
  total_steps := jsonb_array_length(game_row.state->'setup_order');
  step_index := step_index + 1;
  update public.games
  set version = version + 1,
      status = case when step_index >= total_steps then 'playing' else status end,
      state = jsonb_set(
        jsonb_set(
          jsonb_set(state, '{roads}', (state->'roads') || jsonb_build_array(
            jsonb_build_object('edge', p_edge, 'a', p_vertex_a, 'b', p_vertex_b, 'player', my_index)
          )),
          '{setup_step}', to_jsonb(step_index)
        ),
        '{phase}', to_jsonb(case when step_index >= total_steps then 'turn' else 'setup_settlement' end)
      ) || case when step_index >= total_steps then
        jsonb_build_object('round', 1, 'active_player', (state->'setup_order'->>0)::integer)
      else '{}'::jsonb end
  where id = p_game_id returning * into game_row;
  return game_row;
end;
$$;

create or replace function public.new_katan_apply_setup_resources()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  setup_phase text := old.state->>'phase';
  placed jsonb;
  placed_player integer;
  second_vertex integer;
  fish_resource text;
  rewards jsonb;
begin
  if setup_phase = 'setup_settlement'
     and new.state->>'phase' = 'setup_road'
     and jsonb_array_length(new.state->'settlements') = jsonb_array_length(old.state->'settlements') + 1 then
    placed := new.state->'settlements'->-1;
  elsif setup_phase = 'setup_road'
     and jsonb_array_length(new.state->'roads') = jsonb_array_length(old.state->'roads') + 1 then
    placed := new.state->'roads'->-1;
  else
    return new;
  end if;

  placed_player := (placed->>'player')::integer;
  if (select count(*) from jsonb_array_elements(new.state->'settlements') as s(building)
      where (s.building->>'player')::integer = placed_player) <> 2 then
    return new;
  end if;

  if setup_phase = 'setup_settlement' then
    -- Ein angrenzender aktiver Fischgrund gibt sofort einen Zufallsrohstoff.
    if not exists (
      select 1
      from jsonb_array_elements(coalesce(nullif(new.fish_tiles, 'null'::jsonb), '[]'::jsonb)) fish(tile)
      join public.board_vertex_fish_slots mapping on mapping.fish_slot = (fish.tile->>'slot')::integer
      where mapping.vertex_id = (placed->>'vertex')::integer
        and not coalesce((fish.tile->>'desert')::boolean, false)
    ) then return new; end if;

    fish_resource := (array['wood','brick','wool','grain','ore'])[floor(random()*5+1)::integer];
    rewards := jsonb_build_object(fish_resource, 1);
  else
    if (select count(*) from jsonb_array_elements(new.state->'roads') as r(road)
        where (r.road->>'player')::integer = placed_player) <> 2 then
      return new;
    end if;

    select (s.building->>'vertex')::integer into second_vertex
    from jsonb_array_elements(new.state->'settlements') as s(building)
    where (s.building->>'player')::integer = placed_player
      and (s.building->>'vertex')::integer in ((placed->>'a')::integer, (placed->>'b')::integer)
    limit 1;
    if second_vertex is null then return new; end if;

    rewards := public.new_katan_start_resources(new.board_tiles, second_vertex);
  end if;

  update public.game_players as player
  set resources = coalesce(player.resources, '{}'::jsonb) || (
    select jsonb_object_agg(reward.key, coalesce((player.resources->>reward.key)::integer, 0) + reward.value::integer)
    from jsonb_each_text(rewards) as reward
  )
  where player.game_id = new.id and player.player_index = placed_player;
  return new;
end;
$$;

commit;
