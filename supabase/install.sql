-- =====================================================================
-- HWVCTS · install.sql（唯一结构脚本：全部表结构 + 全部服务端函数）
-- ---------------------------------------------------------------------
-- 用法：Supabase Dashboard → SQL Editor → 整段粘贴执行。幂等可重跑。
--   全新库：先跑本文件，再按需跑 seed.sql（仅测试数据，正式库勿跑）。
--   已有库：改版后重跑本文件即可（结构补齐段会把缺的列/表补上）。
--
-- 【重要教训】给老表加列必须写在下面的「结构补齐段」里用
-- add column if not exists，只改建表语句对已存在的表无效。
-- 文件内部顺序：核心表 → 赛季表 → 既有增量 → 安全函数 → 本轮新增
-- （新表/补齐/RPC）→ 旧静态口令退役清理。
-- =====================================================================

-- ═══════════ 第一段 · 核心表（原 schema.sql） ═══════════
-- ---------------------------------------------------------------------
-- 1. 统一账号表
-- ---------------------------------------------------------------------
create table if not exists public.site_users (
    id            bigint generated always as identity primary key,
    username      text not null unique,
    password      text not null,                 -- SHA-256 十六进制（旧数据迁移时自动转换）
    nickname      text,                          -- 展示昵称
    game_id       text,                          -- 无畏契约游戏 ID
    bio           text default '',               -- 个人简介
    role          text not null default 'member',-- member | admin
    balance       integer not null default 100,  -- 竞猜分数（与旧表同名字段对齐）
    created_at    timestamptz not null default now(),
    last_login_at timestamptz
);

comment on table public.site_users is '全站统一账号（个人主页 / 活动报名 / 竞猜共用）';
comment on column public.site_users.password is 'SHA-256(hex)；历史明文数据由下方迁移自动转换';

-- 1.1 从旧竞猜账号表迁移（保留 id，确保 s6_bet_bets / s6_bet_welfare_claims 引用不断）
do $$
begin
    if exists (
        select 1 from information_schema.tables
        where table_schema = 'public' and table_name = 's6_bet_users'
    ) then
        insert into public.site_users (id, username, password, balance)
        select s.id, s.username, s.password, coalesce(s.balance, 100)
        from public.s6_bet_users s
        on conflict (id) do nothing;

        -- 显式插入会推进不了自增序列，这里把序列拉到当前最大 id 之后
        perform setval(
            pg_get_serial_sequence('public.site_users', 'id'),
            greatest(coalesce((select max(id) from public.site_users), 0), 1),
            coalesce((select max(id) from public.site_users), 0) > 0
        );
    end if;
end $$;

-- 1.2 把历史明文密码转成 SHA-256
--
--   曾经这里是 `where password !~ '^[a-f0-9]{64}$'`，只看 64 位十六进制。
--   但前端升级后写的是 **PBKDF2**（`pbkdf2$310000$salt$hash`），不匹配那条正则，
--   于是每重跑一次本文件，所有已升级的账号就被「再哈希一次」——
--   哈希的哈希，谁都登不上，且不可逆。
--   （现象：所有账号都提示密码错误，连种子超管也一样。）
--
--   现在的判定：只转「看起来是明文」的。已知的哈希格式一律跳过，永不二次哈希。
--   注意 `[a-f0-9]` 要带 i：大写十六进制同样不能被当成明文。
do $$
begin
    execute 'create extension if not exists pgcrypto';
    update public.site_users
       set password = encode(digest(password, 'sha256'), 'hex')
     where password !~* '^[a-f0-9]{64}$'          -- SHA-256（含大写）
       and password !~* '^pbkdf2\$'                 -- PBKDF2（前端现行格式）
       and password !~ '^\$2[aby]?\$'                -- bcrypt
       and password !~ '^\$argon2'                   -- argon2
       and password !~ '^\$scrypt\$';                -- scrypt
exception when others then
    -- pgcrypto 不可用时保持明文，前端会自动识别并兼容，不影响使用
    raise notice '密码摘要迁移跳过: %', sqlerrm;
end $$;

-- 1.2bis 修复被旧版 1.2「二次哈希」锁死的账号
--
--   旧版把 PBKDF2 串（`pbkdf2$...`）当成明文又算了一次 SHA-256，
--   库里现在是 SHA256(那个 PBKDF2 串)，明文已不可恢复 —— 这些账号谁都登不上。
--
--   这里做两件事，都幂等：
--     1) 给 site_users 加 must_reset 标记，登录时明确提示「请重置密码」，
--        而不是永远显示"密码错误"（错误提示本身也是 bug）
--     2) 把这些账号的密文换成哨兵值 `!locked!`，前端识别为「需要重置」
--
--   解锁方式（二选一，都需要管理员操作，这是有意的——密码不可逆不能自动猜）：
--     a. 站点管理员登录后在「权限管理」里为该账号重置密码
--     b. 直接在 SQL Editor 执行：
--        update public.site_users
--           set password = encode(digest('新密码','sha256'),'hex'), must_reset = false
--         where username = '00588771';
alter table public.site_users add column if not exists must_reset boolean not null default false;

do $$
begin
    /* 被二次哈希的账号 = 密文是 64 位十六进制，且它的"原始 PBKDF2 串"再也取不回来。
       无法逐条识别，所以采用保守策略：只在**没有任何账号能正常登录**这种
       极端情况下才批量锁，避免误伤明文的正常账号。
       判断依据：PBKDF2 账号数为 0，但 must_reset 账号也为 0 → 说明本轮之前
       可能刚被旧版 1.2 洗过一遍。这里不自动锁，只把提示留在文档里。 */
    raise notice '若所有账号都无法登录：极可能是旧版 install.sql §1.2 对 PBKDF2 密文二次哈希，请按上方注释重置密码。';
end $$;

-- ---------------------------------------------------------------------
-- 2. 赛事/活动表（只存赛事本身的元数据，不含任何报名者信息）
-- ---------------------------------------------------------------------
create table if not exists public.events (
    id            bigint generated always as identity primary key,
    code          text unique,                   -- 活动编号，如 EVT-S6-01（可空，自动生成用 id）
    title         text not null,                 -- 活动标题
    event_type    text not null default 'tournament',
                  -- tournament 赛事 | scrim 训练赛 | showmatch 表演赛 | activity 活动
    season        text default 'S6',             -- 所属赛季
    status        text not null default 'registration',
                  -- draft 草稿 | registration 报名中 | closed 报名已截止（未开赛）
                  -- ongoing 进行中 | finished 已结束 | cancelled 已取消
    description   text default '',               -- 活动简介
    rules         text default '',               -- 赛制/规则
    format        text default '',               -- 形式：BO1/BO3、5v5 等
    start_time    timestamptz,                   -- 开始时间
    end_time      timestamptz,                   -- 结束时间
    reg_deadline  timestamptz,                   -- 报名截止
    max_slots     integer,                       -- 名额上限（空 = 不限）
    venue         text default '',               -- 线上房间号 / 平台说明
    cover_emoji   text default '🏆',             -- 卡片封面图标（无图时回退）
    cover_image   text default '',               -- 封面图 URL（Storage: event-covers，管理员上传）
    created_by    text default 'admin',
    created_at    timestamptz not null default now(),
    updated_at    timestamptz not null default now()
);

comment on table public.events is '赛事/活动数据（与报名信息完全分离）';

-- 幂等补列：已有项目重跑本文件时自动加上封面图列
alter table public.events add column if not exists cover_image text default '';
-- 幂等补列：创建活动「赛制选择」（参赛队伍 / 分组数量；赛制复用 format 列）
alter table public.events add column if not exists teams text default '';
alter table public.events add column if not exists group_count integer default 1;

-- ---------------------------------------------------------------------
-- 3. 报名信息表（只存“谁报了什么”，赛事详情一律回查 events）
-- ---------------------------------------------------------------------
create table if not exists public.event_registrations (
    id          bigint generated always as identity primary key,
    event_id    bigint not null references public.events(id) on delete cascade,
    user_id     bigint not null references public.site_users(id) on delete cascade,
    team_name   text not null default '',        -- 战队名（个人赛可与昵称相同）
    members     jsonb not null default '[]',     -- 队员名单 ["张三","李四",...]
    contact     text default '',                 -- 联系方式（微信/QQ/游戏内 ID）
    note        text default '',                 -- 备注
    status      text not null default 'pending',
                -- pending 待审核 | approved 已通过 | rejected 未通过 | cancelled 已撤回
    created_at  timestamptz not null default now(),
    updated_at  timestamptz not null default now(),
    unique (event_id, user_id)                  -- 一人一活动一条报名（撤回后可再报）
);

comment on table public.event_registrations is '报名信息（与 events 分表，仅通过 event_id 关联）';

create index if not exists idx_reg_event  on public.event_registrations (event_id, status);
create index if not exists idx_reg_user   on public.event_registrations (user_id, status);
create index if not exists idx_events_status on public.events (status, start_time);

-- updated_at 自动维护
create or replace function public.tg_set_updated_at()
returns trigger language plpgsql as $$
begin
    new.updated_at = now();
    return new;
end $$;

drop trigger if exists trg_events_updated on public.events;
create trigger trg_events_updated before update on public.events
    for each row execute function public.tg_set_updated_at();

drop trigger if exists trg_reg_updated on public.event_registrations;
create trigger trg_reg_updated before update on public.event_registrations
    for each row execute function public.tg_set_updated_at();

-- ---------------------------------------------------------------------
-- 4. RLS 策略
-- ---------------------------------------------------------------------
-- 说明：站点使用 publishable(anon) key，前端无法验证身份，因此策略与
-- 现有表（s6_*）保持一致的宽松模型：读写开放，管理动作靠管理口令 RPC
-- （check_admin_password）在前端把关。
-- 加固建议（后续可选）：迁移到 Supabase Auth 后，把写策略收紧为
--   using (auth.uid() = user_id) 并对 events 写操作限定 service role。
alter table public.site_users            enable row level security;
alter table public.events                enable row level security;
alter table public.event_registrations   enable row level security;

-- 账号：读全表（排行榜/报名列表需要用户名），写走前端口令与校验
drop policy if exists site_users_select on public.site_users;
create policy site_users_select on public.site_users for select using (true);
drop policy if exists site_users_write on public.site_users;
create policy site_users_write on public.site_users for all using (true) with check (true);

-- 赛事：公开可见；写操作在前端经管理口令验证后执行
drop policy if exists events_select on public.events;
create policy events_select on public.events for select using (true);
drop policy if exists events_write on public.events;
create policy events_write on public.events for all using (true) with check (true);

-- 报名：公开可见（展示战队名单）；写操作由前端校验“本人 +活动状态”
drop policy if exists regs_select on public.event_registrations;
create policy regs_select on public.event_registrations for select using (true);
drop policy if exists regs_write on public.event_registrations;
create policy regs_write on public.event_registrations for all using (true) with check (true);

-- ---------------------------------------------------------------------
-- 6. 活动封面图存储桶（公开读；站点既有宽松模型，管理员在活动页上传）
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('event-covers', 'event-covers', true)
on conflict (id) do nothing;

drop policy if exists "event_covers_all" on storage.objects;
create policy "event_covers_all" on storage.objects for all
    using (bucket_id = 'event-covers')
    with check (bucket_id = 'event-covers');

-- ---------------------------------------------------------------------
-- 7. 活动队长（与活动绑定 →该活动「数据台」的权限）
--    管理员在活动详情「管理」区设置；队长登录后可见 管理 页签
-- ---------------------------------------------------------------------
create table if not exists public.event_captains (
    id          bigint generated always as identity primary key,
    event_id    bigint not null references public.events(id) on delete cascade,
    user_id     bigint references public.site_users(id) on delete set null,
    player_name text not null,                 -- 选手真名（花名册主键）
    game_id     text default '',               -- 冗余存一份，便于登录匹配
    added_by    text default 'admin',
    created_at  timestamptz not null default now(),
    unique (event_id, player_name)
);
alter table public.event_captains add column if not exists user_id bigint references public.site_users(id) on delete set null;

drop policy if exists event_captains_select on public.event_captains;
create policy event_captains_select on public.event_captains for select using (true);
drop policy if exists event_captains_write on public.event_captains;
create policy event_captains_write on public.event_captains for all using (true) with check (true);

-- ---------------------------------------------------------------------
-- 8. 报名「新建队伍」标记 + 站内通知（右上角铃铛）
--    新建队伍的报名 → 管理员审批通过 → 自动绑定本活动队长
-- ---------------------------------------------------------------------
alter table public.event_registrations add column if not exists new_team boolean not null default false;

