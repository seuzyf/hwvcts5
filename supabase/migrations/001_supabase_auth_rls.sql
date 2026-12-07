-- =============================================================================
-- Migration 001 (ENG-01): Supabase Auth 迁移与 JWT RLS 双轨准备脚本
-- 状态：非破坏性准备脚本（可安全重复执行，不破坏现有 site_users / hw_session_token 流程）
--
-- 切换步骤（需在 Supabase Dashboard 具备 service_role 权限后执行）：
--   1. 在 Supabase SQL Editor 执行本脚本，为 site_users 增加 auth_user_id 外键与辅助函数。
--   2. 使用 Supabase Auth Admin API（service_role）为存量 site_users 批量创建 auth.users 账号，
--      并回填 site_users.auth_user_id = auth.users.id（或在用户首次登录时自动绑定）。
--   3. 前端 js/auth.js 切换为 supabase.auth.signInWithPassword() / signUp() / signOut()。
--   4. 验证全部核心页面（登录、报名、录赛果、竞猜、抽奖、商店兑换、后台管理）后，
--      取消本文末尾「Phase 2 严格 RLS 切换」的注释并执行，随后下线 anon 直写策略与旧 session_token。
-- =============================================================================

-- 1. 绑定列：site_users.auth_user_id -> auth.users(id)
alter table if exists public.site_users
  add column if not exists auth_user_id uuid unique references auth.users(id) on delete set null;

create index if not exists idx_site_users_auth_user_id
  on public.site_users (auth_user_id)
  where auth_user_id is not null;

-- 2. 基于 JWT auth.uid() 的服务端身份辅助函数（security definer，固定 search_path）
create or replace function public.hw_current_user_id()
returns bigint
language sql
stable
security definer
set search_path = public
as $$
  select id from public.site_users where auth_user_id = auth.uid() limit 1;
$$;

create or replace function public.hw_current_user_role()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select case
    when role = 'superadmin' then 'superadmin'
    when role = 'admin' then 'admin'
    when temp_admin_until is not null and temp_admin_until > now() then 'admin'
    else coalesce(role, 'member')
  end
  from public.site_users
  where auth_user_id = auth.uid()
  limit 1;
$$;

create or replace function public.hw_is_admin_jwt()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.hw_current_user_role() in ('admin', 'superadmin');
$$;

revoke all on function public.hw_current_user_id() from public;
revoke all on function public.hw_current_user_role() from public;
revoke all on function public.hw_is_admin_jwt() from public;
grant execute on function public.hw_current_user_id() to authenticated;
grant execute on function public.hw_current_user_role() to authenticated;
grant execute on function public.hw_is_admin_jwt() to authenticated;

-- 3. 存量账号平滑绑定触发器（当 Supabase Auth 创建用户且 raw_user_meta_data 含 legacy_user_id 时自动关联）
create or replace function public.hw_link_auth_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_legacy_id bigint;
begin
  if new.raw_user_meta_data ? 'legacy_user_id' then
    begin
      v_legacy_id := (new.raw_user_meta_data ->> 'legacy_user_id')::bigint;
      update public.site_users
        set auth_user_id = new.id
        where id = v_legacy_id and auth_user_id is null;
    exception when others then
      null;
    end;
  end if;
  return new;
end;
$$;

-- =============================================================================
-- Phase 2（待全量用户完成 Auth 绑定 + js/auth.js 切流后，再手动取消注释执行）：
--
-- -- 自动触发绑定
-- drop trigger if exists trg_hw_link_auth_user on auth.users;
-- create trigger trg_hw_link_auth_user
--   after insert on auth.users
--   for each row execute function public.hw_link_auth_user();
--
-- -- site_users 严格 RLS（仅本人可改资料、管理员可管理）
-- alter table public.site_users enable row level security;
-- drop policy if exists site_users_self_update_jwt on public.site_users;
-- create policy site_users_self_update_jwt on public.site_users
--   for update to authenticated
--   using (auth_user_id = auth.uid() or public.hw_is_admin_jwt())
--   with check (auth_user_id = auth.uid() or public.hw_is_admin_jwt());
--
-- -- points_ledger / shop_orders / bet_props 仅本人或管理员可读，写入仅走 RPC
-- drop policy if exists shop_orders_own_read_jwt on public.shop_orders;
-- create policy shop_orders_own_read_jwt on public.shop_orders
--   for select to authenticated
--   using (user_id = public.hw_current_user_id() or public.hw_is_admin_jwt());
--
-- -- 下线旧 session_token 后可移除 public.user_sessions 与 site_users.password 列
-- -- alter table public.site_users drop column if exists password;
-- -- drop table if exists public.user_sessions;
-- =============================================================================
