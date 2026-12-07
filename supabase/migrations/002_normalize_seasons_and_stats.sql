-- =============================================================================
-- Migration 002 (ENG-02): 去分表化与强类型战绩规范化迁移脚本
-- 状态：非破坏性双轨脚本（新建统一表 + 幂等回填函数 + 聚合视图，不修改/删除任何 s3_*/s6_* 旧表）
--
-- 目标：
--   - 替代每赛季复制 s{N}_matches / s{N}_match_schedule / s{N}_player_ids / s{N}_player_stats
--   - 替代 team_a_player1_data = 'acs/k/d/a/fb[/fd/adr/kast/hs]' 文本拼接列
--   - 支持直接 SQL 索引聚合、跨赛季生涯统计、地图池与英雄胜率实时查询
--
-- 回填示例（在 Supabase SQL Editor 执行本脚本后）：
--   select public.backfill_normalized_season('s3');
--   select public.backfill_normalized_season('s4');
--   select public.backfill_normalized_season('s5');
--   select public.backfill_normalized_season('s6');
-- =============================================================================

-- 1. 统一赛程表
create table if not exists public.season_schedule (
  id             bigserial primary key,
  season_key     text not null,
  legacy_id      bigint,
  event_id       bigint references public.events(id) on delete set null,
  group_name     text not null default '',
  match_id       text,
  stage          text,
  team_a         text not null,
  team_b         text not null,
  score_a        integer,
  score_b        integer,
  match_date     timestamptz,
  link           text,
  result_status  text default 'pending',
  veto_result    jsonb,
  created_at     timestamptz not null default now(),
  unique (season_key, legacy_id)
);

create index if not exists idx_season_schedule_lookup
  on public.season_schedule (season_key, group_name, match_date);

-- 2. 统一单图比赛表
create table if not exists public.season_matches (
  id             bigserial primary key,
  season_key     text not null,
  legacy_id      bigint,
  schedule_id    bigint references public.season_schedule(id) on delete set null,
  event_id       bigint references public.events(id) on delete set null,
  group_name     text not null default '',
  match_id       text,
  stage          text,
  map_name       text,
  team_a         text not null,
  team_b         text not null,
  rounds_a       integer,
  rounds_b       integer,
  score_raw      text,
  half_scores    text,
  first_atk      text check (first_atk is null or first_atk in ('a', 'b')),
  match_date     timestamptz,
  video_link     text,
  created_at     timestamptz not null default now(),
  unique (season_key, legacy_id)
);

create index if not exists idx_season_matches_lookup
  on public.season_matches (season_key, group_name, map_name);

-- 3. 统一单图选手强类型战绩表（彻底消除 acs/k/d/a/... 文本串）
create table if not exists public.season_match_player_stats (
  id             bigserial primary key,
  season_match_id bigint not null references public.season_matches(id) on delete cascade,
  season_key     text not null,
  team_side      text not null check (team_side in ('a', 'b')),
  team_name      text not null,
  slot_no        smallint not null check (slot_no between 1 and 5),
  player_game_id text not null,
  user_id        bigint references public.site_users(id) on delete set null,
  agent_name     text,
  acs            integer not null default 0 check (acs >= 0),
  kills          integer not null default 0 check (kills >= 0),
  deaths         integer not null default 0 check (deaths >= 0),
  assists        integer not null default 0 check (assists >= 0),
  first_kills    integer check (first_kills is null or first_kills >= 0),
  first_deaths   integer check (first_deaths is null or first_deaths >= 0),
  adr            numeric(6,1) check (adr is null or adr >= 0),
  kast_pct       numeric(5,1) check (kast_pct is null or (kast_pct >= 0 and kast_pct <= 100)),
  hs_pct         numeric(5,1) check (hs_pct is null or (hs_pct >= 0 and hs_pct <= 100)),
  raw_data       text,
  unique (season_match_id, team_side, slot_no)
);

create index if not exists idx_smps_player on public.season_match_player_stats (player_game_id, season_key);
create index if not exists idx_smps_agent  on public.season_match_player_stats (agent_name);

-- 4. 统一花名册表
create table if not exists public.season_roster (
  id             bigserial primary key,
  season_key     text not null,
  legacy_id      bigint,
  user_id        bigint references public.site_users(id) on delete set null,
  game_id        text not null,
  real_name      text,
  group_name     text not null default '',
  team_name      text not null default '',
  team_role      text not null default '队员',
  rank_label     text,
  positions      text[],
  unique (season_key, game_id, group_name)
);