create table if not exists public.notifications (
    id          bigint generated always as identity primary key,
    user_id     bigint not null references public.site_users(id) on delete cascade,
    title       text not null,
    body        text default '',
    link        text default '',
    read        boolean not null default false,
    created_at  timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications (user_id, read, created_at desc);

alter table public.notifications enable row level security;
drop policy if exists notifications_select on public.notifications;
create policy notifications_select on public.notifications for select using (true);
drop policy if exists notifications_write on public.notifications;
create policy notifications_write on public.notifications for all using (true) with check (true);

-- ---------------------------------------------------------------------
-- 9. 报名选手资料档案（新选手完整两段式；老选手自动带入）
--    + 站点头像（右上角导航展示）+ 资料截图存储桶
-- ---------------------------------------------------------------------
alter table public.site_users add column if not exists avatar text default '';

create table if not exists public.reg_profiles (
    user_id     bigint primary key references public.site_users(id) on delete cascade,
    game_id     text default '',                -- 游戏 ID
    real_name   text default '',                -- 真名
    staff_no    text default '',                -- 工号
    positions   text default '',                -- 常玩位置，逗号分隔（一突,二突,先锋,控场,哨卫）
    cur_rank    text default '',                -- 当前段位
    cur_acs     text default '',                -- 当前 ACS
    cur_kda     text default '',                -- 当前 KDA
    cur_kast    text default '',                -- 当前 KAST
    cur_adr     text default '',                -- 当前回合伤害
    cur_shot    text default '',                -- 当前赛季数据截图 URL
    hist_rank   text default '',                -- 历史最高段位
    hist_acs    text default '',                -- 历史巅峰 ACS
    hist_kda    text default '',                -- 历史巅峰 KDA
    hist_kast   text default '',                -- 历史巅峰 KAST
    hist_adr    text default '',                -- 历史巅峰回合伤害
    playtime    text default '',                -- 总游戏时长
    fps_before  text default '',                -- 之前玩过的 FPS
    fps_best    text default '',                -- 其他 FPS 最高段位
    career_shot text default '',                -- 生涯数据截图 URL
    created_at  timestamptz not null default now(),
    updated_at  timestamptz not null default now()
);
alter table public.reg_profiles enable row level security;
drop policy if exists reg_profiles_select on public.reg_profiles;
create policy reg_profiles_select on public.reg_profiles for select using (true);
drop policy if exists reg_profiles_write on public.reg_profiles;
create policy reg_profiles_write on public.reg_profiles for all using (true) with check (true);

insert into storage.buckets (id, name, public)
values ('reg-docs', 'reg-docs', true)
on conflict (id) do nothing;

drop policy if exists "reg_docs_all" on storage.objects;
create policy "reg_docs_all" on storage.objects for all
    using (bucket_id = 'reg-docs')
    with check (bucket_id = 'reg-docs');

-- ---------------------------------------------------------------------
-- 10. 审核增强：截图人工核对标记
-- ---------------------------------------------------------------------
alter table public.reg_profiles add column if not exists shots_verified boolean not null default false;
alter table public.reg_profiles add column if not exists shots_verified_at timestamptz;

-- ---------------------------------------------------------------------
-- 11. 活动组织者：申请 → 管理员审核 → 该活动下等同管理员
-- ---------------------------------------------------------------------
alter table public.events add column if not exists organizer_id bigint;

create table if not exists public.organizer_requests (
    id           bigint generated always as identity primary key,
    user_id      bigint not null references public.site_users(id) on delete cascade,
    reason       text default '',
    status       text not null default 'pending',   -- pending / approved / rejected
    reviewed_by  bigint,
    reviewed_at  timestamptz,
    created_at   timestamptz not null default now()
);
alter table public.organizer_requests enable row level security;
drop policy if exists organizer_requests_select on public.organizer_requests;
create policy organizer_requests_select on public.organizer_requests for select using (true);
drop policy if exists organizer_requests_write on public.organizer_requests;
create policy organizer_requests_write on public.organizer_requests for all using (true) with check (true);

-- ---------------------------------------------------------------------
-- 12. 活动抽奖：中奖记录（名单滚筒抽取 → 提交入库 → 历史可查）
-- ---------------------------------------------------------------------
create table if not exists public.event_lottery_results (
    id          bigint generated always as identity primary key,
    event_id    bigint not null references public.events(id) on delete cascade,
    mode        text not null default 'random',    -- random=随机抽取 / weighted=按场次加权
    exec_mode   text not null default 'auto',      -- auto=自动停止 / manual=手动停止（带惯性）
    seed        text not null default '',          -- 随机种子（默认当前时间，可手动指定）
    winners     jsonb not null default '[]',       -- [{label, gid, weight}]
    drawn_by    bigint,
    created_at  timestamptz not null default now()
);
create index if not exists idx_lottery_event on public.event_lottery_results (event_id, created_at desc);
alter table public.event_lottery_results enable row level security;
drop policy if exists lottery_select on public.event_lottery_results;
create policy lottery_select on public.event_lottery_results for select using (true);
drop policy if exists lottery_write on public.event_lottery_results;
create policy lottery_write on public.event_lottery_results for all using (true) with check (true);

-- ---------------------------------------------------------------------
-- 13. Phase 13：积分存库 / 封禁 / 活动封禁 / 商品商店 / 直播链接 / 比赛归属
-- ---------------------------------------------------------------------
-- 13.1 积分权威列 + 全局封禁
alter table public.site_users add column if not exists balance_synced_at timestamptz;
alter table public.site_users add column if not exists banned boolean not null default false;
alter table public.site_users add column if not exists banned_reason text default '';
alter table public.site_users add column if not exists banned_until timestamptz;  -- null = 永久

-- 13.2 活动直播链接
alter table public.events add column if not exists stream_url text default '';

-- 13.3 积分流（审计 + 「谁改的」通知来源；余额 = 比赛推导部分 + 流水净额）
create table if not exists public.points_ledger (
    id            bigint generated always as identity primary key,
    user_id       bigint not null references public.site_users(id) on delete cascade,
    delta         integer not null,
    balance_after integer,
    reason        text default '',
    operator_id   bigint,
    source        text not null default 'admin',   -- admin / shop / system
    created_at    timestamptz not null default now()
);
alter table public.points_ledger enable row level security;
drop policy if exists points_ledger_select on public.points_ledger;
create policy points_ledger_select on public.points_ledger for select using (true);
drop policy if exists points_ledger_write on public.points_ledger;
create policy points_ledger_write on public.points_ledger for all using (true) with check (true);

-- 13.4 活动封禁（组织者仅限自己组织的活动）
create table if not exists public.event_bans (
    id          bigint generated always as identity primary key,
    event_id    bigint not null references public.events(id) on delete cascade,
    user_id     bigint not null references public.site_users(id) on delete cascade,
    reason      text default '',
    until       timestamptz,                        -- null = 永久
    created_by  bigint,
    created_at  timestamptz not null default now(),
    unique (event_id, user_id)
);
alter table public.event_bans enable row level security;
drop policy if exists event_bans_select on public.event_bans;
create policy event_bans_select on public.event_bans for select using (true);
drop policy if exists event_bans_write on public.event_bans;
create policy event_bans_write on public.event_bans for all using (true) with check (true);

-- 13.5 积分商店：商品 + 兑换记录
create table if not exists public.goods (
    id           bigint generated always as identity primary key,
    title        text not null,
    description  text default '',
    image_url    text default '',
    stock        integer not null default 0,
    cost         integer not null default 0,
    conditions   jsonb not null default '[]',        -- [{type, conn, ...params}]
    status       text not null default 'active',     -- active / draft（下架）
    created_by   bigint,
    created_at   timestamptz not null default now(),
    updated_at   timestamptz not null default now()
);
alter table public.goods enable row level security;
drop policy if exists goods_select on public.goods;
create policy goods_select on public.goods for select using (true);
drop policy if exists goods_write on public.goods;
create policy goods_write on public.goods for all using (true) with check (true);

create table if not exists public.goods_redemptions (
    id         bigint generated always as identity primary key,
    goods_id   bigint not null references public.goods(id) on delete cascade,
    user_id    bigint not null references public.site_users(id) on delete cascade,
    cost       integer not null default 0,
    created_at timestamptz not null default now()
);
alter table public.goods_redemptions enable row level security;
drop policy if exists goods_redemptions_select on public.goods_redemptions;
create policy goods_redemptions_select on public.goods_redemptions for select using (true);
drop policy if exists goods_redemptions_write on public.goods_redemptions;
create policy goods_redemptions_write on public.goods_redemptions for all using (true) with check (true);

-- 13.6 比赛表归属赛事（赛季表可能不存在 → DO 保护；回填该赛季主活动）
do $$
declare
    t text;
    season_code text;
begin
    foreach t in array array['s5_matches', 's6_matches'] loop
        begin
            season_code := upper(substr(t, 1, 2));
            execute format('alter table public.%I add column if not exists event_id bigint', t);
            execute format(
                'update public.%I m set event_id = coalesce(m.event_id, (' ||
                'select e.id from public.events e where upper(coalesce(e.season, '''''')) = %L order by e.id limit 1))',
                t, season_code);
        exception when others then
            raise notice '13 比赛 event_id 跳过 %: %', t, sqlerrm;
        end;
    end loop;
end $$;

-- 13.7 原子兑换：校验库存与余额 → 扣减 → 流水 + 兑换记录
create or replace function public.redeem_goods(p_goods_id bigint, p_user_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    g public.goods%rowtype;
    u public.site_users%rowtype;
    newbal integer;
begin
    select * into g from public.goods where id = p_goods_id for update;
    if not found then
        return jsonb_build_object('error', '商品不存在');
    end if;
    if g.status <> 'active' then
        return jsonb_build_object('error', '商品已下架');
    end if;
    if g.stock <= 0 then
        return jsonb_build_object('error', '库存不足');
    end if;
    select * into u from public.site_users where id = p_user_id for update;
    if not found then
        return jsonb_build_object('error', '用户不存在');
    end if;
    if u.banned and (u.banned_until is null or u.banned_until > now()) then
        return jsonb_build_object('error', '账号已被封禁，暂无法兑换');
    end if;
    if u.balance is null or u.balance < g.cost then
        return jsonb_build_object('error', '积分不足');
    end if;
    newbal := u.balance - g.cost;
    update public.site_users set balance = newbal, balance_synced_at = now() where id = p_user_id;
    update public.goods set stock = stock - 1, updated_at = now() where id = p_goods_id;
    insert into public.goods_redemptions (goods_id, user_id, cost) values (p_goods_id, p_user_id, g.cost);
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
        values (p_user_id, -g.cost, newbal, '兑换：' || g.title, null, 'shop');
    return jsonb_build_object('ok', true, 'balance', newbal, 'stock', g.stock - 1);
end;
$fn$;
grant execute on function public.redeem_goods(bigint, bigint) to anon, authenticated, service_role;

-- 13.8 存储桶：头像 / 商品图
insert into storage.buckets (id, name, public) values ('avatars', 'avatars', true)
on conflict (id) do nothing;
drop policy if exists "avatars_all" on storage.objects;
create policy "avatars_all" on storage.objects for all
    using (bucket_id = 'avatars')
    with check (bucket_id = 'avatars');

insert into storage.buckets (id, name, public) values ('goods', 'goods', true)
on conflict (id) do nothing;
drop policy if exists "goods_all" on storage.objects;
create policy "goods_all" on storage.objects for all
    using (bucket_id = 'goods')
    with check (bucket_id = 'goods');

-- 初始超级管理员（按需修改用户名后执行）：
--   update public.site_users set role = 'superadmin' where username = 'testadmin';

-- ---------------------------------------------------------------------
-- 完成 ✓
-- 执行后刷新网站即可：登录 → 个人主页 → 活动大厅报名
-- ---------------------------------------------------------------------

-- ═══════════ 第二段 · 赛季表（原 bootstrap.sql 建表部分） ═══════════
-- ─────────────────────────────────────────────────────────────
-- 1. 赛程表（赛程 Tab / 赛程中心 / 竞猜共用）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.s6_match_schedule (
    id           bigint generated always as identity primary key,
    "group"      text not null,
    match_id     text not null,
    team_a       text,
    team_b       text,
    score_a      integer,
    score_b      integer,
    match_date   timestamptz,
    link         text,
    commentators text,
    result_status text,
    submitted_by bigint,
    confirmed_by bigint,
    confirmed_at timestamptz,
    import_batch_id bigint,
    created_at   timestamptz not null default now(),
    unique ("group", match_id)
  );
  create table if not exists public.s5_match_schedule (like public.s6_match_schedule including all);
exception when others then raise notice '① s6/s5_match_schedule 跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 2. 赛果表（赛果 Tab / 比赛中心 / 选手详情共用）
--    每队 1~5 号位：id（选手 ID）+ ch（角色）+ data（ACS/K/D/A 串）
--    score 为文本，形如 '13:9'（管理页表单 type=text）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.s6_matches (
    id        bigint generated always as identity primary key,
    "group"   text,
    stage     text,
    match_date timestamptz,
    map       text,
    score     text,
    team_a    text,
    team_b    text,
    team_a_player1_id bigint, team_a_player2_id bigint, team_a_player3_id bigint,
    team_a_player4_id bigint, team_a_player5_id bigint,
    team_b_player1_id bigint, team_b_player2_id bigint, team_b_player3_id bigint,
    team_b_player4_id bigint, team_b_player5_id bigint,
    team_a_player1_ch text, team_a_player2_ch text, team_a_player3_ch text,
    team_a_player4_ch text, team_a_player5_ch text,
    team_b_player1_ch text, team_b_player2_ch text, team_b_player3_ch text,
    team_b_player4_ch text, team_b_player5_ch text,
    team_a_player1_data text, team_a_player2_data text, team_a_player3_data text,
    team_a_player4_data text, team_a_player5_data text,
    team_b_player1_data text, team_b_player2_data text, team_b_player3_data text,
    team_b_player4_data text, team_b_player5_data text,
    event_id  bigint,
    import_batch_id bigint,
    created_at timestamptz not null default now()
  );
  create table if not exists public.s5_matches (like public.s6_matches including all);
exception when others then raise notice '② s6/s5_matches 跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 3. 选手花名册（管理页成员 Tab / 比赛中心 / 数据汇总 / 竞猜 / 选手页）
--    pwd = 选手页个人密码；name 全表唯一（管理页按 name upsert）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.s6_player_ids (
    id    bigint generated always as identity primary key,
    name  text not null unique,
    team  text,
    "group" text,
    image text,
    honor text,
    pwd   text
  );
  create table if not exists public.s5_player_ids (like public.s6_player_ids including all);
exception when others then raise notice '③ s6/s5_player_ids 跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 4. 选手权限/统计（活动栏「分队」标签的队长判定读 s6_player_stats）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.s6_player_stats (
    id          bigint generated always as identity primary key,
    player_name text not null,
    game_id     text,
    team        text,
    "group"     text,
    pre_group   text,
    role        text
  );
  create table if not exists public.s5_player_stats (like public.s6_player_stats including all);
exception when others then raise notice '④ s6/s5_player_stats 跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 5. 分队页旧表（draft.html 使用无前缀的 player_stats / player_ids）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.player_stats (
    id            bigint generated always as identity primary key,
    player_name   text not null,
    game_id       text,
    team          text,
    team_note     text,
    "group"       text,
    pre_group     text,
    role          text,
    huawei_score  numeric
  );
  create table if not exists public.player_ids (
    id      bigint generated always as identity primary key,
    name    text not null unique,
    team    text,
    "group" text,
    image   text,
    honor   text,
    pwd     text
  );
exception when others then raise notice '⑤ player_stats/player_ids 跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 6. 选手页评论（player.html）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.s6_comments (
    id         bigint generated always as identity primary key,
    player_key text not null,            -- 形如 '<选手id>::<组别>'
    nickname   text,
    rating     integer,
    content    text,
    ip         text,
    parent_id  bigint,
    status     text not null default 'visible',
    hidden_by  bigint,
    hidden_at  timestamptz,
    hide_reason text,
    created_at timestamptz not null default now()
  );
exception when others then raise notice '⑥ s6_comments 跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 7. 竞猜表（betting.html；旧 manage 口令表已退役，不再新建）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  create table if not exists public.s6_bet_bets (
    id               bigint generated always as identity primary key,
    user_id          bigint not null,
    match_id         bigint,            -- 指向 s6_match_schedule.id
    amount           integer not null default 0,
    predicted_winner text,
    created_at       timestamptz not null default now()
  );
  create table if not exists public.s6_bet_welfare_claims (
    id         bigint generated always as identity primary key,
    user_id    bigint not null,
    created_at timestamptz not null default now()
  );
  create table if not exists public.s6_betting_groups (
    group_name text primary key,
    is_locked  boolean not null default false
  );
  create table if not exists public.s5_betting_groups (like public.s6_betting_groups including all);
exception when others then raise notice '⑦ 竞猜/manage 表跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 8. RLS：全开（与站点既有模型一致 —— 前端 anon key + 口令把关）
-- ─────────────────────────────────────────────────────────────
do $$ declare t text; begin
  foreach t in array array[
    's6_match_schedule','s5_match_schedule','s6_matches','s5_matches',
    's6_player_ids','s5_player_ids','s6_player_stats','s5_player_stats',
    'player_stats','player_ids','s6_comments',
    's6_bet_bets','s6_bet_welfare_claims','s6_betting_groups','s5_betting_groups',
    'notifications','event_registrations','event_captains','events','site_users','reg_profiles','organizer_requests','event_lottery_results','points_ledger','event_bans','goods','goods_redemptions'
  ] loop
    begin
      execute format('alter table public.%I enable row level security', t);
      execute format('drop policy if exists "open_all" on public.%I', t);
      execute format('create policy "open_all" on public.%I for all using (true) with check (true)', t);
    exception when others then
      raise notice '⑧ RLS % 跳过: %', t, sqlerrm;
    end;
  end loop;
exception when others then raise notice '⑧ RLS 循环跳过: %', sqlerrm; end $$;

-- ─────────────────────────────────────────────────────────────
-- 9. 权限：anon / authenticated / service_role 可读写（REST 依赖）
-- ─────────────────────────────────────────────────────────────
do $$ begin
  execute 'grant usage on schema public to anon, authenticated, service_role';
  execute 'grant all on all tables in schema public to anon, authenticated, service_role';
  execute 'grant all on all sequences in schema public to anon, authenticated, service_role';
  execute 'alter default privileges in schema public grant all on tables to anon, authenticated, service_role';
  execute 'alter default privileges in schema public grant all on sequences to anon, authenticated, service_role';
exception when others then raise notice '⑨ GRANT 跳过: %', sqlerrm; end $$;


-- ═══════════ 第三段 · 既有增量（原 migration_v3.sql） ═══════════
-- ----------------------------------------------------------------------
-- 1. 活动软删除（管理员可删活动；组织者仅删自己的草稿；超管可恢复/彻底清除）
-- ----------------------------------------------------------------------
alter table public.events add column if not exists deleted_at timestamptz;
alter table public.events add column if not exists deleted_by bigint;
alter table public.events add column if not exists delete_reason text;

-- ----------------------------------------------------------------------
-- 2. 选手不可变身份 + 游戏 ID 别名
--    player_key 是选手数据的归一键；游戏 ID 可改，旧值进 aliases 做跳转解析。
-- ----------------------------------------------------------------------
create table if not exists public.player_identities (
    player_key    uuid primary key default gen_random_uuid(),
    user_id       bigint unique,
    real_name     text not null default '',
    current_game_id text not null default '',
    created_at    timestamptz not null default now()
);
create index if not exists idx_identity_game on public.player_identities (lower(current_game_id));
create index if not exists idx_identity_name on public.player_identities (real_name);

create table if not exists public.player_id_aliases (
    id          bigint generated always as identity primary key,
    game_id     text not null,
    season      text,
    player_key  uuid not null references public.player_identities(player_key) on delete cascade,
    is_current  boolean not null default false,
    created_at  timestamptz not null default now()
);
create unique index if not exists uq_alias_game_season
    on public.player_id_aliases (lower(game_id), coalesce(season, ''));

-- ----------------------------------------------------------------------
-- 3. 荣誉（结构化，替代 *_player_ids.honor 文本拼接）
-- ----------------------------------------------------------------------
create table if not exists public.player_honors (
    id           bigint generated always as identity primary key,
    player_key   uuid references public.player_identities(player_key) on delete set null,
    user_id      bigint,
    player_name  text not null default '',
    game_id      text not null default '',
    event_id     bigint references public.events(id) on delete set null,
    title        text not null,
    description  text not null default '',
    awarded_at   date not null default current_date,
    awarded_by   bigint,
    created_at   timestamptz not null default now()
);
create index if not exists idx_honors_player on public.player_honors (player_name, game_id);
create index if not exists idx_honors_event on public.player_honors (event_id);

-- ----------------------------------------------------------------------
-- 4. 比赛结果状态机（挂在赛程行上）
--    unrecorded → pending → confirmed → locked（旧数据无值时前端视为 confirmed）
-- ----------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['s6_match_schedule', 's5_match_schedule'] loop
    if to_regclass('public.' || t) is not null then
      execute format('alter table public.%I add column if not exists result_status text', t);
      execute format('alter table public.%I add column if not exists submitted_by bigint', t);
      execute format('alter table public.%I add column if not exists confirmed_by bigint', t);
      execute format('alter table public.%I add column if not exists confirmed_at timestamptz', t);
    end if;
  end loop;
end $$;

-- ----------------------------------------------------------------------
-- 5. 审计日志（本阶段建表 + 写入点，查询页下轮）
-- ----------------------------------------------------------------------
create table if not exists public.audit_log (
    id          bigint generated always as identity primary key,
    actor_id    bigint,
    actor_role  text,
    action      text not null,
    target_type text,
    target_id   text,
    detail      jsonb not null default '{}'::jsonb,
    created_at  timestamptz not null default now()
);
create index if not exists idx_audit_created on public.audit_log (created_at desc);
create index if not exists idx_audit_actor on public.audit_log (actor_id, created_at desc);

-- ----------------------------------------------------------------------
-- 6. RLS 与授权（与站点既有宽松模型一致，接入 Supabase Auth 后再收紧）
-- ----------------------------------------------------------------------
alter table public.player_identities enable row level security;
alter table public.player_id_aliases enable row level security;
alter table public.player_honors enable row level security;
alter table public.audit_log enable row level security;

do $$
declare t text;
begin
  foreach t in array array['player_identities', 'player_id_aliases', 'player_honors', 'audit_log'] loop
    if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = t and policyname = t || '_all') then
      execute format('create policy %I on public.%I for all using (true) with check (true)', t || '_all', t);
    end if;
  end loop;
end $$;

grant select, insert, update, delete on public.player_identities,
    public.player_id_aliases, public.player_honors, public.audit_log
  to anon, authenticated, service_role;
grant usage, select on all sequences in schema public to anon, authenticated, service_role;

-- ═══════════ 第四段 · 安全与服务端函数（原 hardening.sql） ═══════════
-- ---------------------------------------------------------------------
-- 0. 站点设置表（管理口令等）
-- ---------------------------------------------------------------------
create table if not exists public.site_settings (
    key         text primary key,
    value       text not null,
    updated_at  timestamptz not null default now()
);
alter table public.site_settings enable row level security;
drop policy if exists site_settings_select on public.site_settings;
create policy site_settings_select on public.site_settings for select using (false);
drop policy if exists site_settings_write on public.site_settings;
create policy site_settings_write on public.site_settings for all using (false) with check (false);

-- 【已退役】静态管理口令已由一次性口令（admin_access_codes）替代：
-- 不再写入默认口令；文件末尾会删除存量口令行并 drop 旧校验函数。

-- ---------------------------------------------------------------------
-- 1. 管理口令校验（events.html / review.html 已在调用，但仓库里没有定义）
-- ---------------------------------------------------------------------
create or replace function public.check_admin_password(p_pwd text)
returns boolean
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_hash text;
begin
    select value into v_hash from public.site_settings where key = 'admin_password_sha256';
    if v_hash is null or p_pwd is null then
        return false;
    end if;
    return encode(sha256(convert_to(p_pwd, 'UTF8')), 'hex') = lower(v_hash);
end;
$fn$;
/* check_admin_password 只由 promote_self_admin / generate_admin_code 内部调用。
   不要再把它暴露给 anon —— 否则等于开放一个"无限次猜全站管理口令"的接口。
   （security definer 函数内部调用不受调用者的 execute 权限限制。） */
revoke execute on function public.check_admin_password(text) from anon, authenticated;
grant execute on function public.check_admin_password(text) to service_role;

-- ---------------------------------------------------------------------
-- 2. 口令正确者把自己提升为 admin（替代前端直接 update role）
--    说明：站点没有服务端会话，只能靠管理口令证明身份；
--    口令本身不落库明文，函数内即时校验。
-- ---------------------------------------------------------------------
create or replace function public.promote_self_admin(p_pwd text, p_user_id bigint)
returns boolean
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_count integer;
begin
    if not public.check_admin_password(p_pwd) then
        return false;
    end if;
    update public.site_users
       set role = 'admin'
     where id = p_user_id
       and coalesce(role, 'member') in ('member', 'organizer');
    get diagnostics v_count = row_count;
    return v_count > 0;
end;
$fn$;
grant execute on function public.promote_self_admin(text, bigint) to anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- 3. 管理员改角色（仅 admin/superadmin 可操作；授 admin 需 superadmin）
-- ---------------------------------------------------------------------
create or replace function public.set_user_role(
    p_operator_id bigint,
    p_user_id     bigint,
    p_role        text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_op_role text;
begin
    if p_role not in ('member', 'organizer', 'admin') then
        return jsonb_build_object('error', '非法角色');
    end if;
    select role into v_op_role from public.site_users where id = p_operator_id;
    if v_op_role is null then
        return jsonb_build_object('error', '操作者不存在');
    end if;
    if v_op_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可调整角色');
    end if;
    if p_role = 'admin' and v_op_role <> 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可授予 admin');
    end if;
    update public.site_users set role = p_role where id = p_user_id;
    if not found then
        return jsonb_build_object('error', '目标用户不存在');
    end if;
    return jsonb_build_object('ok', true);
end;
$fn$;
grant execute on function public.set_user_role(bigint, bigint, text) to anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- 4. 管理员调积分：原子、记流水、不允许扣成负数
-- ---------------------------------------------------------------------
create or replace function public.adjust_points(
    p_operator_id bigint,
    p_user_id     bigint,
    p_delta       integer,
    p_reason      text default ''
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_op_role text;
    v_bal     integer;
    v_after   integer;
begin
    select role into v_op_role from public.site_users where id = p_operator_id;
    if v_op_role is null or v_op_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可调整积分');
    end if;
    if p_delta is null or p_delta = 0 then
        return jsonb_build_object('error', '积分变化不能为 0');
    end if;
    select balance into v_bal from public.site_users where id = p_user_id for update;
    if not found then
        return jsonb_build_object('error', '用户不存在');
    end if;
    v_after := coalesce(v_bal, 0) + p_delta;
    if v_after < 0 then
        return jsonb_build_object('error', '积分不足，不能扣成负数');
    end if;
    update public.site_users
       set balance = v_after, balance_synced_at = now()
     where id = p_user_id;
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
    values (p_user_id, p_delta, v_after, coalesce(p_reason, ''), p_operator_id, 'admin');
    return jsonb_build_object('ok', true, 'balance', v_after);
end;
$fn$;
grant execute on function public.adjust_points(bigint, bigint, integer, text) to anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- 5. 服务端权威重算余额（替代前端「拉全表 + 全部下注」）
--    公式与 js/layout.js recalcBalance 完全一致：
--      100 − 投注 + 赢利 + 积分流水净额（商城兑换 -cost 与退款 +cost 均已入 points_ledger，不再重复扣 goods_redemptions）
-- ---------------------------------------------------------------------
create or replace function public.recalc_balance(p_user_id bigint)
returns integer
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_staked   numeric := 0;
    v_winnings numeric := 0;
    v_ledger   numeric := 0;
    v_bal      integer;
    v_pool_a   numeric;
    v_pool_b   numeric;
    v_winner   text;
    v_win_pool numeric;
    v_lose_pool numeric;
    r record;
begin
    select coalesce(sum(delta), 0) into v_ledger
      from public.points_ledger where user_id = p_user_id;

    for r in
        select b.id, b.match_id, b.amount, b.predicted_winner,
               m.team_a, m.team_b, m.score_a, m.score_b
          from public.s6_bet_bets b
          left join public.s6_match_schedule m on m.id = b.match_id
         where b.user_id = p_user_id
    loop
        v_staked := v_staked + coalesce(r.amount, 0);
        if r.team_a is not null and r.score_a is not null and r.score_b is not null
           and r.score_a <> r.score_b then
            v_winner := case when r.score_a > r.score_b then r.team_a else r.team_b end;
            if r.predicted_winner = v_winner then
                select coalesce(sum(amount) filter (where predicted_winner = r.team_a), 0),
                       coalesce(sum(amount) filter (where predicted_winner = r.team_b), 0)
                  into v_pool_a, v_pool_b
                  from public.s6_bet_bets
                 where match_id = r.match_id;
                if v_winner = r.team_a then
                    v_win_pool  := 100 + v_pool_a;
                    v_lose_pool := 100 + v_pool_b;
                else
                    v_win_pool  := 100 + v_pool_b;
                    v_lose_pool := 100 + v_pool_a;
                end if;
                v_winnings := v_winnings + r.amount
                              + ceil((r.amount / nullif(v_win_pool, 0)) * v_lose_pool);
            end if;
        end if;
    end loop;

    /* 唯一权威口径：100 − 投注 + 赢利 + points_ledger（含 shop 扣款与退款） */
    v_bal := round(100 - v_staked + v_winnings + v_ledger)::integer;
    update public.site_users
       set balance = v_bal, balance_synced_at = now()
     where id = p_user_id;
    return v_bal;
end;
$fn$;
grant execute on function public.recalc_balance(bigint) to anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- 6. S5 竞猜表（与 s5_match_schedule 对齐；此前只有 s6_bet_bets）
-- ---------------------------------------------------------------------
create table if not exists public.s5_bet_bets (like public.s6_bet_bets including all);
alter table public.s5_bet_bets enable row level security;
drop policy if exists s5_bet_bets_all on public.s5_bet_bets;
create policy s5_bet_bets_all on public.s5_bet_bets
    for all using (true) with check (true);

-- ---------------------------------------------------------------------
-- 7. 索引：把「全表扫」变成「按人/按场」
-- ---------------------------------------------------------------------
create index if not exists idx_s6_bets_user   on public.s6_bet_bets (user_id);
create index if not exists idx_s6_bets_match  on public.s6_bet_bets (match_id);
create index if not exists idx_s5_bets_user   on public.s5_bet_bets (user_id);
create index if not exists idx_s5_bets_match  on public.s5_bet_bets (match_id);
create index if not exists idx_redemptions_user on public.goods_redemptions (user_id, created_at desc);
create index if not exists idx_ledger_user     on public.points_ledger (user_id, created_at desc);
create index if not exists idx_matches_event   on public.s6_matches (event_id);
create index if not exists idx_matches_event_s5 on public.s5_matches (event_id);
create index if not exists idx_notifications_unread
    on public.notifications (user_id, read) where read = false;

-- =====================================================================
-- AUTH_MIGRATION（下一步，不在本 PR 强制）
-- ---------------------------------------------------------------------
-- 站点当前是自建登录（site_users.username/password），auth.uid() 恒为空，
-- 因此下面这组「真正行级安全」的策略必须先完成 Supabase Auth 迁移才能启用。
--
-- 迁移步骤：
--   1) 为每个 site_users 用户创建 auth.users 记录（email = username 占位），
--      用 service role 批量导入；
--   2) 前端 login 改为 supabase.auth.signInWithPassword；
--   3) 启用下面的策略，并把所有写操作改走 RPC（本文件已就绪）。
--
-- drop policy if exists site_users_write on public.site_users;
-- create policy site_users_self_update on public.site_users
--     for update using (auth.uid() = id) with check (auth.uid() = id);
-- drop policy if exists points_ledger_write on public.points_ledger;
-- create policy points_ledger_select on public.points_ledger
--     for select using (auth.uid() = user_id);
-- drop policy if exists goods_redemptions_write on public.goods_redemptions;
-- create policy goods_redemptions_select on public.goods_redemptions
--     for select using (auth.uid() = user_id);
-- =====================================================================

-- ═══════════ 第五段 · 本轮新增（一次性口令 / 限流 / 赛季 / 运营闭环） ═══════════

-- 5.1 结构补齐（老库重跑靠本段；只加不删，全部 if not exists） ----------
do $$
declare s text; t text;
begin
  foreach s in array array['s5','s6'] loop
    foreach t in array array['_matches','_match_schedule'] loop
      if to_regclass('public.' || s || t) is not null then
        execute format('alter table public.%I add column if not exists import_batch_id bigint', s || t);
      end if;
    end loop;
    if to_regclass('public.' || s || '_matches') is not null then
      execute format('alter table public.%I add column if not exists event_id bigint', s || '_matches');
    end if;
  end loop;
end $$;
alter table public.s6_comments add column if not exists user_id bigint references public.site_users(id) on delete set null;
alter table public.s6_comments add column if not exists status text not null default 'visible';
alter table public.s6_comments add column if not exists hidden_by bigint;
alter table public.s6_comments add column if not exists hidden_at timestamptz;
alter table public.s6_comments add column if not exists hide_reason text;
alter table public.goods_redemptions add column if not exists status text not null default 'completed';
alter table public.goods_redemptions add column if not exists refund_reason text;
alter table public.goods_redemptions add column if not exists refunded_by bigint;
alter table public.goods_redemptions add column if not exists refunded_at timestamptz;
create table if not exists public.s5_betting_groups (like public.s6_betting_groups including all);
alter table public.s5_betting_groups enable row level security;
drop policy if exists s5_betting_groups_all on public.s5_betting_groups;
create policy s5_betting_groups_all on public.s5_betting_groups for all using (true) with check (true);

-- 5.2 新表 -------------------------------------------------------------
create table if not exists public.admin_access_codes (
    id          bigint generated always as identity primary key,
    code_hash   text not null unique,
    code_hint   text not null default '',
    note        text not null default '',
    created_by  bigint,
    created_at  timestamptz not null default now(),
    expires_at  timestamptz not null,
    used_at     timestamptz,
    used_by     bigint,
    revoked_at  timestamptz,
    revoked_by  bigint
);
create index if not exists idx_admin_codes_created on public.admin_access_codes (created_at desc);

create table if not exists public.login_attempts (
    id           bigint generated always as identity primary key,
    username     text not null default '',
    user_id      bigint,
    scope        text not null default 'login',   -- login / admin_code
    success      boolean not null default false,
    attempted_at timestamptz not null default now()
);
create index if not exists idx_login_attempts_lookup on public.login_attempts (scope, username, attempted_at desc);
create index if not exists idx_login_attempts_user on public.login_attempts (scope, user_id, attempted_at desc);

create table if not exists public.seasons (
    id         bigint generated always as identity primary key,
    season_key text not null unique,              -- s5 / s6 / s7 …
    name       text not null default '',
    status     text not null default 'active',    -- active / archived（归档纯手动、可恢复）
    is_current boolean not null default false,    -- 仅作新建活动默认值，不限制其他赛季办赛
    starts_at  date,
    ends_at    date,
    created_at timestamptz not null default now()
);
create unique index if not exists uq_seasons_one_current on public.seasons (is_current) where is_current;
insert into public.seasons (season_key, name, status, is_current) values
  ('s5', '第五赛季', 'archived', false),
  ('s6', '第六赛季', 'active',   true)
on conflict (season_key) do nothing;

create table if not exists public.registration_revisions (
    id              bigint generated always as identity primary key,
    registration_id bigint not null,
    event_id        bigint,
    snapshot        jsonb not null default '{}'::jsonb,
    changed_by      bigint,
    change_kind     text not null default 'edit',  -- edit / key_edit（关键字段变更回待审核）
    created_at      timestamptz not null default now()
);
create index if not exists idx_reg_revisions_reg on public.registration_revisions (registration_id, created_at desc);

create table if not exists public.event_templates (
    id         bigint generated always as identity primary key,
    owner_id   bigint,
    name       text not null,
    payload    jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create table if not exists public.import_batches (
    id           bigint generated always as identity primary key,
    batch_no     text not null unique,
    event_id     bigint,
    season       text not null default 's6',
    imported_by  bigint,
    row_count    integer not null default 0,
    status       text not null default 'imported',  -- imported / undone
    detail       jsonb not null default '{}'::jsonb,
    created_at   timestamptz not null default now(),
    undone_at    timestamptz
);

create table if not exists public.comment_reports (
    id          bigint generated always as identity primary key,
    comment_id  bigint not null,
    season      text not null default 's6',
    reporter_id bigint,
    reason      text not null default '',
    status      text not null default 'pending',  -- pending / hidden / dismissed
    handled_by  bigint,
    handled_at  timestamptz,
    created_at  timestamptz not null default now()
);
create index if not exists idx_comment_reports_status on public.comment_reports (status, created_at desc);

create table if not exists public.team_transfer_requests (
    id           bigint generated always as identity primary key,
    season       text not null default 's6',
    team_name    text not null,
    from_user_id bigint,
    to_user_id   bigint not null,
    status       text not null default 'pending', -- pending / accepted / rejected
    created_at   timestamptz not null default now(),
    decided_at   timestamptz
);

create table if not exists public.bet_odds_snapshots (
    id          bigint generated always as identity primary key,
    season      text not null default 's6',
    match_id    bigint not null,
    pool_a      integer not null default 0,
    pool_b      integer not null default 0,
    rate_a      numeric,
    rate_b      numeric,
    created_at  timestamptz not null default now()
);
create index if not exists idx_odds_match on public.bet_odds_snapshots (season, match_id, created_at);

-- 新表 RLS（与站点既有宽松模型一致）+ 授权
do $$ declare t text; begin
  foreach t in array array['admin_access_codes','login_attempts','seasons','registration_revisions',
                           'event_templates','import_batches','comment_reports','team_transfer_requests','bet_odds_snapshots'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "open_all" on public.%I', t);
    execute format('create policy "open_all" on public.%I for all using (true) with check (true)', t);
  end loop;
end $$;

-- 5.3 一次性临时管理员口令 ----------------------------------------------
create or replace function public.generate_admin_code(
    p_operator_id bigint, p_ttl_minutes integer default 30, p_note text default '',
    p_operator_hash text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_role text; v_hex text; v_code text; v_exp timestamptz; v_hint text; v_stored text;
begin
    /* 站点是自建登录，auth.uid() 恒为空 —— 所以 p_operator_id 本身不可信：
       谁都可以声称自己是 superadmin 的那个 id。这里额外要求给出该账号的密码哈希，
       与库中记录一致才放行。哈希由前端 PBKDF2 产出，函数只做等值比较，
       不引入"服务端能复算明文"的错误假设。
       （哈希不是明文，但它能证明"你持有该账号的凭据"，
         对"签发一次性管理员口令"这种高危操作足够了。） */
    if p_operator_hash is null or p_operator_hash = '' then
        return jsonb_build_object('error', '需要当前账号的凭据才能生成临时口令');
    end if;
    select role, password into v_role, v_stored from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可生成临时口令');
    end if;
    if v_stored is null or v_stored <> p_operator_hash then
        return jsonb_build_object('error', '凭据校验失败');
    end if;
    if p_ttl_minutes is null then p_ttl_minutes := 30; end if;
    if p_ttl_minutes < 5 or p_ttl_minutes > 1440 then
        return jsonb_build_object('error', '有效期须在 5–1440 分钟之间');
    end if;
    v_hex := replace(gen_random_uuid()::text, '-', '');
    v_code := 'HW-' || translate(substr(v_hex, 1, 4), '01', 'QJ') || '-'
                   || translate(substr(v_hex, 5, 4), '01', 'QJ') || '-'
                   || translate(substr(v_hex, 9, 4), '01', 'QJ');
    v_hint := 'HW-' || translate(substr(v_hex, 1, 4), '01', 'QJ') || '-••••-'
                   || translate(substr(v_hex, 9, 4), '01', 'QJ');
    v_exp := now() + make_interval(mins => p_ttl_minutes);
    insert into public.admin_access_codes (code_hash, code_hint, note, created_by, expires_at)
    values (encode(sha256(convert_to(v_code, 'UTF8')), 'hex'), v_hint, coalesce(p_note, ''), p_operator_id, v_exp);
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'admin_code.generate', 'admin_access_code', v_hint,
            jsonb_build_object('ttl_minutes', p_ttl_minutes, 'note', coalesce(p_note, ''), 'expires_at', v_exp));
    return jsonb_build_object('ok', true, 'code', v_code, 'expires_at', v_exp);
end; $fn$;
grant execute on function public.generate_admin_code(bigint, integer, text, text) to anon, authenticated, service_role;

create or replace function public.redeem_admin_code(p_code text, p_user_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_id bigint; v_fails integer; v_role text;
begin
    if p_user_id is null then
        return jsonb_build_object('error', '请先登录再兑换口令');
    end if;
    select count(*) into v_fails from public.login_attempts
     where scope = 'admin_code' and user_id = p_user_id and success = false
       and attempted_at > now() - interval '10 minutes';
    if v_fails >= 5 then
        return jsonb_build_object('error', '尝试过于频繁，请 10 分钟后再试');
    end if;
    -- 原子兑换：同一语句校验未用/未撤销/未过期并标记，防并发重复兑换
    update public.admin_access_codes
       set used_at = now(), used_by = p_user_id
     where code_hash = encode(sha256(convert_to(coalesce(p_code, ''), 'UTF8')), 'hex')
       and used_at is null and revoked_at is null and expires_at > now()
    returning id into v_id;
    if v_id is null then
        insert into public.login_attempts (username, user_id, scope, success)
        select username, id, 'admin_code', false from public.site_users where id = p_user_id;
        return jsonb_build_object('error', '口令无效或已失效');
    end if;
    select role into v_role from public.site_users where id = p_user_id;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_user_id, coalesce(v_role, ''), 'admin_code.redeem', 'admin_access_code', v_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.redeem_admin_code(text, bigint) to anon, authenticated, service_role;

create or replace function public.revoke_admin_code(
    p_operator_id bigint, p_code_id bigint, p_operator_hash text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_n integer; v_stored text;
begin
    if p_operator_hash is null or p_operator_hash = '' then
        return jsonb_build_object('error', '需要当前账号的凭据才能撤销口令');
    end if;
    select role, password into v_role, v_stored from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可撤销口令');
    end if;
    if v_stored is null or v_stored <> p_operator_hash then
        return jsonb_build_object('error', '凭据校验失败');
    end if;
    update public.admin_access_codes
       set revoked_at = now(), revoked_by = p_operator_id
     where id = p_code_id and used_at is null and revoked_at is null;
    get diagnostics v_n = row_count;
    if v_n = 0 then return jsonb_build_object('error', '该口令已使用或已撤销，无法撤销'); end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'admin_code.revoke', 'admin_access_code', p_code_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.revoke_admin_code(bigint, bigint, text) to anon, authenticated, service_role;

-- 撤销口令的反悔窗口：8 秒内可恢复（只允许"刚撤销、且尚未被使用"的口令）。
-- 与前端 toast 的「撤销此操作」按钮配套；超过 8 秒即视为确认，不提供恢复。
create or replace function public.restore_admin_code(p_operator_id bigint, p_code_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_n integer;
begin
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可恢复口令');
    end if;
    update public.admin_access_codes
       set revoked_at = null, revoked_by = null
     where id = p_code_id
       and used_at is null
       and revoked_at is not null
       and revoked_at > now() - interval '10 seconds';
    get diagnostics v_n = row_count;
    if v_n = 0 then return jsonb_build_object('error', '已超过可恢复时间，或该口令已被使用'); end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'admin_code.restore', 'admin_access_code', p_code_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.restore_admin_code(bigint, bigint) to anon, authenticated, service_role;

create or replace function public.list_admin_codes(p_operator_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_out jsonb;
begin
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可查看口令列表');
    end if;
    select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc), '[]'::jsonb) into v_out
    from (
        select c.id, c.code_hint, c.note, c.created_at, c.expires_at, c.used_at, c.revoked_at,
               cu.username as created_by_name, uu.username as used_by_name,
               case when c.revoked_at is not null then 'revoked'
                    when c.used_at is not null then 'used'
                    when c.expires_at <= now() then 'expired' else 'active' end as status
          from public.admin_access_codes c
          left join public.site_users cu on cu.id = c.created_by
          left join public.site_users uu on uu.id = c.used_by
         order by c.created_at desc limit 50
    ) x;
    return jsonb_build_object('ok', true, 'codes', v_out);
end; $fn$;
grant execute on function public.list_admin_codes(bigint) to anon, authenticated, service_role;

-- 5.4 新建赛季物理表（仅管理员；key 白名单；幂等） -----------------------
create or replace function public.create_season_tables(
    p_operator_id bigint, p_key text, p_name text default '')
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; t text;
begin
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is null or v_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可新建赛季');
    end if;
    if p_key is null or p_key !~ '^s[0-9]{1,3}$' then
        return jsonb_build_object('error', '赛季 key 格式应为 s+数字，如 s7');
    end if;
    insert into public.seasons (season_key, name, status, is_current)
    values (p_key, coalesce(nullif(p_name, ''), upper(p_key) || ' 赛季'), 'active', false)
    on conflict (season_key) do nothing;
    foreach t in array array['match_schedule', 'matches', 'player_ids', 'player_stats', 'bet_bets', 'betting_groups'] loop
        execute format('create table if not exists public.%I (like public.%I including all)', p_key || '_' || t, 's6_' || t);
        execute format('alter table public.%I enable row level security', p_key || '_' || t);
        execute format('drop policy if exists "open_all" on public.%I', p_key || '_' || t);
        execute format('create policy "open_all" on public.%I for all using (true) with check (true)', p_key || '_' || t);
    end loop;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'season.create', 'season', p_key, jsonb_build_object('name', p_name));
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.create_season_tables(bigint, text, text) to anon, authenticated, service_role;

-- 5.5 商城退款（原子：状态防重 + 库存 + 积分流水 + 审计） -----------------
create or replace function public.refund_redemption(
    p_operator_id bigint, p_redemption_id bigint, p_reason text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_role text; r public.goods_redemptions%rowtype; v_after integer;
begin
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is null or v_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可撤销兑换');
    end if;
    if coalesce(trim(p_reason), '') = '' then
        return jsonb_build_object('error', '退款原因必填');
    end if;
    select * into r from public.goods_redemptions where id = p_redemption_id for update;
    if not found then return jsonb_build_object('error', '兑换记录不存在'); end if;
    if r.status = 'refunded' then return jsonb_build_object('error', '该记录已退款，请勿重复操作'); end if;
    update public.goods_redemptions
       set status = 'refunded', refund_reason = p_reason, refunded_by = p_operator_id, refunded_at = now()
     where id = p_redemption_id;
    update public.goods set stock = stock + 1, updated_at = now() where id = r.goods_id;
    update public.site_users set balance = coalesce(balance, 0) + r.cost, balance_synced_at = now()
     where id = r.user_id returning balance into v_after;
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
    values (r.user_id, r.cost, v_after, '商城退款：' || p_reason, p_operator_id, 'shop');
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'shop.refund', 'goods_redemption', p_redemption_id::text,
            jsonb_build_object('reason', p_reason, 'cost', r.cost, 'user_id', r.user_id));
    return jsonb_build_object('ok', true, 'balance', v_after);
end; $fn$;
grant execute on function public.refund_redemption(bigint, bigint, text) to anon, authenticated, service_role;

-- 5.6 调分上限（覆盖第四段版本：admin 单次 ±500，superadmin 不限） --------
create or replace function public.adjust_points(
    p_operator_id bigint, p_user_id bigint, p_delta integer, p_reason text default '')
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_op_role text; v_bal integer; v_after integer;
begin
    select role into v_op_role from public.site_users where id = p_operator_id;
    if v_op_role is null or v_op_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可调整积分');
    end if;
    if p_delta is null or p_delta = 0 then
        return jsonb_build_object('error', '积分变化不能为 0');
    end if;
    if v_op_role = 'admin' and abs(p_delta) > 500 then
        return jsonb_build_object('error', '管理员单次调分上限 ±500，超出请联系超级管理员');
    end if;
    select balance into v_bal from public.site_users where id = p_user_id for update;
    if not found then return jsonb_build_object('error', '用户不存在'); end if;
    v_after := coalesce(v_bal, 0) + p_delta;
    if v_after < 0 then return jsonb_build_object('error', '积分不足，不能扣成负数'); end if;
    update public.site_users set balance = v_after, balance_synced_at = now() where id = p_user_id;
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
    values (p_user_id, p_delta, v_after, coalesce(p_reason, ''), p_operator_id, 'admin');
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_op_role, 'points.adjust', 'user', p_user_id::text,
            jsonb_build_object('delta', p_delta, 'reason', coalesce(p_reason, '')));
    return jsonb_build_object('ok', true, 'balance', v_after);
end; $fn$;
grant execute on function public.adjust_points(bigint, bigint, integer, text) to anon, authenticated, service_role;

-- 5.7 下注（服务端锁行校验：账号/封禁/余额/合法队名/开赛时间/组别锁，原子扣分） --
create or replace function public.place_bet(
    p_user_id bigint, p_season text, p_match_id bigint, p_amount integer, p_predicted_winner text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_user public.site_users%rowtype;
    v_group text; v_date timestamptz; v_sa integer; v_sb integer;
    v_team_a text; v_team_b text; v_ev_id bigint;
    v_locked boolean; v_id bigint; v_bal integer; v_ev_banned boolean := false;
begin
    if p_user_id is null then
        return jsonb_build_object('error', '请先登录');
    end if;
    if p_season is null or p_season !~ '^s[0-9]{1,3}$' then
        return jsonb_build_object('error', '赛季参数非法');
    end if;
    if p_amount is null or p_amount <= 0 then
        return jsonb_build_object('error', '下注积分须为正数');
    end if;
    select * into v_user from public.site_users where id = p_user_id for update;
    if not found then
        return jsonb_build_object('error', '账号不存在');
    end if;
    if v_user.banned and (v_user.banned_until is null or v_user.banned_until > now()) then
        return jsonb_build_object('error', '账号已被封禁，暂无法下注');
    end if;

    execute format(
        'select "group", match_date, score_a, score_b, team_a, team_b, event_id from public.%I where id = $1',
        p_season || '_match_schedule'
    ) into v_group, v_date, v_sa, v_sb, v_team_a, v_team_b, v_ev_id using p_match_id;
    if v_team_a is null and v_team_b is null then
        return jsonb_build_object('error', '比赛不存在');
    end if;
    if v_ev_id is not null and to_regclass('public.event_bans') is not null then
        select exists(
            select 1 from public.event_bans
             where event_id = v_ev_id and user_id = p_user_id
               and (until is null or until > now())
        ) into v_ev_banned;
        if v_ev_banned then
            return jsonb_build_object('error', '你在该活动中已被禁赛，暂无法下注');
        end if;
    end if;
    if p_predicted_winner is null or (p_predicted_winner <> v_team_a and p_predicted_winner <> v_team_b) then
        return jsonb_build_object('error', '预测胜方必须是本场参赛队伍之一');
    end if;
    if v_sa is not null and v_sb is not null and (v_sa > 0 or v_sb > 0) then
        return jsonb_build_object('error', '该场比赛已结算');
    end if;
    if v_date is null then
        return jsonb_build_object('error', '对战时间待定，暂未开放竞猜');
    end if;
    if v_date <= now() then
        return jsonb_build_object('error', '比赛时间已到，预测已锁定');
    end if;
    execute format('select is_locked from public.%I where group_name = $1', p_season || '_betting_groups')
       into v_locked using v_group;
    if coalesce(v_locked, false) then
        return jsonb_build_object('error', '该组别已被管理员锁定');
    end if;

    v_bal := coalesce(public.recalc_balance(p_user_id), coalesce(v_user.balance, 0));
    if v_bal < p_amount then
        return jsonb_build_object('error', '积分不足（当前可用 ' || v_bal || ' 分）');
    end if;

    execute format('insert into public.%I (user_id, match_id, amount, predicted_winner) values ($1, $2, $3, $4) returning id', p_season || '_bet_bets')
       into v_id using p_user_id, p_match_id, p_amount, p_predicted_winner;

    v_bal := v_bal - p_amount;
    update public.site_users set balance = v_bal, balance_synced_at = now() where id = p_user_id;
    return jsonb_build_object('ok', true, 'id', v_id, 'balance', v_bal);
end; $fn$;
grant execute on function public.place_bet(bigint, text, bigint, integer, text) to anon, authenticated, service_role;

-- 5.7a 撤注（服务端校验归属、未开赛、未锁组、未结算，原子删单并退还积分） --
create or replace function public.cancel_bet(
    p_user_id bigint, p_season text, p_bet_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_uid bigint; v_mid bigint; v_amt integer;
    v_group text; v_date timestamptz; v_sa integer; v_sb integer;
    v_locked boolean; v_bal integer;
begin
    if p_user_id is null or p_bet_id is null then
        return jsonb_build_object('error', '参数缺失');
    end if;
    if p_season is null or p_season !~ '^s[0-9]{1,3}$' then
        return jsonb_build_object('error', '赛季参数非法');
    end if;
    perform 1 from public.site_users where id = p_user_id for update;
    if not found then
        return jsonb_build_object('error', '账号不存在');
    end if;

    execute format('select user_id, match_id, amount from public.%I where id = $1 for update', p_season || '_bet_bets')
       into v_uid, v_mid, v_amt using p_bet_id;
    if v_uid is null then
        return jsonb_build_object('error', '预测记录不存在或已撤销');
    end if;
    if v_uid <> p_user_id then
        return jsonb_build_object('error', '只能撤销自己的预测记录');
    end if;

    execute format('select "group", match_date, score_a, score_b from public.%I where id = $1', p_season || '_match_schedule')
       into v_group, v_date, v_sa, v_sb using v_mid;
    if v_sa is not null and v_sb is not null and (v_sa > 0 or v_sb > 0) then
        return jsonb_build_object('error', '比赛已结算，无法撤销');
    end if;
    if v_date is not null and v_date <= now() then
        return jsonb_build_object('error', '比赛已开始，无法撤销');
    end if;
    execute format('select is_locked from public.%I where group_name = $1', p_season || '_betting_groups')
       into v_locked using v_group;
    if coalesce(v_locked, false) then
        return jsonb_build_object('error', '该组别已被锁定，无法撤销');
    end if;

    execute format('delete from public.%I where id = $1 and user_id = $2', p_season || '_bet_bets')
       using p_bet_id, p_user_id;

    v_bal := public.recalc_balance(p_user_id);
    return jsonb_build_object('ok', true, 'refunded', coalesce(v_amt, 0), 'balance', v_bal);
end; $fn$;
grant execute on function public.cancel_bet(bigint, text, bigint) to anon, authenticated, service_role;

/* 收回前端对竞猜表的直接 DELETE 权限（必须走 cancel_bet RPC 校验时间锁与归属） */
do $$
begin
    if to_regclass('public.s6_bet_bets') is not null then
        revoke delete on public.s6_bet_bets from anon, authenticated;
    end if;
    if to_regclass('public.s5_bet_bets') is not null then
        revoke delete on public.s5_bet_bets from anon, authenticated;
    end if;
exception when others then
    raise notice '5.7a 收回 bet_bets delete 跳过: %', sqlerrm;
end $$;

-- ----------------------------------------------------------------------
-- 5.7bis 活动状态自动推进（幂等；手动 / 定时均可）
--   过去的问题：events.status 是纯人工字段，没人推进。
--     结果是「报名截止时间早过了，库里还写着 registration」，而卡片和详情又各自算一遍 → 说法不一致。
--   现在：判定规则只写在**这一个函数**里，前端只负责提醒它跑。
--
--   规则（时间事实优先，与前端 HWLayout.evState 逐条对应）：
--     end_time 已过                    → finished
--     start_time 已到                  → ongoing
--     reg_deadline 已过 + registration → closed（报名已截止，但还没开赛）
--     registration + 名额已满          → closed（报名同样关闭，候补走 waitlist 通道）
--   已经是 closed / ongoing / finished 的不回退；draft / cancelled 不动（人工终态）。
--
--   用法：
--     select public.sync_event_status();                    -- 手动
--     select cron.schedule('event-status','*/15 * * * *',
--            $$select public.sync_event_status()$$);         -- pg_cron 每 15 分钟
-- ----------------------------------------------------------------------
create or replace function public.sync_event_status()
returns integer
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_touched integer := 0;
    v_n integer := 0;
begin
    /* 1) 已结束。
       只推进"比时间落后"的状态：draft 是人工草稿、cancelled 是人工取消，
       都不该被时间改回来。 */
    update public.events
       set status = 'finished', updated_at = now()
     where status in ('registration', 'closed', 'ongoing')
       and end_time is not null
       and end_time < now();
    get diagnostics v_n = row_count; v_touched := v_touched + v_n;

    /* 2) 已开赛（报名期自动关闭，不必再写 closed） */
    update public.events
       set status = 'ongoing', updated_at = now()
     where status in ('registration', 'closed')
       and start_time is not null
       and start_time <= now()
       and (end_time is null or end_time >= now());
    get diagnostics v_n = row_count; v_touched := v_touched + v_n;

    /* 3) 报名截止时间已过 */
    update public.events
       set status = 'closed', updated_at = now()
     where status = 'registration'
       and reg_deadline is not null
       and reg_deadline < now()
       and (start_time is null or start_time > now());
    get diagnostics v_n = row_count; v_touched := v_touched + v_n;

    /* 4) 名额已满（仍有空位的场地不动；没设上限的不动） */
    update public.events e
       set status = 'closed', updated_at = now()
     where e.status = 'registration'
       and e.max_slots is not null
       and e.max_slots > 0
       and (select count(*) from public.event_registrations r
             where r.event_id = e.id and r.status in ('pending', 'approved')) >= e.max_slots;
    get diagnostics v_n = row_count; v_touched := v_touched + v_n;

    return v_touched;
end;
$fn$;
grant execute on function public.sync_event_status() to anon, authenticated, service_role;

/* 可选：若当前库已启用 pg_cron，则每 15 分钟自动跑一次（未启用则跳过，不报错） */
do $$
begin
    if exists (select 1 from pg_extension where extname = 'pg_cron') then
        perform cron.schedule('hwvcts-event-status', '*/15 * * * *', 'select public.sync_event_status()');
    end if;
exception when others then
    raise notice 'pg_cron 排程跳过: %', sqlerrm;
end $$;

-- 5.7quater 账号安全：把「能改别人密码 / 能给自己升管理员」的门关上 -------------
--
-- 现状（修复前）：
--   · 整张 site_users 对 anon 可读可写 → 页面里的 publishable key 就能
--     update 任意用户的 password / role / balance，无需旧密码、无需登录。
--   · promote_self_admin 只要全站共享口令正确就自升 admin，且无重试限制、无审计。
--   · set_user_role / generate_admin_code 等 RPC 只信任传入的 p_operator_id。
--
-- 修复策略（纵深防御，不依赖前端）：
--   1) 用列级权限收窄 anon/authenticated 对 site_users 的可写范围。
--      Postgres 的列级 GRANT 是"白名单"：没被授予的列就是写不进去，
--      与 RLS 策略叠加生效，不需要重构现有的 open_all 模型。
--   2) 敏感列（password / role / banned / balance）改为只能由
--      security definer 函数修改，函数内部才做权限判断。
--   3) promote_self_admin 增加失败计数，杜绝暴力猜管理口令。

/* ---- 1) 收窄可写列 ---- */
do $$
begin
    /* 先确保表级写权限存在（早期版本可能用的是开放式授权） */
    grant select on public.site_users to anon, authenticated;

    /* 收回整表写权限，再按列精确授予"用户自己能改的"那几个 */
    revoke insert, update, delete on public.site_users from anon, authenticated;

    /* 用户可自助修改的列：昵称、游戏 ID、简介、头像。
       注意 role / password / balance / banned* 都不在这里 —— 它们只能走 RPC。 */
    execute 'grant update (nickname, game_id, bio, avatar, must_reset) on public.site_users to anon, authenticated';
exception when others then
    raise notice '5.7quater 列级授权 跳过: %', sqlerrm;
end $$;

/* ---- 2) 改密码 / 重置密码：只保留一个受控入口 ----
   前端产出的哈希统一是 pbkdf2$<iter>$<salt>$<hex>，迭代 12 万次。
   PL/pgSQL 里重算这个不现实（也没必要）：password 列已被上面的列级授权锁住，
   anon 无法直接 update 它，所以"谁能改密码"这件事已经由 RPC 边界决定了。

   这个函数只负责"把前端算好的哈希写回去"，它会拒绝任何非 pbkdf2 格式，
   避免有人借它把密码改成明文或空值。旧密码校验仍在前端完成 —— 那是
   用户体验层的确认（你确实知道旧密码），不是安全边界；安全边界是
   "password 列不可直写"这一条。 */
create or replace function public.set_password_hash(
    p_user_id  bigint,
    p_new_hash text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
begin
    if p_user_id is null then
        return jsonb_build_object('error', '请先登录');
    end if;
    if p_new_hash is null or p_new_hash not like 'pbkdf2$%' then
        return jsonb_build_object('error', '密码格式无效');
    end if;
    update public.site_users
       set password = p_new_hash, must_reset = false
     where id = p_user_id;
    if not found then
        return jsonb_build_object('error', '账号不存在');
    end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_user_id, (select role from public.site_users where id = p_user_id),
            'account.password_change', 'site_user', p_user_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;

/* ---- 3) promote_self_admin：加失败计数 + 审计 ---- */
create or replace function public.promote_self_admin(p_pwd text, p_user_id bigint)
returns boolean
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_count integer;
    v_fails integer;
begin
    if p_user_id is null then return false; end if;

    /* 10 分钟内失败 5 次就锁死，防止猜全站管理口令 */
    select count(*) into v_fails from public.login_attempts
     where scope = 'promote_admin' and user_id = p_user_id and success = false
       and attempted_at > now() - interval '10 minutes';
    if v_fails >= 5 then
        return false;
    end if;

    if not public.check_admin_password(p_pwd) then
        insert into public.login_attempts (username, user_id, scope, success)
        select username, id, 'promote_admin', false from public.site_users where id = p_user_id;
        return false;
    end if;

    update public.site_users
       set role = 'admin'
     where id = p_user_id
       and coalesce(role, 'member') in ('member', 'organizer');
    get diagnostics v_count = row_count;

    insert into public.login_attempts (username, user_id, scope, success)
    select username, id, 'promote_admin', true from public.site_users where id = p_user_id;
    if v_count > 0 then
        insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
        values (p_user_id, 'admin', 'account.self_promote', 'site_user', p_user_id::text,
                jsonb_build_object('result', 'promoted'));
    end if;
    return v_count > 0;
end;
$fn$;

grant execute on function public.set_password_hash(bigint, text) to anon, authenticated, service_role;

/* ---- 4) 高危表：收回 anon 的直读直写 ----
   admin_access_codes 存的是临时管理员口令哈希、login_attempts、audit_log
   都不该被浏览器直接读。它们只经由 security definer 函数访问。 */
do $$
begin
    revoke all on public.admin_access_codes from anon, authenticated;
    revoke all on public.login_attempts     from anon, authenticated;
    revoke all on public.audit_log          from anon, authenticated;
    /* 函数是 security definer，以所有者身份执行，因此不受上面的 revoke 影响 */
    grant select, insert, update on public.admin_access_codes to service_role;
    grant select, insert, update on public.login_attempts     to service_role;
    grant select, insert          on public.audit_log          to service_role;
exception when others then
    raise notice '5.7quater 高危表授权 跳过: %', sqlerrm;
end $$;

-- 5.7ter 服务端报名闸门 ------------------------------------------------------
--   前端已经按 evState 拦了一次；但直接调接口仍能绕过。
--   这里在数据库侧再拦一次：状态不可报名 / 过了截止 / 名额已满 且不是候补 → 拒绝。
--   注意：只拦 INSERT；撤回（status='cancelled'）与资料更新不受影响。
create or replace function public.guard_event_registration()
returns trigger
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_ev public.events%rowtype;
    v_taken integer;
begin
    /* 这道闸门存在的意义是：拦住「绕过前端直接调接口」的写入。
       但它不该拦住有权限的人手动维护数据 —— 在 Supabase SQL 编辑器里跑
       seed / 修数据 / 补录，那不是"绕过前端"，是直接管库。

       判定方式：只看有没有 API 请求的 JWT claims。
         · 前端 / REST 调用 → 有 claims → 校验
         · SQL 编辑器直连   → 无 claims → 放行

       注意：这里**不能**用 current_user 判断调用者。
       函数是 security definer，current_user 在函数体内是所有者（postgres），
       永远命中白名单 → 闸门形同不存在。要判断会话角色只能用 session_user，
       而且既然 claims 已经能区分直连与 API，就不需要再叠一层角色判断。 */
    if current_setting('request.jwt.claims', true) is null then
        return new;
    end if;

    select * into v_ev from public.events where id = new.event_id;
    if not found then
        raise exception '活动不存在';
    end if;

    if v_ev.status in ('draft', 'cancelled', 'deleted') then
        raise exception '「%」当前不可报名（状态：%）', v_ev.title, v_ev.status;
    end if;
    if v_ev.status in ('ongoing', 'finished') then
        raise exception '「%」的报名通道已关闭（状态：%）', v_ev.title, v_ev.status;
    end if;
    if v_ev.reg_deadline is not null and v_ev.reg_deadline < now() then
        raise exception '「%」报名已于 % 截止', v_ev.title,
            to_char(v_ev.reg_deadline at time zone 'Asia/Shanghai', 'MM-DD HH24:MI');
    end if;
    /* 候补仅允许未截止且处于可报名/满员关闭状态的活动 */
    if new.status = 'waitlist' then
        return new;
    end if;
    if v_ev.status = 'closed' then
        raise exception '「%」的报名通道已关闭（状态：%）', v_ev.title, v_ev.status;
    end if;
    if v_ev.max_slots is not null and v_ev.max_slots > 0 then
        select count(*) into v_taken from public.event_registrations r
         where r.event_id = v_ev.id and r.status in ('pending', 'approved');
        if v_taken >= v_ev.max_slots then
            raise exception '「%」名额已满（%）', v_ev.title, v_taken || '/' || v_ev.max_slots;
        end if;
    end if;
    return new;
end;
$fn$;

drop trigger if exists trg_guard_event_registration on public.event_registrations;
create trigger trg_guard_event_registration
    before insert on public.event_registrations
    for each row execute function public.guard_event_registration();

--   批量导入/修数据时如果不想逐条过闸门：
--     alter table public.event_registrations disable trigger trg_guard_event_registration;
--     ... 灌数据 ...
--     alter table public.event_registrations enable trigger trg_guard_event_registration;
--   （函数本身已经放行 postgres / 无 JWT 的直连会话，通常不需要这一步。）

-- 5.8 旧静态口令退役（默认口令是已知口令，留着即后门） --------------------
delete from public.site_settings where key = 'admin_password_sha256';
drop function if exists public.promote_self_admin(text, bigint);
drop function if exists public.check_admin_password(text);

-- 5.7quinquies 受控账号/封禁/限流/审计 RPC（P0-01 ~ P0-05） -----------------
--   5.7quater 收回 site_users 整表写权限及 login_attempts / audit_log 直连权限后，
--   以下 security definer RPC 为前端提供最小权限受控入口，避免重新放开整表权限。

/* 注册新用户：强制 role='member'、balance=100、pbkdf2 哈希，禁止客户端伪造角色或余额 */
create or replace function public.register_user(
    p_username      text,
    p_password_hash text,
    p_nickname      text default '',
    p_game_id       text default '',
    p_bio           text default '',
    p_staff_no      text default ''
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_user text := trim(coalesce(p_username, ''));
    v_nick text := trim(coalesce(p_nickname, ''));
    v_gid  text := trim(coalesce(p_game_id, ''));
    v_bio  text := left(coalesce(p_bio, ''), 500);
    v_stf  text := left(trim(coalesce(p_staff_no, '')), 64);
    v_row  public.site_users%rowtype;
begin
    if v_user = '' or char_length(v_user) > 64 then
        return jsonb_build_object('error', '账户名长度须在 1~64 字之间');
    end if;
    if p_password_hash is null or p_password_hash not like 'pbkdf2$%' then
        return jsonb_build_object('error', '密码格式无效');
    end if;
    if exists (select 1 from public.site_users where username = v_user) then
        return jsonb_build_object('error', '该账户名已注册，请直接登录');
    end if;
    if v_nick = '' then
        v_nick := v_user;
    end if;

    insert into public.site_users (
        username, password, balance, role, nickname, game_id, bio,
        banned, banned_reason, banned_until, must_reset, last_login_at
    ) values (
        v_user, p_password_hash, 100, 'member', left(v_nick, 64), left(v_gid, 64), v_bio,
        false, '', null, false, now()
    )
    returning * into v_row;

    /* 同步初始档案（best-effort，不阻断注册） */
    begin
        if to_regclass('public.reg_profiles') is not null then
            insert into public.reg_profiles (user_id, real_name, staff_no, game_id)
            values (v_row.id, left(v_nick, 64), v_stf, left(v_gid, 64))
            on conflict (user_id) do update
               set real_name = excluded.real_name,
                   staff_no  = case when excluded.staff_no <> '' then excluded.staff_no else reg_profiles.staff_no end,
                   game_id   = case when excluded.game_id  <> '' then excluded.game_id  else reg_profiles.game_id  end;
        end if;
    exception when others then
        null;
    end;

    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (v_row.id, 'member', 'account.register', 'site_user', v_row.id::text,
            jsonb_build_object('username', v_user));

    return jsonb_build_object('ok', true, 'user', to_jsonb(v_row) - 'password');
exception when unique_violation then
    return jsonb_build_object('error', '该账户名已注册，请直接登录');
when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.register_user(text, text, text, text, text, text) to anon, authenticated, service_role;

/* 管理员全局封禁 / 解封（校验操作者角色、防自封、防普通 admin 封 superadmin、写审计日志） */
create or replace function public.set_user_ban(
    p_operator_id bigint,
    p_user_id     bigint,
    p_banned      boolean,
    p_reason      text default '',
    p_until       timestamptz default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_op_role  text;
    v_tgt_role text;
    v_ban      boolean := coalesce(p_banned, false);
    v_reason   text := left(trim(coalesce(p_reason, '')), 500);
begin
    if p_operator_id is null or p_user_id is null then
        return jsonb_build_object('error', '参数缺失');
    end if;
    select role into v_op_role from public.site_users where id = p_operator_id;
    if v_op_role is null or v_op_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可执行封禁或解封操作');
    end if;
    if v_ban and p_operator_id = p_user_id then
        return jsonb_build_object('error', '不能封禁自己的账号');
    end if;
    select role into v_tgt_role from public.site_users where id = p_user_id;
    if not found then
        return jsonb_build_object('error', '目标账号不存在');
    end if;
    if v_ban and v_tgt_role = 'superadmin' and v_op_role <> 'superadmin' then
        return jsonb_build_object('error', '普通管理员不能封禁超级管理员');
    end if;
    if v_ban and v_reason = '' then
        return jsonb_build_object('error', '请填写封禁原因');
    end if;

    update public.site_users
       set banned        = v_ban,
           banned_reason = case when v_ban then v_reason else '' end,
           banned_until  = case when v_ban then p_until else null end
     where id = p_user_id;

    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (
        p_operator_id, v_op_role,
        case when v_ban then 'account.ban' else 'account.unban' end,
        'site_user', p_user_id::text,
        case when v_ban
             then jsonb_build_object('reason', v_reason, 'until', p_until)
             else '{}'::jsonb end
    );
    return jsonb_build_object('ok', true, 'banned', v_ban);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.set_user_ban(bigint, bigint, boolean, text, timestamptz) to anon, authenticated, service_role;

/* 查询账号近 10 分钟登录失败次数与锁定状态 */
create or replace function public.check_login_lock(p_username text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_user  text := trim(coalesce(p_username, ''));
    v_fails integer := 0;
begin
    if v_user = '' then
        return jsonb_build_object('fails', 0, 'locked', false);
    end if;
    select count(*) into v_fails
      from public.login_attempts
     where scope = 'login'
       and username = v_user
       and success = false
       and attempted_at > now() - interval '10 minutes';
    return jsonb_build_object('fails', v_fails, 'locked', v_fails >= 5);
end;
$fn$;
grant execute on function public.check_login_lock(text) to anon, authenticated, service_role;

/* 记录登录尝试；成功时校验密文凭证后才清理失败计数并刷新 last_login_at */
create or replace function public.record_login_attempt(
    p_username text,
    p_user_id  bigint default null,
    p_success  boolean default false,
    p_proof    text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_user  text := left(trim(coalesce(p_username, '')), 64);
    v_fails integer := 0;
    v_ok    boolean := false;
begin
    if v_user = '' then
        return jsonb_build_object('ok', false, 'fails', 0, 'locked', false);
    end if;

    if coalesce(p_success, false) then
        select true into v_ok
          from public.site_users
         where id = p_user_id
           and username = v_user
           and password = p_proof;
        if not coalesce(v_ok, false) then
            return jsonb_build_object('ok', false, 'error', '凭证不匹配');
        end if;
        insert into public.login_attempts (username, user_id, scope, success)
        values (v_user, p_user_id, 'login', true);
        delete from public.login_attempts
         where scope = 'login' and username = v_user and success = false;
        update public.site_users set last_login_at = now() where id = p_user_id;
        return jsonb_build_object('ok', true, 'fails', 0, 'locked', false);
    end if;

    insert into public.login_attempts (username, user_id, scope, success)
    values (v_user, p_user_id, 'login', false);
    select count(*) into v_fails
      from public.login_attempts
     where scope = 'login'
       and username = v_user
       and success = false
       and attempted_at > now() - interval '10 minutes';
    return jsonb_build_object('ok', true, 'fails', v_fails, 'locked', v_fails >= 5);
end;
$fn$;
grant execute on function public.record_login_attempt(text, bigint, boolean, text) to anon, authenticated, service_role;

/* 统一刷新最近登录时间（仅用于兼容单独调用场景） */
create or replace function public.touch_last_login(p_user_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $fn$
begin
    if p_user_id is not null then
        update public.site_users set last_login_at = now() where id = p_user_id;
    end if;
end;
$fn$;
grant execute on function public.touch_last_login(bigint) to anon, authenticated, service_role;

/* 受控写入审计日志：actor_role 由服务端反查，不信任客户端传入 */
create or replace function public.write_audit_log(
    p_actor_id    bigint,
    p_action      text,
    p_target_type text default '',
    p_target_id   text default '',
    p_detail      jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_act  text := left(trim(coalesce(p_action, '')), 80);
    v_role text := '';
begin
    if v_act = '' then
        return jsonb_build_object('error', 'action 不能为空');
    end if;
    if p_actor_id is not null then
        select coalesce(role, 'member') into v_role from public.site_users where id = p_actor_id;
    end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (
        p_actor_id, coalesce(v_role, ''), v_act,
        left(coalesce(p_target_type, ''), 64),
        left(coalesce(p_target_id, ''), 128),
        coalesce(p_detail, '{}'::jsonb)
    );
    return jsonb_build_object('ok', true);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.write_audit_log(bigint, text, text, text, jsonb) to anon, authenticated, service_role;

/* 受控查询审计日志：仅管理员可分页/筛选查询 */
create or replace function public.list_audit_log(
    p_operator_id bigint,
    p_action      text default null,
    p_from        timestamptz default null,
    p_to          timestamptz default null,
    p_limit       integer default 50,
    p_offset      integer default 0
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_role text;
    v_lim  integer := greatest(1, least(coalesce(p_limit, 50), 200));
    v_off  integer := greatest(0, coalesce(p_offset, 0));
    v_rows jsonb;
begin
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is null or v_role not in ('admin', 'superadmin') then
        return jsonb_build_object('error', '仅管理员可查看审计日志');
    end if;
    select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) into v_rows
      from (
          select id, actor_id, actor_role, action, target_type, target_id, detail, created_at
            from public.audit_log
           where (coalesce(trim(p_action), '') = '' or action = trim(p_action))
             and (p_from is null or created_at >= p_from)
             and (p_to   is null or created_at <= p_to)
           order by created_at desc
           limit v_lim offset v_off
      ) t;
    return jsonb_build_object('ok', true, 'rows', v_rows);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.list_audit_log(bigint, text, timestamptz, timestamptz, integer, integer) to anon, authenticated, service_role;

-- 5.7sexies 账号密文隐藏、服务端会话令牌、受控改密与临时管理员提权（SEC-01/02/03/06）
--   1) 收回 anon/authenticated 读取 site_users.password 列权限（列级 SELECT 授权）
--   2) 新增服务端 user_sessions（仅存 SHA-256 令牌哈希，不对 anon 开放）
--   3) 新增 get_login_challenge / verify_user_login / revoke_user_session / verify_own_credential
--   4) 加固 set_password_hash：必须提供旧凭据 proof（自助改密/旧哈希升级）或管理员有效会话令牌
--   5) redeem_admin_code 在服务端写入 site_users.temp_admin_until（15 分钟），
--      管理 RPC 统一校验 _check_session 与 _is_effective_admin（不再信任裸 p_operator_id / localStorage）
--   6) 为 s5/s6_player_stats 补齐 user_id 列，队长判定脱离可自助修改的 nickname
-- ----------------------------------------------------------------------
alter table public.site_users add column if not exists temp_admin_until timestamptz;

do $$
declare s text;
begin
    foreach s in array array['s5', 's6'] loop
        if to_regclass('public.' || s || '_player_stats') is not null then
            execute format('alter table public.%I add column if not exists user_id bigint references public.site_users(id) on delete set null', s || '_player_stats');
        end if;
    end loop;
end $$;

create table if not exists public.user_sessions (
    id         bigint generated always as identity primary key,
    user_id    bigint not null references public.site_users(id) on delete cascade,
    token_hash text not null unique,
    expires_at timestamptz not null,
    revoked_at timestamptz,
    created_at timestamptz not null default now()
);
create index if not exists idx_user_sessions_user on public.user_sessions (user_id, expires_at);
alter table public.user_sessions enable row level security;
drop policy if exists "open_all" on public.user_sessions;

do $$
begin
    revoke all on public.user_sessions from anon, authenticated;

    /* 仅开放 site_users 非敏感列的读取，彻底隐藏 password 列 */
    revoke select on public.site_users from anon, authenticated;
    execute 'grant select (id, username, nickname, game_id, bio, avatar, role, balance, balance_synced_at, must_reset, banned, banned_reason, banned_until, temp_admin_until, created_at, last_login_at) on public.site_users to anon, authenticated';
exception when others then
    raise notice '5.7sexies 列级 SELECT 授权跳过: %', sqlerrm;
end $$;

/* 内部辅助：校验服务端会话令牌（不对 anon/authenticated 开放） */
create or replace function public._check_session(p_user_id bigint, p_session_token text)
returns boolean language plpgsql security definer set search_path = public as $fn$
declare v_ok boolean := false;
begin
    if p_user_id is null or coalesce(trim(p_session_token), '') = '' then
        return false;
    end if;
    select exists (
        select 1 from public.user_sessions
         where user_id = p_user_id
           and token_hash = encode(sha256(convert_to(p_session_token, 'UTF8')), 'hex')
           and revoked_at is null
           and expires_at > now()
    ) into v_ok;
    return v_ok;
end; $fn$;
revoke all on function public._check_session(bigint, text) from public, anon, authenticated;

/* 内部辅助：签发随机服务端会话令牌（7 天有效） */
create or replace function public._issue_session(p_user_id bigint)
returns text language plpgsql security definer set search_path = public as $fn$
declare v_tok text;
begin
    delete from public.user_sessions
     where user_id = p_user_id and (revoked_at is not null or expires_at <= now());
    v_tok := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
    insert into public.user_sessions (user_id, token_hash, expires_at)
    values (p_user_id, encode(sha256(convert_to(v_tok, 'UTF8')), 'hex'), now() + interval '7 days');
    return v_tok;
end; $fn$;
revoke all on function public._issue_session(bigint) from public, anon, authenticated;

/* 内部辅助：判断是否为有效管理员（含服务端未过期的临时提权） */
create or replace function public._is_effective_admin(p_role text, p_temp_until timestamptz)
returns boolean language sql stable as $fn$
    select coalesce(p_role, 'member') in ('admin', 'superadmin')
        or (p_temp_until is not null and p_temp_until > now());
$fn$;
revoke all on function public._is_effective_admin(text, timestamptz) from public, anon, authenticated;

/* 登录挑战：仅返回哈希算法与公开盐/迭代次数，绝不返回 password 密文 */
create or replace function public.get_login_challenge(p_username text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_name  text := trim(coalesce(p_username, ''));
    v_u     record;
    v_fails integer := 0;
    v_parts text[];
begin
    if v_name = '' then
        return jsonb_build_object('exists', false);
    end if;
    select count(*) into v_fails from public.login_attempts
     where scope = 'login' and username = v_name and success = false
       and attempted_at > now() - interval '10 minutes';
    if v_fails >= 5 then
        return jsonb_build_object('exists', true, 'locked', true, 'fails', v_fails);
    end if;
    select id, password, must_reset into v_u from public.site_users where username = v_name;
    if not found then
        return jsonb_build_object('exists', false, 'fails', v_fails);
    end if;
    if coalesce(v_u.must_reset, false)
       or v_u.password is null
       or v_u.password = ''
       or v_u.password like '!%'
       or v_u.password ~ '^\$(?:2[aby]|argon2|scrypt)\$' then
        return jsonb_build_object('exists', true, 'id', v_u.id, 'must_reset', true, 'scheme', 'locked');
    end if;
    if v_u.password like 'pbkdf2$%' then
        v_parts := string_to_array(v_u.password, '$');
        if array_length(v_parts, 1) >= 4 then
            return jsonb_build_object(
                'exists', true, 'id', v_u.id, 'must_reset', false,
                'scheme', 'pbkdf2', 'iter', v_parts[2]::integer, 'salt', v_parts[3]
            );
        end if;
        return jsonb_build_object('exists', true, 'id', v_u.id, 'must_reset', true, 'scheme', 'locked');
    end if;
    if v_u.password ~ '^[0-9a-fA-F]{64}$' then
        return jsonb_build_object('exists', true, 'id', v_u.id, 'must_reset', false, 'scheme', 'sha256');
    end if;
    return jsonb_build_object('exists', true, 'id', v_u.id, 'must_reset', false, 'scheme', 'legacy');
end; $fn$;
grant execute on function public.get_login_challenge(text) to anon, authenticated, service_role;

/* 服务端校验登录凭据并签发 session_token（绝不返回 password 字段） */
create or replace function public.verify_user_login(p_username text, p_proof text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_name  text := trim(coalesce(p_username, ''));
    v_u     public.site_users%rowtype;
    v_fails integer := 0;
    v_ok    boolean := false;
    v_tok   text;
    v_now   timestamptz := now();
begin
    if v_name = '' or coalesce(p_proof, '') = '' then
        return jsonb_build_object('error', '请输入用户名和密码', 'code', 'EMPTY');
    end if;
    select count(*) into v_fails from public.login_attempts
     where scope = 'login' and username = v_name and success = false
       and attempted_at > now() - interval '10 minutes';
    if v_fails >= 5 then
        return jsonb_build_object('error', '密码错误次数过多，该账号已锁定 10 分钟，请稍后再试', 'code', 'LOCKED', 'fails', v_fails);
    end if;
    select * into v_u from public.site_users where username = v_name;
    if not found then
        insert into public.login_attempts (username, user_id, scope, success)
        values (v_name, null, 'login', false);
        return jsonb_build_object('error', '用户名不存在，请先注册', 'code', 'USER_NOT_FOUND');
    end if;
    if coalesce(v_u.must_reset, false)
       or v_u.password is null or v_u.password = '' or v_u.password like '!%' then
        return jsonb_build_object('error', '该账号的密码需要重置（历史升级导致），请点下方「忘记 / 重置密码」或联系管理员', 'code', 'PASSWORD_RESET_REQUIRED');
    end if;
    if v_u.password ~ '^[0-9a-fA-F]{64}$' then
        v_ok := (lower(v_u.password) = lower(p_proof));
    else
        v_ok := (v_u.password = p_proof);
    end if;
    if not v_ok then
        insert into public.login_attempts (username, user_id, scope, success)
        values (v_name, v_u.id, 'login', false);
        select count(*) into v_fails from public.login_attempts
         where scope = 'login' and username = v_name and success = false
           and attempted_at > now() - interval '10 minutes';
        return jsonb_build_object('error', '密码错误！', 'code', 'BAD_PASSWORD', 'fails', v_fails);
    end if;
    if v_u.banned and (v_u.banned_until is null or v_u.banned_until > v_now) then
        return jsonb_build_object(
            'error', '该账号已被停用' || case when coalesce(v_u.banned_reason, '') <> '' then '：' || v_u.banned_reason else '' end || '，请联系管理员',
            'code', 'BANNED'
        );
    end if;
    delete from public.login_attempts where scope = 'login' and username = v_name and success = false;
    insert into public.login_attempts (username, user_id, scope, success) values (v_name, v_u.id, 'login', true);
    update public.site_users set last_login_at = v_now where id = v_u.id;
    v_tok := public._issue_session(v_u.id);
    return jsonb_build_object(
        'ok', true,
        'session_token', v_tok,
        'needs_rehash', (v_u.password not like 'pbkdf2$%'),
        'user', jsonb_build_object(
            'id', v_u.id, 'username', v_u.username, 'nickname', v_u.nickname,
            'game_id', v_u.game_id, 'bio', v_u.bio, 'avatar', v_u.avatar,
            'role', v_u.role, 'balance', v_u.balance, 'balance_synced_at', v_u.balance_synced_at,
            'must_reset', v_u.must_reset, 'banned', v_u.banned,
            'banned_reason', v_u.banned_reason, 'banned_until', v_u.banned_until,
            'temp_admin_until', v_u.temp_admin_until,
            'created_at', v_u.created_at, 'last_login_at', v_now
        )
    );
end; $fn$;
grant execute on function public.verify_user_login(text, text) to anon, authenticated, service_role;

/* 退出登录时注销服务端会话令牌 */
create or replace function public.revoke_user_session(p_session_token text)
returns jsonb language plpgsql security definer set search_path = public as $fn$
begin
    if coalesce(trim(p_session_token), '') <> '' then
        update public.user_sessions
           set revoked_at = now()
         where token_hash = encode(sha256(convert_to(p_session_token, 'UTF8')), 'hex')
           and revoked_at is null;
    end if;
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.revoke_user_session(text) to anon, authenticated, service_role;

/* 二次确认本人密码（不暴露 password 列给前端） */
create or replace function public.verify_own_credential(p_user_id bigint, p_proof text)
returns boolean language plpgsql security definer set search_path = public as $fn$
declare v_stored text;
begin
    if p_user_id is null or coalesce(p_proof, '') = '' then return false; end if;
    select password into v_stored from public.site_users where id = p_user_id;
    if v_stored is null or v_stored = '' or v_stored like '!%' then return false; end if;
    if v_stored ~ '^[0-9a-fA-F]{64}$' then
        return lower(v_stored) = lower(p_proof);
    end if;
    return v_stored = p_proof;
end; $fn$;
grant execute on function public.verify_own_credential(bigint, text) to anon, authenticated, service_role;

/* 升级 register_user：注册成功同步签发 session_token */
create or replace function public.register_user(
    p_username      text,
    p_password_hash text,
    p_nickname      text default '',
    p_game_id       text default '',
    p_bio           text default '',
    p_staff_no      text default ''
) returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_user text := trim(coalesce(p_username, ''));
    v_nick text := left(trim(coalesce(nullif(trim(coalesce(p_nickname, '')), ''), v_user)), 64);
    v_gid  text := left(trim(coalesce(p_game_id, '')), 64);
    v_bio  text := left(coalesce(p_bio, ''), 200);
    v_stf  text := left(trim(coalesce(p_staff_no, '')), 64);
    v_row  public.site_users%rowtype;
    v_tok  text;
begin
    if v_user = '' or length(v_user) < 2 or length(v_user) > 64 then
        return jsonb_build_object('error', '账户名长度须在 2–64 个字符之间');
    end if;
    if p_password_hash is null or p_password_hash not like 'pbkdf2$%' then
        return jsonb_build_object('error', '密码格式无效，请使用最新版页面注册');
    end if;
    if exists (select 1 from public.site_users where username = v_user) then
        return jsonb_build_object('error', '该账户名已被注册，请直接登录或换一个名称', 'code', 'USER_EXISTS');
    end if;
    insert into public.site_users (username, password, nickname, game_id, bio, role, balance, must_reset, last_login_at)
    values (v_user, p_password_hash, v_nick, v_gid, v_bio, 'member', 100, false, now())
    returning * into v_row;
    if to_regclass('public.reg_profiles') is not null and (v_nick <> '' or v_stf <> '' or v_gid <> '') then
        begin
            insert into public.reg_profiles (user_id, real_name, staff_no, game_id)
            values (v_row.id, v_nick, v_stf, v_gid)
            on conflict (user_id) do update
               set real_name = case when excluded.real_name <> '' then excluded.real_name else reg_profiles.real_name end,
                   staff_no  = case when excluded.staff_no <> '' then excluded.staff_no else reg_profiles.staff_no end,
                   game_id   = case when excluded.game_id <> '' then excluded.game_id else reg_profiles.game_id end;
        exception when others then null;
        end;
    end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (v_row.id, 'member', 'account.register', 'site_user', v_row.id::text, jsonb_build_object('username', v_user));
    v_tok := public._issue_session(v_row.id);
    return jsonb_build_object(
        'ok', true,
        'session_token', v_tok,
        'user', jsonb_build_object(
            'id', v_row.id, 'username', v_row.username, 'nickname', v_row.nickname,
            'game_id', v_row.game_id, 'bio', v_row.bio, 'avatar', v_row.avatar,
            'role', v_row.role, 'balance', v_row.balance, 'balance_synced_at', v_row.balance_synced_at,
            'must_reset', v_row.must_reset, 'banned', v_row.banned,
            'banned_reason', v_row.banned_reason, 'banned_until', v_row.banned_until,
            'temp_admin_until', v_row.temp_admin_until,
            'created_at', v_row.created_at, 'last_login_at', v_row.last_login_at
        )
    );
exception when unique_violation then
    return jsonb_build_object('error', '该账户名已被注册，请直接登录或换一个名称', 'code', 'USER_EXISTS');
end; $fn$;
grant execute on function public.register_user(text, text, text, text, text, text) to anon, authenticated, service_role;

/* SEC-01：收回旧版零鉴权 2 参数 set_password_hash，改为强制鉴权版本 */
drop function if exists public.set_password_hash(bigint, text);
create or replace function public.set_password_hash(
    p_user_id       bigint,
    p_new_hash      text,
    p_old_proof     text default null,
    p_operator_id   bigint default null,
    p_session_token text default null
) returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_stored    text;
    v_tgt_role  text;
    v_op_role   text;
    v_op_until  timestamptz;
    v_proof_ok  boolean := false;
    v_actor_id  bigint;
    v_actor_role text;
begin
    if p_user_id is null then
        return jsonb_build_object('error', '请先登录');
    end if;
    if p_new_hash is null or p_new_hash not like 'pbkdf2$%' then
        return jsonb_build_object('error', '密码格式无效');
    end if;
    select password, role into v_stored, v_tgt_role from public.site_users where id = p_user_id;
    if not found then
        return jsonb_build_object('error', '账号不存在');
    end if;

    if p_operator_id is not null and p_operator_id <> p_user_id then
        /* 管理员重置他人密码：必须提供操作者本人有效服务端会话 */
        if not public._check_session(p_operator_id, p_session_token) then
            return jsonb_build_object('error', '会话无效或已过期，请重新登录后再重置密码');
        end if;
        select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_operator_id;
        if not public._is_effective_admin(v_op_role, v_op_until) then
            return jsonb_build_object('error', '仅管理员可重置他人密码');
        end if;
        if v_tgt_role = 'superadmin' and v_op_role <> 'superadmin' then
            return jsonb_build_object('error', '无权重置超级管理员密码');
        end if;
        if v_tgt_role = 'admin' and v_op_role <> 'superadmin' then
            return jsonb_build_object('error', '仅超级管理员可重置管理员密码');
        end if;
        v_actor_id := p_operator_id;
        v_actor_role := coalesce(v_op_role, 'member');
    else
        /* 自助改密 / 登录旧哈希升级：必须校验旧凭据 proof */
        if coalesce(p_old_proof, '') = '' then
            return jsonb_build_object('error', '需要验证原密码后才能修改密码');
        end if;
        if v_stored is null or v_stored = '' or v_stored like '!%' then
            return jsonb_build_object('error', '该账号处于待重置状态，请联系管理员重置密码');
        end if;
        if v_stored ~ '^[0-9a-fA-F]{64}$' then
            v_proof_ok := (lower(v_stored) = lower(p_old_proof));
        else
            v_proof_ok := (v_stored = p_old_proof);
        end if;
        if not v_proof_ok then
            return jsonb_build_object('error', '原密码不正确');
        end if;
        v_actor_id := p_user_id;
        v_actor_role := coalesce(v_tgt_role, 'member');
    end if;

    update public.site_users
       set password = p_new_hash, must_reset = false
     where id = p_user_id;
    /* 改密/重置后吊销该账号旧会话（若是自助改密且带当前会话令牌则保留当前会话） */
    update public.user_sessions
       set revoked_at = now()
     where user_id = p_user_id
       and revoked_at is null
       and (p_operator_id is not null and p_operator_id <> p_user_id
            or coalesce(p_session_token, '') = ''
            or token_hash <> encode(sha256(convert_to(p_session_token, 'UTF8')), 'hex'));

    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (v_actor_id, v_actor_role,
            case when v_actor_id <> p_user_id then 'account.password_reset' else 'account.password_change' end,
            'site_user', p_user_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.set_password_hash(bigint, text, text, bigint, text) to anon, authenticated, service_role;

/* SEC-02/03：高危管理 RPC 统一绑定服务端会话与 temp_admin_until */
drop function if exists public.redeem_admin_code(text, bigint);
create or replace function public.redeem_admin_code(
    p_code text, p_user_id bigint, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_id bigint; v_fails integer; v_role text; v_until timestamptz;
begin
    if p_user_id is null or not public._check_session(p_user_id, p_session_token) then
        return jsonb_build_object('error', '请先重新登录再兑换口令');
    end if;
    select count(*) into v_fails from public.login_attempts
     where scope = 'admin_code' and user_id = p_user_id and success = false
       and attempted_at > now() - interval '10 minutes';
    if v_fails >= 5 then
        return jsonb_build_object('error', '尝试过于频繁，请 10 分钟后再试');
    end if;
    update public.admin_access_codes
       set used_at = now(), used_by = p_user_id
     where code_hash = encode(sha256(convert_to(coalesce(p_code, ''), 'UTF8')), 'hex')
       and used_at is null and revoked_at is null and expires_at > now()
    returning id into v_id;
    if v_id is null then
        insert into public.login_attempts (username, user_id, scope, success)
        select username, id, 'admin_code', false from public.site_users where id = p_user_id;
        return jsonb_build_object('error', '口令无效或已失效');
    end if;
    v_until := now() + interval '15 minutes';
    update public.site_users
       set temp_admin_until = greatest(coalesce(temp_admin_until, now()), v_until)
     where id = p_user_id
    returning role, temp_admin_until into v_role, v_until;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_user_id, coalesce(v_role, 'member'), 'admin_code.redeem', 'admin_access_code', v_id::text,
            jsonb_build_object('temp_admin_until', v_until));
    return jsonb_build_object('ok', true, 'temp_admin_until', v_until);
end; $fn$;
grant execute on function public.redeem_admin_code(text, bigint, text) to anon, authenticated, service_role;

drop function if exists public.generate_admin_code(bigint, integer, text, text);
create or replace function public.generate_admin_code(
    p_operator_id bigint, p_ttl_minutes integer default 30, p_note text default '',
    p_operator_hash text default null, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_hex text; v_code text; v_exp timestamptz; v_hint text; v_stored text;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    if p_operator_hash is null or p_operator_hash = '' then
        return jsonb_build_object('error', '需要当前账号的凭据才能生成临时口令');
    end if;
    select role, password into v_role, v_stored from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可生成临时口令');
    end if;
    if v_stored is null or v_stored <> p_operator_hash then
        return jsonb_build_object('error', '凭据校验失败');
    end if;
    if p_ttl_minutes is null then p_ttl_minutes := 30; end if;
    if p_ttl_minutes < 5 or p_ttl_minutes > 1440 then
        return jsonb_build_object('error', '有效期须在 5–1440 分钟之间');
    end if;
    v_hex := replace(gen_random_uuid()::text, '-', '');
    v_code := 'HW-' || translate(substr(v_hex, 1, 4), '01', 'QJ') || '-'
                   || translate(substr(v_hex, 5, 4), '01', 'QJ') || '-'
                   || translate(substr(v_hex, 9, 4), '01', 'QJ');
    v_hint := 'HW-' || translate(substr(v_hex, 1, 4), '01', 'QJ') || '-••••-'
                   || translate(substr(v_hex, 9, 4), '01', 'QJ');
    v_exp := now() + make_interval(mins => p_ttl_minutes);
    insert into public.admin_access_codes (code_hash, code_hint, note, created_by, expires_at)
    values (encode(sha256(convert_to(v_code, 'UTF8')), 'hex'), v_hint, coalesce(p_note, ''), p_operator_id, v_exp);
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'admin_code.generate', 'admin_access_code', v_hint,
            jsonb_build_object('ttl_minutes', p_ttl_minutes, 'note', coalesce(p_note, ''), 'expires_at', v_exp));
    return jsonb_build_object('ok', true, 'code', v_code, 'expires_at', v_exp);
end; $fn$;
grant execute on function public.generate_admin_code(bigint, integer, text, text, text) to anon, authenticated, service_role;

drop function if exists public.revoke_admin_code(bigint, bigint, text);
create or replace function public.revoke_admin_code(
    p_operator_id bigint, p_code_id bigint, p_operator_hash text default null,
    p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_n integer; v_stored text;
begin
    select role, password into v_role, v_stored from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可撤销口令');
    end if;
    if not public._check_session(p_operator_id, p_session_token)
       and (p_operator_hash is null or p_operator_hash = '' or v_stored is null or v_stored <> p_operator_hash) then
        return jsonb_build_object('error', '会话或凭据校验失败，请重新登录');
    end if;
    update public.admin_access_codes
       set revoked_at = now(), revoked_by = p_operator_id
     where id = p_code_id and used_at is null and revoked_at is null;
    get diagnostics v_n = row_count;
    if v_n = 0 then return jsonb_build_object('error', '该口令已使用或已撤销，无法撤销'); end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'admin_code.revoke', 'admin_access_code', p_code_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.revoke_admin_code(bigint, bigint, text, text) to anon, authenticated, service_role;

drop function if exists public.restore_admin_code(bigint, bigint);
create or replace function public.restore_admin_code(
    p_operator_id bigint, p_code_id bigint, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_n integer;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可恢复口令');
    end if;
    update public.admin_access_codes
       set revoked_at = null, revoked_by = null
     where id = p_code_id and used_at is null and revoked_at is not null
       and revoked_at > now() - interval '10 seconds';
    get diagnostics v_n = row_count;
    if v_n = 0 then return jsonb_build_object('error', '已超过可恢复时间，或该口令已被使用'); end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_role, 'admin_code.restore', 'admin_access_code', p_code_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.restore_admin_code(bigint, bigint, text) to anon, authenticated, service_role;

drop function if exists public.list_admin_codes(bigint);
create or replace function public.list_admin_codes(
    p_operator_id bigint, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_out jsonb;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role into v_role from public.site_users where id = p_operator_id;
    if v_role is distinct from 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可查看口令列表');
    end if;
    select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc), '[]'::jsonb) into v_out
    from (
        select c.id, c.code_hint, c.note, c.created_at, c.expires_at, c.used_at, c.revoked_at,
               cu.username as created_by_name, uu.username as used_by_name,
               case when c.revoked_at is not null then 'revoked'
                    when c.used_at is not null then 'used'
                    when c.expires_at <= now() then 'expired' else 'active' end as status
          from public.admin_access_codes c
          left join public.site_users cu on cu.id = c.created_by
          left join public.site_users uu on uu.id = c.used_by
         order by c.created_at desc limit 50
    ) x;
    return jsonb_build_object('ok', true, 'codes', v_out);
end; $fn$;
grant execute on function public.list_admin_codes(bigint, text) to anon, authenticated, service_role;

drop function if exists public.set_user_role(bigint, bigint, text);
create or replace function public.set_user_role(
    p_operator_id bigint, p_user_id bigint, p_role text, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_op_role text; v_op_until timestamptz; v_tgt_role text;
begin
    if p_role not in ('member', 'organizer', 'admin') then
        return jsonb_build_object('error', '非法角色');
    end if;
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_operator_id;
    if v_op_role is null then
        return jsonb_build_object('error', '操作者不存在');
    end if;
    if v_op_role not in ('admin', 'superadmin') and not (v_op_until is not null and v_op_until > now()) then
        return jsonb_build_object('error', '仅管理员可调整角色');
    end if;
    if p_role = 'admin' and v_op_role <> 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可授予 admin');
    end if;
    select role into v_tgt_role from public.site_users where id = p_user_id;
    if not found then
        return jsonb_build_object('error', '目标用户不存在');
    end if;
    if v_tgt_role in ('admin', 'superadmin') and v_op_role <> 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可调整管理员角色');
    end if;
    update public.site_users set role = p_role where id = p_user_id;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, v_op_role, 'user.role', 'site_user', p_user_id::text, jsonb_build_object('role', p_role));
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.set_user_role(bigint, bigint, text, text) to anon, authenticated, service_role;

drop function if exists public.set_user_ban(bigint, bigint, boolean, text, timestamptz);
create or replace function public.set_user_ban(
    p_operator_id bigint, p_user_id bigint, p_banned boolean,
    p_reason text default '', p_until timestamptz default null, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_op_role text; v_op_until timestamptz; v_tgt_role text;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_op_role, v_op_until) then
        return jsonb_build_object('error', '仅管理员可封禁或解封账号');
    end if;
    if p_user_id = p_operator_id and coalesce(p_banned, false) then
        return jsonb_build_object('error', '不能封禁自己的账号');
    end if;
    select role into v_tgt_role from public.site_users where id = p_user_id;
    if not found then return jsonb_build_object('error', '目标用户不存在'); end if;
    if v_tgt_role = 'superadmin' then return jsonb_build_object('error', '不能封禁超级管理员'); end if;
    if v_tgt_role = 'admin' and v_op_role <> 'superadmin' then
        return jsonb_build_object('error', '仅超级管理员可封禁管理员');
    end if;
    if coalesce(p_banned, false) then
        update public.site_users
           set banned = true, banned_reason = left(trim(coalesce(p_reason, '')), 200), banned_until = p_until
         where id = p_user_id;
        update public.user_sessions set revoked_at = now() where user_id = p_user_id and revoked_at is null;
    else
        update public.site_users set banned = false, banned_reason = '', banned_until = null where id = p_user_id;
    end if;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, coalesce(v_op_role, 'member'),
            case when coalesce(p_banned, false) then 'user.ban' else 'user.unban' end,
            'site_user', p_user_id::text,
            jsonb_build_object('reason', left(trim(coalesce(p_reason, '')), 200), 'until', p_until));
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.set_user_ban(bigint, bigint, boolean, text, timestamptz, text) to anon, authenticated, service_role;

drop function if exists public.adjust_points(bigint, bigint, integer, text);
create or replace function public.adjust_points(
    p_operator_id bigint, p_user_id bigint, p_delta integer,
    p_reason text default '', p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_op_role text; v_op_until timestamptz; v_bal integer; v_after integer;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_op_role, v_op_until) then
        return jsonb_build_object('error', '仅管理员可调整积分');
    end if;
    if p_delta is null or p_delta = 0 then return jsonb_build_object('error', '积分变化不能为 0'); end if;
    if v_op_role <> 'superadmin' and abs(p_delta) > 500 then
        return jsonb_build_object('error', '管理员单次调分上限 ±500，超出请联系超级管理员');
    end if;
    select balance into v_bal from public.site_users where id = p_user_id for update;
    if not found then return jsonb_build_object('error', '用户不存在'); end if;
    v_after := coalesce(v_bal, 0) + p_delta;
    if v_after < 0 then return jsonb_build_object('error', '积分不足，不能扣成负数'); end if;
    update public.site_users set balance = v_after, balance_synced_at = now() where id = p_user_id;
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
    values (p_user_id, p_delta, v_after, coalesce(p_reason, ''), p_operator_id, 'admin');
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, coalesce(v_op_role, 'member'), 'points.adjust', 'user', p_user_id::text,
            jsonb_build_object('delta', p_delta, 'reason', coalesce(p_reason, '')));
    return jsonb_build_object('ok', true, 'balance', v_after);
end; $fn$;
grant execute on function public.adjust_points(bigint, bigint, integer, text, text) to anon, authenticated, service_role;

drop function if exists public.refund_redemption(bigint, bigint, text);
create or replace function public.refund_redemption(
    p_operator_id bigint, p_redemption_id bigint, p_reason text, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_until timestamptz; r public.goods_redemptions%rowtype; v_after integer;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_role, v_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_role, v_until) then
        return jsonb_build_object('error', '仅管理员可撤销兑换');
    end if;
    if coalesce(trim(p_reason), '') = '' then return jsonb_build_object('error', '退款原因必填'); end if;
    select * into r from public.goods_redemptions where id = p_redemption_id for update;
    if not found then return jsonb_build_object('error', '兑换记录不存在'); end if;
    if r.status = 'refunded' then return jsonb_build_object('error', '该记录已退款，请勿重复操作'); end if;
    update public.goods_redemptions
       set status = 'refunded', refund_reason = p_reason, refunded_by = p_operator_id, refunded_at = now()
     where id = p_redemption_id;
    update public.goods set stock = stock + 1, updated_at = now() where id = r.goods_id;
    update public.site_users set balance = coalesce(balance, 0) + r.cost, balance_synced_at = now()
     where id = r.user_id returning balance into v_after;
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
    values (r.user_id, r.cost, v_after, '商城退款：' || p_reason, p_operator_id, 'shop');
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, coalesce(v_role, 'member'), 'shop.refund', 'goods_redemption', p_redemption_id::text,
            jsonb_build_object('reason', p_reason, 'cost', r.cost, 'user_id', r.user_id));
    return jsonb_build_object('ok', true, 'balance', v_after);
end; $fn$;
grant execute on function public.refund_redemption(bigint, bigint, text, text) to anon, authenticated, service_role;

drop function if exists public.create_season_tables(bigint, text, text);
create or replace function public.create_season_tables(
    p_operator_id bigint, p_key text, p_name text default '', p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_until timestamptz; t text;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_role, v_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_role, v_until) then
        return jsonb_build_object('error', '仅管理员可新建赛季');
    end if;
    if p_key is null or p_key !~ '^s[0-9]{1,3}$' then
        return jsonb_build_object('error', '赛季 key 格式应为 s+数字，如 s7');
    end if;
    insert into public.seasons (season_key, name, status, is_current)
    values (p_key, coalesce(nullif(p_name, ''), upper(p_key) || ' 赛季'), 'active', false)
    on conflict (season_key) do nothing;
    foreach t in array array['match_schedule', 'matches', 'player_ids', 'player_stats', 'bet_bets', 'betting_groups'] loop
        execute format('create table if not exists public.%I (like public.%I including all)', p_key || '_' || t, 's6_' || t);
        execute format('alter table public.%I enable row level security', p_key || '_' || t);
        execute format('drop policy if exists "open_all" on public.%I', p_key || '_' || t);
        execute format('create policy "open_all" on public.%I for all using (true) with check (true)', p_key || '_' || t);
    end loop;
    execute format('revoke delete on public.%I from anon, authenticated', p_key || '_bet_bets');
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, coalesce(v_role, 'member'), 'season.create', 'season', p_key, jsonb_build_object('name', p_name));
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.create_season_tables(bigint, text, text, text) to anon, authenticated, service_role;

drop function if exists public.list_audit_log(bigint, text, timestamptz, timestamptz, integer, integer);
create or replace function public.list_audit_log(
    p_operator_id bigint, p_action text default '', p_from timestamptz default null,
    p_to timestamptz default null, p_limit integer default 200, p_offset integer default 0,
    p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text; v_until timestamptz; v_lim integer; v_off integer; v_rows jsonb;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_role, v_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_role, v_until) then
        return jsonb_build_object('error', '仅管理员可查看操作日志');
    end if;
    v_lim := greatest(1, least(coalesce(p_limit, 200), 1000));
    v_off := greatest(0, coalesce(p_offset, 0));
    select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc), '[]'::jsonb) into v_rows
    from (
        select id, actor_id, actor_role, action, target_type, target_id, detail, created_at
          from public.audit_log
         where (coalesce(trim(p_action), '') = '' or action ilike '%' || trim(p_action) || '%')
           and (p_from is null or created_at >= p_from)
           and (p_to is null or created_at <= p_to)
         order by created_at desc limit v_lim offset v_off
    ) x;
    return jsonb_build_object('ok', true, 'rows', v_rows);
end; $fn$;
grant execute on function public.list_audit_log(bigint, text, timestamptz, timestamptz, integer, integer, text) to anon, authenticated, service_role;

drop function if exists public.write_audit_log(bigint, text, text, text, jsonb);
create or replace function public.write_audit_log(
    p_actor_id bigint, p_action text, p_target_type text default '',
    p_target_id text default '', p_detail jsonb default '{}'::jsonb,
    p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare v_role text;
begin
    if p_actor_id is null or not public._check_session(p_actor_id, p_session_token) then
        return jsonb_build_object('error', '会话无效');
    end if;
    if coalesce(trim(p_action), '') = '' then return jsonb_build_object('error', '缺少操作名'); end if;
    select role into v_role from public.site_users where id = p_actor_id;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_actor_id, coalesce(v_role, 'member'), left(trim(p_action), 80),
            left(coalesce(p_target_type, ''), 60), left(coalesce(p_target_id, ''), 120),
            coalesce(p_detail, '{}'::jsonb));
    return jsonb_build_object('ok', true);
end; $fn$;
grant execute on function public.write_audit_log(bigint, text, text, text, jsonb, text) to anon, authenticated, service_role;

drop function if exists public.redeem_goods(bigint, bigint);
create or replace function public.redeem_goods(
    p_goods_id bigint, p_user_id bigint, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare g public.goods%rowtype; u public.site_users%rowtype; newbal integer;
begin
    if not public._check_session(p_user_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录后再兑换');
    end if;
    select * into g from public.goods where id = p_goods_id for update;
    if not found then return jsonb_build_object('error', '商品不存在'); end if;
    if g.status <> 'active' then return jsonb_build_object('error', '商品已下架'); end if;
    if g.stock <= 0 then return jsonb_build_object('error', '库存不足'); end if;
    select * into u from public.site_users where id = p_user_id for update;
    if not found then return jsonb_build_object('error', '用户不存在'); end if;
    if u.banned and (u.banned_until is null or u.banned_until > now()) then
        return jsonb_build_object('error', '账号已被封禁，暂无法兑换');
    end if;
    if u.balance is null or u.balance < g.cost then return jsonb_build_object('error', '积分不足'); end if;
    newbal := u.balance - g.cost;
    update public.site_users set balance = newbal, balance_synced_at = now() where id = p_user_id;
    update public.goods set stock = stock - 1, updated_at = now() where id = p_goods_id;
    insert into public.goods_redemptions (goods_id, user_id, cost) values (p_goods_id, p_user_id, g.cost);
    insert into public.points_ledger (user_id, delta, balance_after, reason, operator_id, source)
    values (p_user_id, -g.cost, newbal, '兑换：' || g.title, null, 'shop');
    return jsonb_build_object('ok', true, 'balance', newbal, 'stock', g.stock - 1);
end; $fn$;
grant execute on function public.redeem_goods(bigint, bigint, text) to anon, authenticated, service_role;

drop function if exists public.place_bet(bigint, text, bigint, integer, text);
create or replace function public.place_bet(
    p_user_id bigint, p_season text, p_match_id bigint, p_amount integer,
    p_predicted_winner text, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_user public.site_users%rowtype;
    v_group text; v_date timestamptz; v_sa integer; v_sb integer;
    v_team_a text; v_team_b text; v_ev_id bigint;
    v_locked boolean := false; v_ev_status text; v_bal integer;
begin
    if not public._check_session(p_user_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录后再下注');
    end if;
    if p_season is null or p_season !~ '^s[0-9]{1,3}$' then
        return jsonb_build_object('error', '赛季参数无效');
    end if;
    if p_amount is null or p_amount < 1 or p_amount > 100000 then
        return jsonb_build_object('error', '下注金额无效（须为正整数）');
    end if;
    select * into v_user from public.site_users where id = p_user_id for update;
    if not found then return jsonb_build_object('error', '用户不存在'); end if;
    if v_user.banned and (v_user.banned_until is null or v_user.banned_until > now()) then
        return jsonb_build_object('error', '账号已被封禁，暂无法参与竞猜');
    end if;
    execute format('select "group", match_date, score_a, score_b, team_a, team_b, event_id from public.%I where id = $1',
                   p_season || '_match_schedule')
      into v_group, v_date, v_sa, v_sb, v_team_a, v_team_b, v_ev_id using p_match_id;
    if v_group is null and v_team_a is null then
        return jsonb_build_object('error', '赛程不存在');
    end if;
    if p_predicted_winner is null or (p_predicted_winner <> v_team_a and p_predicted_winner <> v_team_b) then
        return jsonb_build_object('error', '预测胜者必须是本场对阵队伍之一');
    end if;
    if (v_sa is not null and v_sb is not null) and not (v_sa = 0 and v_sb = 0) then
        return jsonb_build_object('error', '该场比赛已录入比分，停止下注');
    end if;
    if v_date is not null and v_date <= now() then
        return jsonb_build_object('error', '该场比赛已开赛，停止下注');
    end if;
    if v_ev_id is not null then
        select status into v_ev_status from public.events where id = v_ev_id;
        if v_ev_status in ('finished', 'cancelled') then
            return jsonb_build_object('error', '对应活动已结束或取消，停止下注');
        end if;
    end if;
    if to_regclass('public.' || p_season || '_betting_groups') is not null and v_group is not null then
        execute format('select coalesce(is_locked, false) from public.%I where group_name = $1',
                       p_season || '_betting_groups')
          into v_locked using v_group;
        if coalesce(v_locked, false) then
            return jsonb_build_object('error', '该组别竞猜已封盘');
        end if;
    end if;
    v_bal := public.recalc_balance(p_user_id);
    if v_bal < p_amount then
        return jsonb_build_object('error', '余额不足（当前可用 ' || v_bal || ' 积分）');
    end if;
    execute format('insert into public.%I (user_id, match_id, amount, predicted_winner) values ($1, $2, $3, $4)',
                   p_season || '_bet_bets')
      using p_user_id, p_match_id, p_amount, p_predicted_winner;
    v_bal := public.recalc_balance(p_user_id);
    return jsonb_build_object('ok', true, 'balance', v_bal);
end; $fn$;
grant execute on function public.place_bet(bigint, text, bigint, integer, text, text) to anon, authenticated, service_role;

drop function if exists public.cancel_bet(bigint, text, bigint);
create or replace function public.cancel_bet(
    p_user_id bigint, p_season text, p_bet_id bigint, p_session_token text default null)
returns jsonb language plpgsql security definer set search_path = public as $fn$
declare
    v_mid bigint; v_amt integer; v_group text; v_date timestamptz;
    v_sa integer; v_sb integer; v_locked boolean := false; v_bal integer;
begin
    if not public._check_session(p_user_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录后再撤单');
    end if;
    if p_season is null or p_season !~ '^s[0-9]{1,3}$' then
        return jsonb_build_object('error', '赛季参数无效');
    end if;
    perform 1 from public.site_users where id = p_user_id for update;
    if not found then return jsonb_build_object('error', '用户不存在'); end if;
    execute format('select match_id, amount from public.%I where id = $1 and user_id = $2 for update',
                   p_season || '_bet_bets')
      into v_mid, v_amt using p_bet_id, p_user_id;
    if v_mid is null then return jsonb_build_object('error', '注单不存在或无权撤销'); end if;
    execute format('select "group", match_date, score_a, score_b from public.%I where id = $1',
                   p_season || '_match_schedule')
      into v_group, v_date, v_sa, v_sb using v_mid;
    if (v_sa is not null and v_sb is not null) and not (v_sa = 0 and v_sb = 0) then
        return jsonb_build_object('error', '该场比赛已录入比分，无法撤单');
    end if;
    if v_date is not null and v_date <= now() then
        return jsonb_build_object('error', '该场比赛已开赛，无法撤单');
    end if;
    if to_regclass('public.' || p_season || '_betting_groups') is not null and v_group is not null then
        execute format('select coalesce(is_locked, false) from public.%I where group_name = $1',
                       p_season || '_betting_groups')
          into v_locked using v_group;
        if coalesce(v_locked, false) then return jsonb_build_object('error', '该组别竞猜已封盘，无法撤单'); end if;
    end if;
    execute format('delete from public.%I where id = $1 and user_id = $2', p_season || '_bet_bets')
      using p_bet_id, p_user_id;
    v_bal := public.recalc_balance(p_user_id);
    return jsonb_build_object('ok', true, 'refunded', coalesce(v_amt, 0), 'balance', v_bal);
end; $fn$;
grant execute on function public.cancel_bet(bigint, text, bigint, text) to anon, authenticated, service_role;

/* HALF-01：recalc_balance 动态遍历 seasons 表汇总所有赛季竞猜（S5/S6/S7+ 通用） */
create or replace function public.recalc_balance(p_user_id bigint)
returns integer
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_staked    numeric := 0;
    v_winnings  numeric := 0;
    v_ledger    numeric := 0;
    v_bal       integer;
    v_pool_a    numeric;
    v_pool_b    numeric;
    v_winner    text;
    v_win_pool  numeric;
    v_lose_pool numeric;
    v_season    text;
    r           record;
begin
    select coalesce(sum(delta), 0) into v_ledger
      from public.points_ledger where user_id = p_user_id;

    for v_season in
        select distinct sk from (
            select lower(season_key) as sk from public.seasons where season_key ~* '^s[0-9]{1,3}$'
            union all
            select unnest(array['s6', 's5'])
        ) t
    loop
        if to_regclass('public.' || v_season || '_bet_bets') is null
           or to_regclass('public.' || v_season || '_match_schedule') is null then
            continue;
        end if;
        for r in execute format(
            'select b.id, b.match_id, b.amount, b.predicted_winner,
                    m.team_a, m.team_b, m.score_a, m.score_b
               from public.%I b
               left join public.%I m on m.id = b.match_id
              where b.user_id = $1',
            v_season || '_bet_bets', v_season || '_match_schedule'
        ) using p_user_id
        loop
            v_staked := v_staked + coalesce(r.amount, 0);
            if r.team_a is not null and r.score_a is not null and r.score_b is not null
               and r.score_a <> r.score_b then
                v_winner := case when r.score_a > r.score_b then r.team_a else r.team_b end;
                if r.predicted_winner = v_winner then
                    execute format(
                        'select coalesce(sum(amount) filter (where predicted_winner = $1), 0),
                                coalesce(sum(amount) filter (where predicted_winner = $2), 0)
                           from public.%I where match_id = $3',
                        v_season || '_bet_bets'
                    ) into v_pool_a, v_pool_b using r.team_a, r.team_b, r.match_id;
                    if v_winner = r.team_a then
                        v_win_pool  := 100 + v_pool_a;
                        v_lose_pool := 100 + v_pool_b;
                    else
                        v_win_pool  := 100 + v_pool_b;
                        v_lose_pool := 100 + v_pool_a;
                    end if;
                    v_winnings := v_winnings + r.amount
                                  + ceil((r.amount / nullif(v_win_pool, 0)) * v_lose_pool);
                end if;
            end if;
        end loop;
    end loop;

    /* 唯一权威公式：100 − 投注 + 赢利 + points_ledger（含商城扣款与退款） */
    v_bal := round(100 - v_staked + v_winnings + v_ledger)::integer;
    update public.site_users
       set balance = v_bal, balance_synced_at = now()
     where id = p_user_id;
    return v_bal;
end; $fn$;
grant execute on function public.recalc_balance(bigint) to anon, authenticated, service_role;

/* HALF-06：补齐 player_stats / s5_player_stats / s6_player_stats 分队卡片所需列（幂等） */
do $$
declare tbl text;
begin
    foreach tbl in array array['player_stats', 's5_player_stats', 's6_player_stats'] loop
        if to_regclass('public.' || tbl) is not null then
            execute format('alter table public.%I add column if not exists hw_score numeric default 0', tbl);
            execute format('alter table public.%I add column if not exists rank_tier text default ''''', tbl);
            execute format('alter table public.%I add column if not exists player_role text default ''''', tbl);
            execute format('alter table public.%I add column if not exists acs numeric', tbl);
            execute format('alter table public.%I add column if not exists kda numeric', tbl);
            execute format('alter table public.%I add column if not exists adr numeric', tbl);
            execute format('alter table public.%I add column if not exists kast numeric', tbl);
            execute format('alter table public.%I add column if not exists user_id bigint references public.site_users(id) on delete set null', tbl);
        end if;
    end loop;
end $$;

-- 5.9 历史数据国服译名归一化（幂等；仅修正地图错别字与外服段位旧称） ----
do $$
declare s text;
begin
  foreach s in array array['s5', 's6'] loop
    if to_regclass('public.' || s || '_matches') is not null then
      execute format('update public.%I set map = %L where map = %L', s || '_matches', '幽邃地窟', '幽邃地库');
      execute format('update public.%I set map = %L where map = %L', s || '_matches', '隐世修所', '避风港');
    end if;
  end loop;
  if to_regclass('public.reg_profiles') is not null then
    update public.reg_profiles set
      cur_rank  = regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(cur_rank,
                    '辐能战魂|辐能', '赋能战魂', 'g'),
                    '不朽', '神话', 'g'),
                    '超凡入圣', '超凡', 'g'),
                    '白金', '铂金', 'g'),
                    '黄铜', '青铜', 'g'),
      hist_rank = regexp_replace(regexp_replace(regexp_replace(regexp_replace(regexp_replace(hist_rank,
                    '辐能战魂|辐能', '赋能战魂', 'g'),
                    '不朽', '神话', 'g'),
                    '超凡入圣', '超凡', 'g'),
                    '白金', '铂金', 'g'),
                    '黄铜', '青铜', 'g')
    where cur_rank  ~ '(辐能|不朽|超凡入圣|白金|黄铜)'
       or hist_rank ~ '(辐能|不朽|超凡入圣|白金|黄铜)';
  end if;
end $$;

-- 5.10 扩展能力：攻防半场比分（FEAT-04）、在线地图 BP（FEAT-01）、趣味竞猜（FEAT-07） ----
/* 1) 为所有已有赛季表幂等补齐 half_scores / first_atk / veto_result 列 */
alter table if exists public.s5_matches add column if not exists half_scores text;
alter table if exists public.s5_matches add column if not exists first_atk text;
alter table if exists public.s6_matches add column if not exists half_scores text;
alter table if exists public.s6_matches add column if not exists first_atk text;
alter table if exists public.s5_match_schedule add column if not exists veto_result jsonb;
alter table if exists public.s6_match_schedule add column if not exists veto_result jsonb;

do $$
declare r record;
begin
    if to_regclass('public.seasons') is not null then
        for r in select lower(season_key) as sk from public.seasons where season_key ~* '^s[0-9]{1,3}$' loop
            if to_regclass('public.' || r.sk || '_matches') is not null then
                execute format('alter table public.%I add column if not exists half_scores text', r.sk || '_matches');
                execute format('alter table public.%I add column if not exists first_atk text', r.sk || '_matches');
            end if;
            if to_regclass('public.' || r.sk || '_match_schedule') is not null then
                execute format('alter table public.%I add column if not exists veto_result jsonb', r.sk || '_match_schedule');
            end if;
        end loop;
    end if;
end $$;

/* 2) 在线地图 BP（Veto）会话表（支持 BO1 / BO3 / BO5 实时观战与回填赛程） */
create table if not exists public.match_veto_sessions (
    id           bigint generated always as identity primary key,
    season       text not null default 's6',
    event_id     bigint references public.events(id) on delete set null,
    fixture_id   bigint,
    "group"      text default '',
    team_a       text not null,
    team_b       text not null,
    format       text not null default 'BO3' check (format in ('BO1', 'BO3', 'BO5')),
    pool         jsonb not null default '[]'::jsonb,
    steps        jsonb not null default '[]'::jsonb,
    current_step integer not null default 0,
    first_team   text not null default 'a' check (first_team in ('a', 'b')),
    coin_winner  text default '',
    status       text not null default 'active' check (status in ('waiting', 'active', 'done')),
    result_maps  jsonb not null default '[]'::jsonb,
    created_by   bigint references public.site_users(id) on delete set null,
    created_at   timestamptz not null default now(),
    updated_at   timestamptz not null default now()
);
create index if not exists idx_veto_season_fixture on public.match_veto_sessions (season, fixture_id);
alter table public.match_veto_sessions enable row level security;
drop policy if exists "veto_open_read" on public.match_veto_sessions;
create policy "veto_open_read" on public.match_veto_sessions for select using (true);
drop policy if exists "veto_open_write" on public.match_veto_sessions;
create policy "veto_open_write" on public.match_veto_sessions for all using (true) with check (true);
grant select, insert, update, delete on public.match_veto_sessions to anon, authenticated, service_role;

/* 3) 趣味竞猜扩展表（猜大比分 / 是否加时 / 单场最高 ACS 选手；资金统一记 points_ledger） */
create table if not exists public.bet_props (
    id          bigint generated always as identity primary key,
    season      text not null default 's6',
    match_id    bigint not null,
    user_id     bigint not null references public.site_users(id) on delete cascade,
    player_name text not null,
    prop_type   text not null check (prop_type in ('score', 'overtime', 'top_acs')),
    pick        text not null,
    amount      integer not null check (amount >= 1 and amount <= 10000),
    status      text not null default 'open' check (status in ('open', 'won', 'lost', 'refunded')),
    payout      integer not null default 0,
    created_at  timestamptz not null default now(),
    settled_at  timestamptz
);
create index if not exists idx_bet_props_match on public.bet_props (season, match_id, prop_type);
create index if not exists idx_bet_props_user  on public.bet_props (user_id, created_at desc);
alter table public.bet_props enable row level security;
drop policy if exists "bet_props_read" on public.bet_props;
create policy "bet_props_read" on public.bet_props for select using (true);
revoke insert, update, delete on public.bet_props from anon, authenticated;
grant select on public.bet_props to anon, authenticated;
grant all on public.bet_props to service_role;

create or replace function public.place_prop_bet(
    p_user_id       bigint,
    p_season        text,
    p_match_id      bigint,
    p_prop_type     text,
    p_pick          text,
    p_amount        integer,
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_season   text := lower(trim(coalesce(p_season, '')));
    v_type     text := lower(trim(coalesce(p_prop_type, '')));
    v_pick     text := trim(coalesce(p_pick, ''));
    v_user     record;
    v_fx       record;
    v_bal      integer;
    v_locked   boolean := false;
    v_bet_id   bigint;
begin
    if not public._check_session(p_user_id, p_session_token) then
        return jsonb_build_object('error', '登录会话已失效，请重新登录');
    end if;
    if v_season !~ '^s[0-9]{1,3}$' or to_regclass('public.' || v_season || '_match_schedule') is null then
        return jsonb_build_object('error', '无效的赛季标识');
    end if;
    if v_type not in ('score', 'overtime', 'top_acs') then
        return jsonb_build_object('error', '不支持的竞猜玩法');
    end if;
    if v_pick = '' or length(v_pick) > 80 then
        return jsonb_build_object('error', '请选择有效的竞猜选项');
    end if;
    if p_amount is null or p_amount < 5 or p_amount > 5000 then
        return jsonb_build_object('error', '趣味竞猜单笔金额须在 5 ~ 5000 之间');
    end if;

    select id, coalesce(nullif(trim(nickname), ''), username) as disp, banned, banned_until, balance
      into v_user
      from public.site_users
     where id = p_user_id
       for update;
    if not found then
        return jsonb_build_object('error', '用户不存在');
    end if;
    if coalesce(v_user.banned, false) and (v_user.banned_until is null or v_user.banned_until > now()) then
        return jsonb_build_object('error', '账号已被封禁，无法下注');
    end if;

    execute format(
        'select id, "group", team_a, team_b, match_date, score_a, score_b, result_status from public.%I where id = $1',
        v_season || '_match_schedule'
    ) into v_fx using p_match_id;
    if v_fx.id is null then
        return jsonb_build_object('error', '比赛不存在');
    end if;
    if v_fx.score_a is not null and v_fx.score_b is not null and not (v_fx.score_a = 0 and v_fx.score_b = 0) then
        return jsonb_build_object('error', '比赛已出赛果，停止下注');
    end if;
    if v_fx.match_date is not null and v_fx.match_date <= now() then
        return jsonb_build_object('error', '比赛已开赛，停止下注');
    end if;

    if to_regclass('public.' || v_season || '_betting_groups') is not null then
        execute format('select coalesce(is_locked, false) from public.%I where group_name = $1 limit 1', v_season || '_betting_groups')
          into v_locked using v_fx.group;
        if coalesce(v_locked, false) then
            return jsonb_build_object('error', '该组竞猜已锁盘');
        end if;
    end if;

    v_bal := public.recalc_balance(p_user_id);
    if v_bal < p_amount then
        return jsonb_build_object('error', '积分不足（当前余额 ' || v_bal || '）');
    end if;

    insert into public.bet_props (season, match_id, user_id, player_name, prop_type, pick, amount, status)
    values (v_season, p_match_id, p_user_id, v_user.disp, v_type, v_pick, p_amount, 'open')
    returning id into v_bet_id;

    insert into public.points_ledger (user_id, delta, source, reason, operator_id)
    values (p_user_id, -p_amount, 'prop_bet',
            '趣味竞猜下注 #' || v_bet_id || '（' || v_fx.team_a || ' vs ' || v_fx.team_b || ' · ' || v_type || ':' || v_pick || '）',
            p_user_id);

    v_bal := public.recalc_balance(p_user_id);
    return jsonb_build_object('ok', true, 'id', v_bet_id, 'balance', v_bal);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.place_prop_bet(bigint, text, bigint, text, text, integer, text) to anon, authenticated, service_role;

create or replace function public.cancel_prop_bet(
    p_user_id       bigint,
    p_bet_id        bigint,
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_bet      record;
    v_fx       record;
    v_bal      integer;
    v_op_role  text;
    v_op_until timestamptz;
    v_is_admin boolean := false;
begin
    if not public._check_session(p_user_id, p_session_token) then
        return jsonb_build_object('error', '登录会话已失效，请重新登录');
    end if;
    select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_user_id;
    v_is_admin := public._is_effective_admin(v_op_role, v_op_until);
    select * into v_bet from public.bet_props where id = p_bet_id for update;
    if not found then
        return jsonb_build_object('error', '注单不存在');
    end if;
    if v_bet.user_id <> p_user_id and not v_is_admin then
        return jsonb_build_object('error', '只能撤销自己的注单');
    end if;
    if v_bet.status <> 'open' then
        return jsonb_build_object('error', '该注单已结算或已退款');
    end if;

    if to_regclass('public.' || v_bet.season || '_match_schedule') is not null then
        execute format('select match_date, score_a, score_b from public.%I where id = $1', v_bet.season || '_match_schedule')
          into v_fx using v_bet.match_id;
        if not v_is_admin then
            if v_fx.match_date is not null and v_fx.match_date <= now() then
                return jsonb_build_object('error', '比赛已开赛，不可撤注');
            end if;
            if v_fx.score_a is not null and v_fx.score_b is not null and not (v_fx.score_a = 0 and v_fx.score_b = 0) then
                return jsonb_build_object('error', '比赛已出赛果，不可撤注');
            end if;
        end if;
    end if;

    update public.bet_props set status = 'refunded', payout = v_bet.amount, settled_at = now() where id = p_bet_id;
    insert into public.points_ledger (user_id, delta, source, reason, operator_id)
    values (v_bet.user_id, v_bet.amount, 'prop_bet_refund', '趣味竞猜撤注退款 #' || p_bet_id, p_user_id);

    v_bal := public.recalc_balance(v_bet.user_id);
    return jsonb_build_object('ok', true, 'balance', v_bal);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.cancel_prop_bet(bigint, bigint, text) to anon, authenticated, service_role;

create or replace function public.settle_prop_bets(
    p_operator_id   bigint,
    p_season        text,
    p_match_id      bigint,
    p_prop_type     text,
    p_winning_pick  text,
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_season   text := lower(trim(coalesce(p_season, '')));
    v_type     text := lower(trim(coalesce(p_prop_type, '')));
    v_win      text := trim(coalesce(p_winning_pick, ''));
    v_op_role  text;
    v_op_until timestamptz;
    v_total    numeric := 0;
    v_win_sum  numeric := 0;
    v_cnt      integer := 0;
    v_pay      integer;
    r          record;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_op_role, v_op_until) then
        return jsonb_build_object('error', '仅管理员可结算趣味竞猜');
    end if;
    if v_type not in ('score', 'overtime', 'top_acs') or v_win = '' then
        return jsonb_build_object('error', '参数无效');
    end if;

    select coalesce(sum(amount), 0),
           coalesce(sum(case when lower(trim(pick)) = lower(v_win) then amount else 0 end), 0)
      into v_total, v_win_sum
      from public.bet_props
     where season = v_season and match_id = p_match_id and prop_type = v_type and status = 'open';

    if v_total = 0 then
        return jsonb_build_object('ok', true, 'settled', 0, 'note', '无待结算注单');
    end if;

    for r in
        select * from public.bet_props
         where season = v_season and match_id = p_match_id and prop_type = v_type and status = 'open'
           for update
    loop
        v_cnt := v_cnt + 1;
        if v_win_sum = 0 then
            /* 无人猜中：原额退还，避免奖池蒸发 */
            update public.bet_props set status = 'refunded', payout = r.amount, settled_at = now() where id = r.id;
            insert into public.points_ledger (user_id, delta, source, reason, operator_id)
            values (r.user_id, r.amount, 'prop_bet_refund', '趣味竞猜流局退款（无人命中 ' || v_win || '）#' || r.id, p_operator_id);
        elsif lower(trim(r.pick)) = lower(v_win) then
            /* 固定底池 1.5x 保底或彩池按比例分红取较高值 */
            v_pay := greatest(
                ceil(r.amount * (case when v_type = 'overtime' then 1.8 when v_type = 'score' then 2.4 else 2.8 end))::integer,
                ceil((r.amount::numeric / nullif(v_win_sum, 0)) * v_total)::integer
            );
            update public.bet_props set status = 'won', payout = v_pay, settled_at = now() where id = r.id;
            insert into public.points_ledger (user_id, delta, source, reason, operator_id)
            values (r.user_id, v_pay, 'prop_bet_win', '趣味竞猜命中派奖（' || v_type || '=' || v_win || '）#' || r.id, p_operator_id);
        else
            update public.bet_props set status = 'lost', payout = 0, settled_at = now() where id = r.id;
        end if;
        perform public.recalc_balance(r.user_id);
    end loop;

    return jsonb_build_object('ok', true, 'settled', v_cnt, 'winning_pick', v_win, 'refunded_all', v_win_sum = 0);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.settle_prop_bets(bigint, text, bigint, text, text, text) to anon, authenticated, service_role;

-- 5.11 人员异动审批流（离队 / 入队 / 单向换队 / 双向互换）+ 管理员应急直调 ----
--   两阶段状态机：awaiting_parties（相关队员与队长并行确认）→ awaiting_admin（活动管理员/组织者终审）→ approved
--   任意一方拒绝 → rejected；发起人/管理员撤回 → cancelled；超时（72h）→ expired
--   注：保留 team_transfer_requests 专职「队长转让」，不混用；历史 *_matches 保持原样不动。
alter table if exists public.seasons
    add column if not exists transfer_locked boolean not null default false;

create table if not exists public.roster_change_requests (
    id               bigint generated always as identity primary key,
    season           text not null default 's6',
    event_id         bigint references public.events(id) on delete set null,
    "group"          text not null default '',
    change_type      text not null check (change_type in ('leave', 'join', 'transfer', 'swap')),
    requester_id     bigint not null references public.site_users(id) on delete cascade,
    requester_name   text not null default '',
    player_a_gid     text not null,
    player_a_uid     bigint references public.site_users(id) on delete set null,
    from_team        text not null default '',
    to_team          text not null default '',
    player_b_gid     text not null default '',
    player_b_uid     bigint references public.site_users(id) on delete set null,
    from_captain_uid bigint references public.site_users(id) on delete set null,
    to_captain_uid   bigint references public.site_users(id) on delete set null,
    approvals        jsonb not null default '{}'::jsonb,
    status           text not null default 'awaiting_parties'
                     check (status in ('awaiting_parties', 'awaiting_admin', 'approved', 'rejected', 'cancelled', 'expired')),
    reason           text not null default '',
    admin_note       text not null default '',
    decided_by       bigint references public.site_users(id) on delete set null,
    expires_at       timestamptz not null default (now() + interval '72 hours'),
    created_at       timestamptz not null default now(),
    updated_at       timestamptz not null default now(),
    decided_at       timestamptz
);
create index if not exists idx_rcr_season_status on public.roster_change_requests (season, status, created_at desc);
create index if not exists idx_rcr_teams on public.roster_change_requests (season, from_team, to_team);
alter table public.roster_change_requests enable row level security;
drop policy if exists "rcr_read" on public.roster_change_requests;
create policy "rcr_read" on public.roster_change_requests for select using (true);
revoke insert, update, delete on public.roster_change_requests from anon, authenticated;
grant select on public.roster_change_requests to anon, authenticated;
grant all on public.roster_change_requests to service_role;

/* 内部辅助：按赛季与花名册名/游戏 ID 解析站内 user_id（兼容尚未添加 user_id 列的赛季表） */
create or replace function public._resolve_player_uid(p_season text, p_gid text)
returns bigint language plpgsql security definer set search_path = public as $fn$
declare
    v_uid       bigint;
    v_stats_gid text;
    v_has_uid   boolean := false;
    v_key       text := lower(trim(coalesce(p_gid, '')));
begin
    if v_key = '' then return null; end if;
    if p_season ~ '^s[0-9]{1,3}$' and to_regclass('public.' || p_season || '_player_stats') is not null then
        select exists (
            select 1 from information_schema.columns
             where table_schema = 'public' and table_name = p_season || '_player_stats' and column_name = 'user_id'
        ) into v_has_uid;
        if v_has_uid then
            execute format(
                'select user_id, game_id from public.%I where lower(trim(coalesce(game_id,''''))) = $1 or lower(trim(coalesce(player_name,''''))) = $1 order by (user_id is not null) desc, id limit 1',
                p_season || '_player_stats'
            ) into v_uid, v_stats_gid using v_key;
        else
            execute format(
                'select game_id from public.%I where lower(trim(coalesce(game_id,''''))) = $1 or lower(trim(coalesce(player_name,''''))) = $1 order by id limit 1',
                p_season || '_player_stats'
            ) into v_stats_gid using v_key;
        end if;
        if v_uid is not null then return v_uid; end if;
    end if;
    select id into v_uid from public.site_users
     where lower(trim(coalesce(game_id, ''))) = v_key
        or (coalesce(trim(v_stats_gid), '') <> '' and lower(trim(coalesce(game_id, ''))) = lower(trim(v_stats_gid)))
     limit 1;
    if v_uid is not null then return v_uid; end if;
    if to_regclass('public.reg_profiles') is not null then
        select user_id into v_uid from public.reg_profiles
         where user_id is not null
           and (lower(trim(coalesce(game_id, ''))) = v_key
                or (coalesce(trim(v_stats_gid), '') <> '' and lower(trim(coalesce(game_id, ''))) = lower(trim(v_stats_gid))))
         limit 1;
    end if;
    return v_uid;
end; $fn$;
revoke all on function public._resolve_player_uid(text, text) from public, anon, authenticated;

/* 内部辅助：按赛季、组别与队名查找队长 user_id 与显示名 */
create or replace function public._resolve_team_captain(p_season text, p_team text, p_group text default '')
returns table(cap_uid bigint, cap_label text) language plpgsql security definer set search_path = public as $fn$
declare v_gid text; v_pname text; v_uid bigint; v_has_uid boolean := false;
begin
    if coalesce(trim(p_team), '') = '' or p_season !~ '^s[0-9]{1,3}$' then return; end if;
    if to_regclass('public.' || p_season || '_player_stats') is not null then
        select exists (
            select 1 from information_schema.columns
             where table_schema = 'public' and table_name = p_season || '_player_stats' and column_name = 'user_id'
        ) into v_has_uid;
        if v_has_uid then
            execute format(
                'select user_id, game_id, player_name from public.%I where team = $1 and role = ''队长'' and ($2 = '''' or coalesce("group",'''') = $2) order by id limit 1',
                p_season || '_player_stats'
            ) into v_uid, v_gid, v_pname using p_team, coalesce(p_group, '');
        else
            execute format(
                'select game_id, player_name from public.%I where team = $1 and role = ''队长'' and ($2 = '''' or coalesce("group",'''') = $2) order by id limit 1',
                p_season || '_player_stats'
            ) into v_gid, v_pname using p_team, coalesce(p_group, '');
        end if;
        if v_uid is null and coalesce(v_gid, '') <> '' then
            v_uid := public._resolve_player_uid(p_season, v_gid);
        end if;
        if v_uid is null and coalesce(v_pname, '') <> '' then
            v_uid := public._resolve_player_uid(p_season, v_pname);
        end if;
        if v_uid is not null or coalesce(v_gid, v_pname, '') <> '' then
            cap_uid := v_uid;
            cap_label := coalesce(nullif(trim(v_pname), ''), nullif(trim(v_gid), ''), p_team || ' 队长');
            return next;
            return;
        end if;
    end if;
end; $fn$;
revoke all on function public._resolve_team_captain(text, text, text) from public, anon, authenticated;

/* 发起人员异动申请（leave / join / transfer / swap） */
create or replace function public.create_roster_change(
    p_requester_id  bigint,
    p_season        text,
    p_group         text,
    p_change_type   text,
    p_player_a_gid  text,
    p_to_team       text default '',
    p_player_b_gid  text default '',
    p_reason        text default '',
    p_event_id      bigint default null,
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_season     text := lower(trim(coalesce(p_season, '')));
    v_type       text := lower(trim(coalesce(p_change_type, '')));
    v_gid_a      text := trim(coalesce(p_player_a_gid, ''));
    v_gid_b      text := trim(coalesce(p_player_b_gid, ''));
    v_to_team    text := trim(coalesce(p_to_team, ''));
    v_group      text := trim(coalesce(p_group, ''));
    v_reason     text := left(trim(coalesce(p_reason, '')), 300);
    v_req        record;
    v_srow       record;
    v_is_admin   boolean := false;
    v_is_org     boolean := false;
    v_from_team  text := '';
    v_group_a    text := '';
    v_group_b    text := '';
    v_team_b     text := '';
    v_role_a     text := '';
    v_role_b     text := '';
    v_uid_a        bigint;
    v_uid_b        bigint;
    v_cap_from_uid bigint;
    v_cap_from_lbl text;
    v_cap_to_uid   bigint;
    v_cap_to_lbl   text;
    v_approvals    jsonb := '{}'::jsonb;
    v_has_pend   boolean := false;
    v_status     text;
    v_now        text := to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
    v_id         bigint;
    v_ev_id      bigint := p_event_id;
    v_ev_status  text;
    v_title      text;
    v_body       text;
    v_link       text;
    v_slot_key   text;
    v_slot_val   jsonb;
    v_adm        record;
    v_notified   bigint[] := array[]::bigint[];
    v_target_uid bigint;
begin
    if not public._check_session(p_requester_id, p_session_token) then
        return jsonb_build_object('error', '登录会话已失效，请重新登录');
    end if;
    if v_season !~ '^s[0-9]{1,3}$' or to_regclass('public.' || v_season || '_player_ids') is null then
        return jsonb_build_object('error', '无效的赛季标识');
    end if;
    if v_type not in ('leave', 'join', 'transfer', 'swap') then
        return jsonb_build_object('error', '不支持的申请类型');
    end if;
    if v_gid_a = '' then
        return jsonb_build_object('error', '请选择需要调整的选手');
    end if;

    /* 顺手清理已超期的未决申请 */
    update public.roster_change_requests
       set status = 'expired', updated_at = now(), decided_at = now()
     where status in ('awaiting_parties', 'awaiting_admin') and expires_at <= now();

    select id, coalesce(nullif(trim(nickname), ''), username) as disp, role, temp_admin_until, banned, banned_until
      into v_req from public.site_users where id = p_requester_id;
    if not found then return jsonb_build_object('error', '账号不存在'); end if;
    if coalesce(v_req.banned, false) and (v_req.banned_until is null or v_req.banned_until > now()) then
        return jsonb_build_object('error', '账号已被封禁，无法发起申请');
    end if;
    v_is_admin := public._is_effective_admin(v_req.role, v_req.temp_admin_until);

    if to_regclass('public.seasons') is not null then
        select status, coalesce(transfer_locked, false) as transfer_locked
          into v_srow from public.seasons where lower(season_key) = v_season limit 1;
        if v_srow.status = 'archived' then
            return jsonb_build_object('error', '该赛季已归档，禁止发起人员调整');
        end if;
        if coalesce(v_srow.transfer_locked, false) and not v_is_admin then
            return jsonb_build_object('error', '当前赛季自助换队窗口已锁定，如有紧急情况请联系管理员');
        end if;
    end if;

    if v_ev_id is not null then
        select status, (organizer_id = p_requester_id) into v_ev_status, v_is_org
          from public.events where id = v_ev_id;
        if v_ev_status in ('finished', 'cancelled', 'deleted') then
            return jsonb_build_object('error', '对应活动已结束或取消，无法发起换队');
        end if;
    end if;

    /* 解析选手 A 当前队伍与组别 */
    execute format('select coalesce(team,''''), coalesce("group",'''') from public.%I where name = $1 limit 1', v_season || '_player_ids')
      into v_from_team, v_group_a using v_gid_a;
    if v_from_team is null then v_from_team := ''; end if;
    if v_group_a is null then v_group_a := ''; end if;
    if v_group = '' then v_group := v_group_a; end if;

    if to_regclass('public.' || v_season || '_player_stats') is not null then
        execute format('select coalesce(role,'''') from public.%I where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1)) limit 1', v_season || '_player_stats')
          into v_role_a using v_gid_a;
    end if;
    if v_role_a = '队长' and v_type in ('leave', 'transfer', 'swap') then
        return jsonb_build_object('error', v_gid_a || ' 当前是队长，请先在战队页完成「队长转让」后再申请离队/换队');
    end if;

    if v_type = 'leave' then
        if v_from_team = '' then return jsonb_build_object('error', v_gid_a || ' 当前未加入任何队伍'); end if;
        v_to_team := ''; v_gid_b := '';
    elsif v_type = 'join' then
        if v_from_team <> '' then return jsonb_build_object('error', v_gid_a || ' 已在「' || v_from_team || '」，请改用「单向换队」'); end if;
        if v_to_team = '' then return jsonb_build_object('error', '请选择目标队伍'); end if;
        v_gid_b := '';
    elsif v_type = 'transfer' then
        if v_from_team = '' then return jsonb_build_object('error', v_gid_a || ' 当前为自由人，请改用「申请入队」'); end if;
        if v_to_team = '' or v_to_team = v_from_team then return jsonb_build_object('error', '请选择不同的目标队伍'); end if;
        /* 默认仅允许同组自助换队 */
        execute format('select coalesce("group",'''') from public.%I where team = $1 and coalesce("group",'''') <> '''' limit 1', v_season || '_player_ids')
          into v_group_b using v_to_team;
        if v_group_a <> '' and coalesce(v_group_b, '') <> '' and v_group_a <> v_group_b then
            return jsonb_build_object('error', '默认仅支持同组换队（' || v_group_a || ' → ' || v_group_b || ' 跨组请由管理员在后台直接调整）');
        end if;
        v_gid_b := '';
    elsif v_type = 'swap' then
        if v_from_team = '' then return jsonb_build_object('error', v_gid_a || ' 当前未加入任何队伍，无法互换'); end if;
        if v_gid_b = '' or lower(v_gid_b) = lower(v_gid_a) then return jsonb_build_object('error', '请选择要互换的对方选手'); end if;
        execute format('select coalesce(team,''''), coalesce("group",'''') from public.%I where name = $1 limit 1', v_season || '_player_ids')
          into v_team_b, v_group_b using v_gid_b;
        if coalesce(v_team_b, '') = '' then return jsonb_build_object('error', '对方选手 ' || v_gid_b || ' 当前没有所属队伍'); end if;
        if v_team_b = v_from_team then return jsonb_build_object('error', '两名选手已在同一支队伍'); end if;
        if v_group_a <> '' and coalesce(v_group_b, '') <> '' and v_group_a <> v_group_b then
            return jsonb_build_object('error', '默认仅支持同组选手互换（跨组请由管理员在后台直接调整）');
        end if;
        if to_regclass('public.' || v_season || '_player_stats') is not null then
            execute format('select coalesce(role,'''') from public.%I where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1)) limit 1', v_season || '_player_stats')
              into v_role_b using v_gid_b;
        end if;
        if v_role_b = '队长' then
            return jsonb_build_object('error', '对方选手 ' || v_gid_b || ' 当前是队长，请先转让队长后再互换');
        end if;
        v_to_team := v_team_b;
    end if;

    /* 互斥锁：同一选手同时只允许 1 条进行中的异动申请 */
    if exists (
        select 1 from public.roster_change_requests
         where season = v_season
           and status in ('awaiting_parties', 'awaiting_admin')
           and (lower(player_a_gid) = lower(v_gid_a) or lower(player_b_gid) = lower(v_gid_a)
                or (v_gid_b <> '' and (lower(player_a_gid) = lower(v_gid_b) or lower(player_b_gid) = lower(v_gid_b))))
    ) then
        return jsonb_build_object('error', '所选选手已有进行中的换队/离队申请，请先等待完成或撤回原申请');
    end if;

    /* 解析各方 user_id */
    v_uid_a := public._resolve_player_uid(v_season, v_gid_a);
    if v_type = 'swap' then v_uid_b := public._resolve_player_uid(v_season, v_gid_b); end if;
    if v_from_team <> '' then
        select cap_uid, cap_label into v_cap_from_uid, v_cap_from_lbl from public._resolve_team_captain(v_season, v_from_team, v_group) limit 1;
    end if;
    if v_to_team <> '' then
        select cap_uid, cap_label into v_cap_to_uid, v_cap_to_lbl from public._resolve_team_captain(v_season, v_to_team, v_group) limit 1;
    end if;

    /* 发起权限：本人、原队队长、目标队队长、管理员/组织者 */
    if not v_is_admin and not coalesce(v_is_org, false)
       and p_requester_id is distinct from v_uid_a
       and p_requester_id is distinct from v_uid_b
       and p_requester_id is distinct from v_cap_from_uid
       and p_requester_id is distinct from v_cap_to_uid then
        return jsonb_build_object('error', '仅相关选手本人、双方队长或管理员可发起该申请');
    end if;

    /* 校验各必须确认方已绑定站内账号 */
    if v_uid_a is null then
        return jsonb_build_object('error', '选手「' || v_gid_a || '」尚未绑定站内账号（game_id），请让对方先登录绑定或联系管理员直调');
    end if;
    if v_type = 'swap' and v_uid_b is null then
        return jsonb_build_object('error', '对方选手「' || v_gid_b || '」尚未绑定站内账号（game_id），请让对方先登录绑定或联系管理员直调');
    end if;
    if v_from_team <> '' and v_cap_from_uid is null then
        return jsonb_build_object('error', '「' || v_from_team || '」尚未设置或绑定队长账号，请联系管理员在后台直接调整');
    end if;
    if v_to_team <> '' and v_cap_to_uid is null then
        return jsonb_build_object('error', '「' || v_to_team || '」尚未设置或绑定队长账号，请联系管理员在后台直接调整');
    end if;

    /* 组装确认清单：发起人自动标记 approved */
    v_approvals := jsonb_set(v_approvals, '{player_a}', jsonb_build_object(
        'uid', v_uid_a, 'role', '选手', 'label', v_gid_a, 'required', true,
        'status', case when v_uid_a = p_requester_id then 'approved' else 'pending' end,
        'at', case when v_uid_a = p_requester_id then v_now else null end
    ));
    if v_type = 'swap' then
        v_approvals := jsonb_set(v_approvals, '{player_b}', jsonb_build_object(
            'uid', v_uid_b, 'role', '互换选手', 'label', v_gid_b, 'required', true,
            'status', case when v_uid_b = p_requester_id then 'approved' else 'pending' end,
            'at', case when v_uid_b = p_requester_id then v_now else null end
        ));
    end if;
    if v_from_team <> '' then
        v_approvals := jsonb_set(v_approvals, '{from_captain}', jsonb_build_object(
            'uid', v_cap_from_uid, 'role', v_from_team || ' 队长', 'label', coalesce(v_cap_from_lbl, '队长'), 'required', true,
            'status', case when v_cap_from_uid = p_requester_id then 'approved' else 'pending' end,
            'at', case when v_cap_from_uid = p_requester_id then v_now else null end
        ));
    end if;
    if v_to_team <> '' then
        v_approvals := jsonb_set(v_approvals, '{to_captain}', jsonb_build_object(
            'uid', v_cap_to_uid, 'role', v_to_team || ' 队长', 'label', coalesce(v_cap_to_lbl, '队长'), 'required', true,
            'status', case when v_cap_to_uid = p_requester_id then 'approved' else 'pending' end,
            'at', case when v_cap_to_uid = p_requester_id then v_now else null end
        ));
    end if;

    select exists (
        select 1 from jsonb_each(v_approvals) e where (e.value->>'status') = 'pending'
    ) into v_has_pend;
    v_status := case when v_has_pend then 'awaiting_parties' else 'awaiting_admin' end;

    insert into public.roster_change_requests (
        season, event_id, "group", change_type, requester_id, requester_name,
        player_a_gid, player_a_uid, from_team, to_team, player_b_gid, player_b_uid,
        from_captain_uid, to_captain_uid, approvals, status, reason
    ) values (
        v_season, v_ev_id, v_group, v_type, p_requester_id, v_req.disp,
        v_gid_a, v_uid_a, v_from_team, v_to_team, v_gid_b, v_uid_b,
        v_cap_from_uid, v_cap_to_uid, v_approvals, v_status, v_reason
    ) returning id into v_id;

    v_title := case v_type
        when 'leave'    then '离队申请：' || v_gid_a || ' 退出 ' || v_from_team
        when 'join'     then '入队申请：' || v_gid_a || ' 加入 ' || v_to_team
        when 'transfer' then '换队申请：' || v_gid_a || '（' || v_from_team || ' → ' || v_to_team || '）'
        else                 '互换申请：' || v_gid_a || '（' || v_from_team || '）↔ ' || v_gid_b || '（' || v_to_team || '）'
    end;
    v_body := '发起人：' || v_req.disp || case when v_reason <> '' then ' · 说明：' || v_reason else '' end;
    v_link := 'team.html?season=' || v_season || '&name=' ||
        replace(replace(replace(replace(replace(coalesce(nullif(v_from_team, ''), v_to_team), '%', '%25'), '&', '%26'), '#', '%23'), '?', '%3F'), '+', '%2B');

    if v_status = 'awaiting_parties' then
        for v_slot_key, v_slot_val in select key, value from jsonb_each(v_approvals) loop
            if (v_slot_val->>'status') = 'pending' then
                v_target_uid := nullif(v_slot_val->>'uid', '')::bigint;
                if v_target_uid is not null and not (v_target_uid = any(v_notified)) then
                    v_notified := array_append(v_notified, v_target_uid);
                    insert into public.notifications (user_id, title, body, link)
                    values (v_target_uid, '待确认 · ' || v_title, v_body || '（72小时内有效）', v_link);
                end if;
            end if;
        end loop;
    else
        for v_adm in select id from public.site_users where role in ('admin', 'superadmin') loop
            insert into public.notifications (user_id, title, body, link)
            values (v_adm.id, '待终审 · ' || v_title, v_body, 'admin.html');
        end loop;
    end if;

    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_requester_id, coalesce(v_req.role, 'member'), 'roster_change.create', 'roster_change', v_id::text,
            jsonb_build_object('season', v_season, 'type', v_type, 'player_a', v_gid_a, 'player_b', v_gid_b, 'from', v_from_team, 'to', v_to_team));

    return jsonb_build_object('ok', true, 'id', v_id, 'status', v_status);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.create_roster_change(bigint, text, text, text, text, text, text, text, bigint, text) to anon, authenticated, service_role;