-- 5. RLS（只读开放，写入仅限管理员/service_role）
alter table public.season_schedule enable row level security;
alter table public.season_matches enable row level security;
alter table public.season_match_player_stats enable row level security;
alter table public.season_roster enable row level security;

do $$
declare
  t text;
begin
  foreach t in array array['season_schedule','season_matches','season_match_player_stats','season_roster'] loop
    execute format('drop policy if exists %I on public.%I', t || '_read_all', t);
    execute format('create policy %I on public.%I for select to anon, authenticated using (true)', t || '_read_all', t);
  end loop;
end $$;

-- 6. 幂等回填函数：把指定赛季 s{N}_matches 拆分解析进 season_matches & season_match_player_stats
create or replace function public.backfill_normalized_season(p_season_key text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_sk      text := lower(trim(p_season_key));
  v_tbl     text;
  v_rec     record;
  v_mid     bigint;
  v_ra      int;
  v_rb      int;
  v_sc      text[];
  v_side    text;
  v_tk      text;
  v_tname   text;
  v_i       int;
  v_pid     text;
  v_ch      text;
  v_raw     text;
  v_parts   text[];
  v_m_cnt   int := 0;
  v_p_cnt   int := 0;
  v_has_hs  boolean;
  v_has_fa  boolean;
begin
  if v_sk !~ '^s[0-9]+$' then
    return jsonb_build_object('error', '非法赛季键：' || coalesce(p_season_key, 'null'));
  end if;
  v_tbl := v_sk || '_matches';
  if to_regclass('public.' || v_tbl) is null then
    return jsonb_build_object('error', '未找到表 public.' || v_tbl);
  end if;

  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = v_tbl and column_name = 'half_scores'
  ) into v_has_hs;
  select exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = v_tbl and column_name = 'first_atk'
  ) into v_has_fa;

  for v_rec in execute format('select to_jsonb(m) as j from public.%I m order by id', v_tbl) loop
    v_ra := null; v_rb := null;
    if coalesce(v_rec.j->>'score', '') <> '' then
      v_sc := regexp_split_to_array(v_rec.j->>'score', '[/：:]');
      if array_length(v_sc, 1) = 2 and v_sc[1] ~ '^[0-9]+$' and v_sc[2] ~ '^[0-9]+$' then
        v_ra := v_sc[1]::int;
        v_rb := v_sc[2]::int;
      end if;
    end if;

    insert into public.season_matches (
      season_key, legacy_id, event_id, group_name, match_id, stage, map_name,
      team_a, team_b, rounds_a, rounds_b, score_raw, half_scores, first_atk, match_date, video_link
    ) values (
      v_sk,
      nullif(v_rec.j->>'id','')::bigint,
      nullif(v_rec.j->>'event_id','')::bigint,
      coalesce(v_rec.j->>'group', ''),
      v_rec.j->>'match_id',
      v_rec.j->>'stage',
      v_rec.j->>'map',
      coalesce(v_rec.j->>'team_a', ''),
      coalesce(v_rec.j->>'team_b', ''),
      v_ra, v_rb,
      v_rec.j->>'score',
      case when v_has_hs then v_rec.j->>'half_scores' else null end,
      case when v_has_fa and (v_rec.j->>'first_atk') in ('a','b') then v_rec.j->>'first_atk' else null end,
      nullif(v_rec.j->>'match_date','')::timestamptz,
      v_rec.j->>'link'
    )
    on conflict (season_key, legacy_id) do update set
      map_name = excluded.map_name,
      rounds_a = excluded.rounds_a,
      rounds_b = excluded.rounds_b,
      score_raw = excluded.score_raw,
      half_scores = excluded.half_scores,
      first_atk = excluded.first_atk
    returning id into v_mid;
    v_m_cnt := v_m_cnt + 1;

    foreach v_side in array array['a','b'] loop
      v_tk := 'team_' || v_side;
      v_tname := coalesce(v_rec.j->>v_tk, '');
      for v_i in 1..5 loop
        v_pid := nullif(trim(coalesce(v_rec.j->>(v_tk || '_player' || v_i || '_id'), '')), '');
        v_raw := nullif(trim(coalesce(v_rec.j->>(v_tk || '_player' || v_i || '_data'), '')), '');
        v_ch  := nullif(trim(coalesce(v_rec.j->>(v_tk || '_player' || v_i || '_ch'), '')), '');
        if v_pid is null or v_raw is null then continue; end if;
        v_parts := regexp_split_to_array(v_raw, '[/，,\s]+');
        if array_length(v_parts, 1) < 4 then continue; end if;

        insert into public.season_match_player_stats (
          season_match_id, season_key, team_side, team_name, slot_no, player_game_id, agent_name,
          acs, kills, deaths, assists, first_kills, first_deaths, adr, kast_pct, hs_pct, raw_data
        ) values (
          v_mid, v_sk, v_side, v_tname, v_i, v_pid, v_ch,
          greatest(0, coalesce(nullif(regexp_replace(v_parts[1],'[^0-9]','','g'),''),'0')::int),
          greatest(0, coalesce(nullif(regexp_replace(v_parts[2],'[^0-9]','','g'),''),'0')::int),
          greatest(0, coalesce(nullif(regexp_replace(v_parts[3],'[^0-9]','','g'),''),'0')::int),
          greatest(0, coalesce(nullif(regexp_replace(v_parts[4],'[^0-9]','','g'),''),'0')::int),
          case when array_length(v_parts,1) >= 5 and v_parts[5] ~ '^[0-9]+$' then v_parts[5]::int else null end,
          case when array_length(v_parts,1) >= 6 and v_parts[6] ~ '^[0-9]+$' then v_parts[6]::int else null end,
          case when array_length(v_parts,1) >= 7 and v_parts[7] ~ '^[0-9]+(\.[0-9]+)?$' then v_parts[7]::numeric(6,1) else null end,
          case when array_length(v_parts,1) >= 8 and v_parts[8] ~ '^[0-9]+(\.[0-9]+)?$' then least(100, v_parts[8]::numeric(5,1)) else null end,
          case when array_length(v_parts,1) >= 9 and v_parts[9] ~ '^[0-9]+(\.[0-9]+)?$' then least(100, v_parts[9]::numeric(5,1)) else null end,
          v_raw
        )
        on conflict (season_match_id, team_side, slot_no) do update set
          player_game_id = excluded.player_game_id,
          agent_name = excluded.agent_name,
          acs = excluded.acs, kills = excluded.kills, deaths = excluded.deaths, assists = excluded.assists,
          first_kills = excluded.first_kills, first_deaths = excluded.first_deaths,
          adr = excluded.adr, kast_pct = excluded.kast_pct, hs_pct = excluded.hs_pct,
          raw_data = excluded.raw_data;
        v_p_cnt := v_p_cnt + 1;
      end loop;
    end loop;
  end loop;

  return jsonb_build_object('ok', true, 'season', v_sk, 'matches', v_m_cnt, 'player_rows', v_p_cnt);
end;
$$;

revoke all on function public.backfill_normalized_season(text) from public;
grant execute on function public.backfill_normalized_season(text) to service_role;

-- 7. 只读跨赛季生涯聚合视图（含回合加权 ACS）
create or replace view public.v_career_player_stats as
select
  s.player_game_id,
  count(*)                                                     as maps_played,
  count(distinct s.season_key)                                 as seasons_played,
  sum(coalesce(m.rounds_a, 0) + coalesce(m.rounds_b, 0))       as total_rounds,
  round(
    case
      when sum(case when s.acs > 0 and (coalesce(m.rounds_a,0)+coalesce(m.rounds_b,0)) > 0
                    then m.rounds_a + m.rounds_b else 0 end) > 0
      then sum(case when s.acs > 0 and (coalesce(m.rounds_a,0)+coalesce(m.rounds_b,0)) > 0
                    then s.acs * (m.rounds_a + m.rounds_b) else 0 end)::numeric
           / sum(case when s.acs > 0 and (coalesce(m.rounds_a,0)+coalesce(m.rounds_b,0)) > 0
                      then m.rounds_a + m.rounds_b else 0 end)
      else avg(nullif(s.acs, 0))
    end, 1
  )                                                            as weighted_acs,
  sum(s.kills)                                                 as total_kills,
  sum(s.deaths)                                                as total_deaths,
  sum(s.assists)                                               as total_assists,
  round(sum(s.kills)::numeric / nullif(sum(s.deaths), 0), 2)   as kd,
  sum(coalesce(s.first_kills, 0))                              as total_fk,
  sum(coalesce(s.first_deaths, 0))                             as total_fd,
  round(avg(s.adr), 1)                                         as avg_adr,
  round(avg(s.kast_pct), 1)                                    as avg_kast_pct,
  round(avg(s.hs_pct), 1)                                      as avg_hs_pct
from public.season_match_player_stats s
join public.season_matches m on m.id = s.season_match_id
group by s.player_game_id;