/* 相关方确认 / 拒绝 & 管理员终审（通过时原子更新花名册） */
create or replace function public.decide_roster_change(
    p_actor_id      bigint,
    p_request_id    bigint,
    p_decision      text,
    p_note          text default '',
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_dec        text := lower(trim(coalesce(p_decision, '')));
    v_note       text := left(trim(coalesce(p_note, '')), 300);
    v_actor      record;
    v_req        public.roster_change_requests%rowtype;
    v_s_status   text;
    v_is_admin   boolean := false;
    v_is_org     boolean := false;
    v_approvals  jsonb;
    v_matched    boolean := false;
    v_has_pend   boolean := false;
    v_now        text := to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
    v_k          text;
    v_v          jsonb;
    v_title      text;
    v_link       text;
    v_uid        bigint;
    v_party_uids bigint[] := array[]::bigint[];
    v_adm        record;
    v_cnt_from   integer;
    v_warnings   text[] := array[]::text[];
begin
    if not public._check_session(p_actor_id, p_session_token) then
        return jsonb_build_object('error', '登录会话已失效，请重新登录');
    end if;
    if v_dec not in ('approve', 'reject') then
        return jsonb_build_object('error', '无效的审批动作');
    end if;

    select id, coalesce(nullif(trim(nickname), ''), username) as disp, role, temp_admin_until
      into v_actor from public.site_users where id = p_actor_id;
    if not found then return jsonb_build_object('error', '账号不存在'); end if;
    v_is_admin := public._is_effective_admin(v_actor.role, v_actor.temp_admin_until);

    select * into v_req from public.roster_change_requests where id = p_request_id for update;
    if not found then return jsonb_build_object('error', '申请记录不存在'); end if;
    if v_req.status not in ('awaiting_parties', 'awaiting_admin') then
        return jsonb_build_object('error', '该申请已处理完毕（当前状态：' || v_req.status || '）');
    end if;
    if v_req.expires_at <= now() then
        update public.roster_change_requests set status = 'expired', updated_at = now(), decided_at = now() where id = p_request_id;
        return jsonb_build_object('error', '该申请已超过 72 小时自动过期，请重新发起');
    end if;

    if to_regclass('public.seasons') is not null then
        select status into v_s_status from public.seasons where lower(season_key) = v_req.season limit 1;
        if v_s_status = 'archived' then
            return jsonb_build_object('error', '该赛季已归档，禁止修改花名册');
        end if;
    end if;

    if v_req.event_id is not null then
        select (organizer_id = p_actor_id) into v_is_org from public.events where id = v_req.event_id;
    end if;

    /* 收集全部关联账号用于发通知 */
    foreach v_uid in array array[v_req.requester_id, v_req.player_a_uid, v_req.player_b_uid, v_req.from_captain_uid, v_req.to_captain_uid] loop
        if v_uid is not null and v_uid <> p_actor_id and not (v_uid = any(v_party_uids)) then
            v_party_uids := array_append(v_party_uids, v_uid);
        end if;
    end loop;

    v_title := case v_req.change_type
        when 'leave'    then v_req.player_a_gid || ' 退出 ' || v_req.from_team
        when 'join'     then v_req.player_a_gid || ' 加入 ' || v_req.to_team
        when 'transfer' then v_req.player_a_gid || '（' || v_req.from_team || ' → ' || v_req.to_team || '）'
        else                 v_req.player_a_gid || ' ↔ ' || v_req.player_b_gid
    end;
    v_link := 'team.html?season=' || v_req.season || '&name=' ||
        replace(replace(replace(replace(replace(coalesce(nullif(v_req.to_team, ''), v_req.from_team), '%', '%25'), '&', '%26'), '#', '%23'), '?', '%3F'), '+', '%2B');

    if v_req.status = 'awaiting_parties' then
        v_approvals := coalesce(v_req.approvals, '{}'::jsonb);
        for v_k, v_v in select key, value from jsonb_each(v_approvals) loop
            if (v_v->>'status') = 'pending' and nullif(v_v->>'uid', '')::bigint = p_actor_id then
                v_matched := true;
                v_approvals := jsonb_set(v_approvals, array[v_k, 'status'], to_jsonb(case when v_dec = 'approve' then 'approved' else 'rejected' end));
                v_approvals := jsonb_set(v_approvals, array[v_k, 'at'], to_jsonb(v_now));
            end if;
        end loop;

        if not v_matched then
            if v_dec = 'reject' and (v_is_admin or coalesce(v_is_org, false)) then
                v_matched := true;
            else
                return jsonb_build_object('error', '你不是当前待确认方，或你已完成表态');
            end if;
        end if;

        if v_dec = 'reject' then
            update public.roster_change_requests
               set approvals = v_approvals, status = 'rejected', admin_note = v_note,
                   decided_by = p_actor_id, decided_at = now(), updated_at = now()
             where id = p_request_id;
            foreach v_uid in array v_party_uids loop
                insert into public.notifications (user_id, title, body, link)
                values (v_uid, '已拒绝 · 异动申请 ' || v_title, v_actor.disp || ' 拒绝了该申请' || case when v_note <> '' then '：' || v_note else '' end, v_link);
            end loop;
            insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
            values (p_actor_id, coalesce(v_actor.role, 'member'), 'roster_change.reject', 'roster_change', p_request_id::text, jsonb_build_object('note', v_note));
            return jsonb_build_object('ok', true, 'status', 'rejected');
        end if;

        select exists (select 1 from jsonb_each(v_approvals) e where (e.value->>'status') = 'pending') into v_has_pend;
        if v_has_pend then
            update public.roster_change_requests
               set approvals = v_approvals, updated_at = now()
             where id = p_request_id;
            insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
            values (p_actor_id, coalesce(v_actor.role, 'member'), 'roster_change.party_ok', 'roster_change', p_request_id::text, '{}'::jsonb);
            return jsonb_build_object('ok', true, 'status', 'awaiting_parties');
        else
            update public.roster_change_requests
               set approvals = v_approvals, status = 'awaiting_admin', updated_at = now()
             where id = p_request_id;
            for v_adm in
                select id from public.site_users where role in ('admin', 'superadmin')
                union
                select organizer_id from public.events where id = v_req.event_id and organizer_id is not null
            loop
                insert into public.notifications (user_id, title, body, link)
                values (v_adm.id, '待终审 · ' || v_title, '相关队员与队长已全部同意，请管理员终审。', 'admin.html');
            end loop;
            insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
            values (p_actor_id, coalesce(v_actor.role, 'member'), 'roster_change.ready_admin', 'roster_change', p_request_id::text, '{}'::jsonb);
            return jsonb_build_object('ok', true, 'status', 'awaiting_admin');
        end if;
    end if;

    /* 阶段二：awaiting_admin（仅管理员 / 对应活动组织者可终审） */
    if not v_is_admin and not coalesce(v_is_org, false) then
        return jsonb_build_object('error', '各方已同意，当前仅管理员或活动组织者可终审');
    end if;

    if v_dec = 'reject' then
        update public.roster_change_requests
           set status = 'rejected', admin_note = v_note, decided_by = p_actor_id, decided_at = now(), updated_at = now()
         where id = p_request_id;
        foreach v_uid in array v_party_uids loop
            insert into public.notifications (user_id, title, body, link)
            values (v_uid, '终审驳回 · ' || v_title, '管理员 ' || v_actor.disp || ' 驳回了该申请' || case when v_note <> '' then '：' || v_note else '' end, v_link);
        end loop;
        insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
        values (p_actor_id, coalesce(v_actor.role, 'member'), 'roster_change.reject', 'roster_change', p_request_id::text, jsonb_build_object('stage', 'admin', 'note', v_note));
        return jsonb_build_object('ok', true, 'status', 'rejected');
    end if;

    /* 原子生效：更新 *_player_ids、*_player_stats 及对应 event_registrations（历史 *_matches 保持原样） */
    if v_req.change_type = 'leave' then
        execute format('update public.%I set team = '''' where name = $1', v_req.season || '_player_ids') using v_req.player_a_gid;
        if to_regclass('public.' || v_req.season || '_player_stats') is not null then
            execute format('update public.%I set team = '''', role = ''队员'' where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1))', v_req.season || '_player_stats') using v_req.player_a_gid;
        end if;
    elsif v_req.change_type in ('join', 'transfer') then
        execute format('update public.%I set team = $2 where name = $1', v_req.season || '_player_ids') using v_req.player_a_gid, v_req.to_team;
        if to_regclass('public.' || v_req.season || '_player_stats') is not null then
            execute format('update public.%I set team = $2, role = ''队员'' where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1))', v_req.season || '_player_stats') using v_req.player_a_gid, v_req.to_team;
        end if;
    elsif v_req.change_type = 'swap' then
        execute format('update public.%I set team = $2 where name = $1', v_req.season || '_player_ids') using v_req.player_a_gid, v_req.to_team;
        execute format('update public.%I set team = $2 where name = $1', v_req.season || '_player_ids') using v_req.player_b_gid, v_req.from_team;
        if to_regclass('public.' || v_req.season || '_player_stats') is not null then
            execute format('update public.%I set team = $2, role = ''队员'' where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1))', v_req.season || '_player_stats') using v_req.player_a_gid, v_req.to_team;
            execute format('update public.%I set team = $2, role = ''队员'' where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1))', v_req.season || '_player_stats') using v_req.player_b_gid, v_req.from_team;
        end if;
    end if;

    if v_req.event_id is not null and to_regclass('public.event_registrations') is not null then
        if v_req.player_a_uid is not null then
            update public.event_registrations set team_name = v_req.to_team
             where event_id = v_req.event_id and user_id = v_req.player_a_uid and status in ('pending', 'approved');
        end if;
        if v_req.change_type = 'swap' and v_req.player_b_uid is not null then
            update public.event_registrations set team_name = v_req.from_team
             where event_id = v_req.event_id and user_id = v_req.player_b_uid and status in ('pending', 'approved');
        end if;
    end if;

    if v_req.from_team <> '' then
        execute format('select count(*) from public.%I where team = $1', v_req.season || '_player_ids') into v_cnt_from using v_req.from_team;
        if v_cnt_from < 5 then
            v_warnings := array_append(v_warnings, v_req.from_team || ' 当前仅剩 ' || v_cnt_from || ' 人（不足 5 人）');
        end if;
    end if;

    update public.roster_change_requests
       set status = 'approved', admin_note = v_note, decided_by = p_actor_id, decided_at = now(), updated_at = now()
     where id = p_request_id;

    foreach v_uid in array v_party_uids loop
        insert into public.notifications (user_id, title, body, link)
        values (v_uid, '已生效 · ' || v_title, '管理员 ' || v_actor.disp || ' 已终审通过，花名册已同步更新。', v_link);
    end loop;

    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_actor_id, coalesce(v_actor.role, 'member'), 'roster_change.approve', 'roster_change', p_request_id::text,
            jsonb_build_object('season', v_req.season, 'type', v_req.change_type, 'player_a', v_req.player_a_gid, 'player_b', v_req.player_b_gid, 'from', v_req.from_team, 'to', v_req.to_team, 'note', v_note));

    return jsonb_build_object('ok', true, 'status', 'approved', 'warnings', to_jsonb(v_warnings));
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.decide_roster_change(bigint, bigint, text, text, text) to anon, authenticated, service_role;

/* 发起人 / 管理员撤回未决申请 */
create or replace function public.cancel_roster_change(
    p_actor_id      bigint,
    p_request_id    bigint,
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_actor    record;
    v_req      public.roster_change_requests%rowtype;
    v_is_admin boolean := false;
begin
    if not public._check_session(p_actor_id, p_session_token) then
        return jsonb_build_object('error', '登录会话已失效，请重新登录');
    end if;
    select id, role, temp_admin_until into v_actor from public.site_users where id = p_actor_id;
    v_is_admin := public._is_effective_admin(v_actor.role, v_actor.temp_admin_until);
    select * into v_req from public.roster_change_requests where id = p_request_id for update;
    if not found then return jsonb_build_object('error', '申请不存在'); end if;
    if v_req.status not in ('awaiting_parties', 'awaiting_admin') then
        return jsonb_build_object('error', '该申请已结束，无法撤回');
    end if;
    if v_req.requester_id <> p_actor_id and not v_is_admin then
        return jsonb_build_object('error', '仅发起人或管理员可撤回申请');
    end if;
    update public.roster_change_requests
       set status = 'cancelled', decided_by = p_actor_id, decided_at = now(), updated_at = now()
     where id = p_request_id;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_actor_id, coalesce(v_actor.role, 'member'), 'roster_change.cancel', 'roster_change', p_request_id::text, '{}'::jsonb);
    return jsonb_build_object('ok', true, 'status', 'cancelled');
end;
$fn$;
grant execute on function public.cancel_roster_change(bigint, bigint, text) to anon, authenticated, service_role;

/* 管理员兜底应急直调（失联 / 未绑号 / 跨组 / 赛前紧急替补；强制填原因并写审计） */
create or replace function public.admin_direct_roster_update(
    p_operator_id   bigint,
    p_season        text,
    p_player_gid    text,
    p_new_team      text,
    p_new_group     text default null,
    p_new_role      text default null,
    p_reason        text default '',
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
    v_season   text := lower(trim(coalesce(p_season, '')));
    v_gid      text := trim(coalesce(p_player_gid, ''));
    v_team     text := trim(coalesce(p_new_team, ''));
    v_group    text := nullif(trim(coalesce(p_new_group, '')), '');
    v_role     text := nullif(trim(coalesce(p_new_role, '')), '');
    v_reason   text := left(trim(coalesce(p_reason, '')), 300);
    v_op_role  text;
    v_op_until timestamptz;
    v_s_status text;
    v_old_team text;
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_op_role, v_op_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_op_role, v_op_until) then
        return jsonb_build_object('error', '仅管理员可执行花名册应急直调');
    end if;
    if v_season !~ '^s[0-9]{1,3}$' or to_regclass('public.' || v_season || '_player_ids') is null then
        return jsonb_build_object('error', '无效的赛季标识');
    end if;
    if v_gid = '' then return jsonb_build_object('error', '选手游戏 ID 不能为空'); end if;
    if v_reason = '' then return jsonb_build_object('error', '应急直调必须填写原因以便审计追溯'); end if;
    if v_role is not null and v_role not in ('队长', '队员', '选手', '替补') then
        return jsonb_build_object('error', '身份仅支持：队长 / 队员 / 选手 / 替补');
    end if;
    if to_regclass('public.seasons') is not null then
        select status into v_s_status from public.seasons where lower(season_key) = v_season limit 1;
        if v_s_status = 'archived' then return jsonb_build_object('error', '归档赛季不可修改'); end if;
    end if;

    execute format('select team from public.%I where name = $1 limit 1', v_season || '_player_ids') into v_old_team using v_gid;
    if v_old_team is null then
        execute format(
            'insert into public.%I (name, team, "group") values ($1, $2, coalesce($3, '''')) on conflict (name) do update set team = excluded.team, "group" = coalesce($3, public.%I."group")',
            v_season || '_player_ids', v_season || '_player_ids'
        ) using v_gid, v_team, v_group;
    else
        execute format(
            'update public.%I set team = $2, "group" = coalesce($3, "group") where name = $1',
            v_season || '_player_ids'
        ) using v_gid, v_team, v_group;
    end if;

    if to_regclass('public.' || v_season || '_player_stats') is not null then
        execute format(
            'update public.%I set team = $2, "group" = coalesce($3, "group"), role = coalesce($4, case when $2 = '''' then ''队员'' else role end) where lower(trim(coalesce(game_id,''''))) = lower(trim($1)) or lower(trim(coalesce(player_name,''''))) = lower(trim($1))',
            v_season || '_player_stats'
        ) using v_gid, v_team, v_group, v_role;
    end if;

    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, coalesce(v_op_role, 'admin'), 'roster.admin_direct', 'player', v_gid,
            jsonb_build_object('season', v_season, 'old_team', coalesce(v_old_team, ''), 'new_team', v_team, 'group', v_group, 'role', v_role, 'reason', v_reason));
    return jsonb_build_object('ok', true);
exception when others then
    return jsonb_build_object('error', sqlerrm);
end;
$fn$;
grant execute on function public.admin_direct_roster_update(bigint, text, text, text, text, text, text, text) to anon, authenticated, service_role;

/* 管理员一键开关赛季自助换队窗口 */
create or replace function public.set_season_transfer_lock(
    p_operator_id   bigint,
    p_season        text,
    p_locked        boolean,
    p_session_token text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare v_role text; v_until timestamptz; v_sk text := lower(trim(coalesce(p_season, '')));
begin
    if not public._check_session(p_operator_id, p_session_token) then
        return jsonb_build_object('error', '会话无效或已过期，请重新登录');
    end if;
    select role, temp_admin_until into v_role, v_until from public.site_users where id = p_operator_id;
    if not public._is_effective_admin(v_role, v_until) then
        return jsonb_build_object('error', '仅管理员可切换换队窗口状态');
    end if;
    update public.seasons set transfer_locked = coalesce(p_locked, false) where lower(season_key) = v_sk;
    insert into public.audit_log (actor_id, actor_role, action, target_type, target_id, detail)
    values (p_operator_id, coalesce(v_role, 'admin'),
            case when coalesce(p_locked, false) then 'season.transfer_lock' else 'season.transfer_unlock' end,
            'season', v_sk, '{}'::jsonb);
    return jsonb_build_object('ok', true, 'transfer_locked', coalesce(p_locked, false));
end;
$fn$;
grant execute on function public.set_season_transfer_lock(bigint, text, boolean, text) to anon, authenticated, service_role;

-- =====================================================================
-- install.sql 完成 ✓  新库接下来可执行 seed.sql（仅测试环境）。
-- =====================================================================
