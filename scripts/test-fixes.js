#!/usr/bin/env node
/**
 * 专项回归单测（npm run test:fixes）
 *
 * 覆盖：
 *   1) 国服段位归一化 / 解析 / 倒挂校验（VAL-04）
 *   2) 英雄「遐思」与地图「幽邃地窟」常量（VAL-01 / VAL-02）
 *   3) 战绩字符串解析 parsePlayerData 4/5/6 段兼容（P0-07）
 *   4) CSV 导出 BOM / CRLF / 公式注入转义 / ObjectURL 释放（P0-09）
 *   5) 余额重算公式不重复扣 goods_redemptions（P0-06）
 *   6) 受控 RPC 与高危表/外链/硬编码静态契约（P0-01~05, P0-08, SEC-08~10）
 */
const fs = require('fs');
const path = require('path');
const { JSDOM } = require('jsdom');

const ROOT = path.join(__dirname, '..');
const read = (f) => fs.readFileSync(path.join(ROOT, f), 'utf8');

let pass = 0, fail = 0;
function ok(name, cond, detail) {
  if (cond) { pass++; console.log('  ✓ ' + name); }
  else { fail++; console.log('  ✗ ' + name + (detail ? '  → ' + detail : '')); }
}

const dom = new JSDOM('<!doctype html><html><body></body></html>', {
  url: 'https://example.com/',
  runScripts: 'dangerously'
});
const blobPayloads = [];
const revokedUrls = [];
const OrigBlob = dom.window.Blob;
dom.window.Blob = function (parts, opts) {
  blobPayloads.push(parts.join(''));
  return new OrigBlob(parts, opts);
};
dom.window.URL.createObjectURL = () => 'blob:hw-test-' + blobPayloads.length;
dom.window.URL.revokeObjectURL = (u) => { revokedUrls.push(u); };
dom.window.HTMLAnchorElement.prototype.click = function () {};

const sc = dom.window.document.createElement('script');
sc.textContent = read('js/layout.js');
dom.window.document.head.appendChild(sc);
const L = dom.window.HWLayout;

console.log('\n[无畏契约] 国服英雄 / 地图 / 段位常量与解析');
{
  ok('英雄总数 30 名', Array.isArray(L.VALORANT_AGENTS) && L.VALORANT_AGENTS.length === 30, String(L.VALORANT_AGENTS && L.VALORANT_AGENTS.length));
  ok('包含新英雄「遐思」', L.VALORANT_AGENTS.includes('遐思'));
  ok('地图包含「幽邃地窟」', L.VALORANT_MAPS.includes('幽邃地窟'));
  ok('地图不含错别字「幽邃地库」', !L.VALORANT_MAPS.includes('幽邃地库'));

  ok('辐能战魂 → 赋能战魂', L.normalizeRankCN('辐能战魂') === '赋能战魂', L.normalizeRankCN('辐能战魂'));
  ok('Radiant → 赋能战魂', L.normalizeRankCN('Radiant') === '赋能战魂', L.normalizeRankCN('Radiant'));
  ok('不朽 3 → 神话 3', L.normalizeRankCN('不朽 3') === '神话 3', L.normalizeRankCN('不朽 3'));
  ok('超凡入圣 II → 超凡 2', L.normalizeRankCN('超凡入圣 II') === '超凡 2', L.normalizeRankCN('超凡入圣 II'));
  ok('白金三 → 铂金 3', L.normalizeRankCN('白金三') === '铂金 3', L.normalizeRankCN('白金三'));
  ok('黄铜Ⅰ → 青铜 1', L.normalizeRankCN('黄铜Ⅰ') === '青铜 1', L.normalizeRankCN('黄铜Ⅰ'));
  ok('UNRANKED → 未定级', L.normalizeRankCN('UNRANKED') === '未定级', L.normalizeRankCN('UNRANKED'));
  ok('神话 300分 不误吃子段位', L.normalizeRankCN('神话 300分') === '神话 300分', L.normalizeRankCN('神话 300分'));

  ok('神话 3 vs 赋能战魂 不倒挂', !L.isRankInverted('神话 3', '赋能战魂'));
  ok('不朽 1 vs 神话 3 不倒挂', !L.isRankInverted('不朽 1', '神话 3'));
  ok('白金 2 vs 铂金 2 不倒挂', !L.isRankInverted('白金 2', '铂金 2'));
  ok('超凡 vs 超凡 2（缺子段位）不误报倒挂', !L.isRankInverted('超凡', '超凡 2'));
  ok('超凡 2 vs 钻石 3 正确识别倒挂', L.isRankInverted('超凡 2', '钻石 3'));
  ok('神话 3 400分 vs 神话 3 200分 正确识别倒挂', L.isRankInverted('神话 3 400分', '神话 3 200分'));
}

console.log('\n[战绩解析] parsePlayerData 4/5/6 段兼容');
{
  const p4 = L.parsePlayerData('240/18/12/3');
  ok('4 段正常解析且 hasFb=false', p4 && p4.acs === 240 && p4.k === 18 && p4.d === 12 && p4.a === 3 && p4.fb === 0 && !p4.hasFb);
  const p5 = L.parsePlayerData('248/18/12/3/5');
  ok('5 段正常解析含首杀', p5 && p5.acs === 248 && p5.fb === 5 && p5.hasFb);
  const pTrail = L.parsePlayerData('248/18/12/3/');
  ok('尾斜杠空段不误判 hasFb', pTrail && pTrail.acs === 248 && pTrail.fb === 0 && !pTrail.hasFb);
  const p6 = L.parsePlayerData('248/18/12/3/4/165');
  ok('6 段扩展字段兼容', p6 && p6.fb === 4 && p6.hasFb);
  ok('非法字符串返回 null', L.parsePlayerData('bad') === null && L.parsePlayerData('1/2/3') === null && L.parsePlayerData('1//3/4') === null);

  const htmlFiles = fs.readdirSync(ROOT).filter((f) => f.endsWith('.html'));
  const badLen4 = htmlFiles.filter((f) => /length !== 4/.test(read(f)));
  ok('全站无残留 length !== 4 战绩丢弃', badLen4.length === 0, badLen4.join(', '));
}

console.log('\n[CSV 导出] BOM / CRLF / 防公式注入');
{
  L.exportCsv('a.csv', ['姓名', '公式'], [['张三', '=CMD()'], ['李四', 'a"b'], ['王五', '+1+1']]);
  const t1 = blobPayloads[0] || '';
  ok('exportCsv 含真实 UTF-8 BOM', t1.charCodeAt(0) === 0xFEFF);
  ok('exportCsv 无字面量 \\ufeff / \\r\\n', !t1.includes('\\ufeff') && !t1.includes('\\r\\n'));
  ok('exportCsv 含真实 CRLF 换行', t1.split('\r\n').length === 4);
  ok('exportCsv 中和 = / + 公式注入', t1.includes("\"'=CMD()\"") && t1.includes("\"'+1+1\""));
  ok('exportCsv 正确转义双引号', t1.includes('"a""b"'));

  L.downloadCsv('b.csv', [{ key: 'k', label: '键' }, { key: 'v', label: '值' }], [{ k: '@x', v: '1,2' }]);
  const t2 = blobPayloads[1] || '';
  ok('downloadCsv 含真实 BOM 与 CRLF', t2.charCodeAt(0) === 0xFEFF && t2.includes('\r\n'));
  ok('downloadCsv 中和 @ 并包裹逗号', t2.includes("'@x") && t2.includes('"1,2"'));
}

console.log('\n[SQL & 契约] P0 / SEC 关键不变量');
{
  const sql = read('supabase/install.sql');
  const fn = (name) => {
    const re = new RegExp('create or replace function public\\.' + name + '\\s*\\(', 'g');
    let m, last = -1;
    while ((m = re.exec(sql)) !== null) last = m.index;
    if (last < 0) return '';
    const end = sql.indexOf('$fn$;', last);
    return end < 0 ? '' : sql.slice(last, end);
  };

  ['register_user', 'set_user_ban', 'check_login_lock', 'record_login_attempt', 'write_audit_log', 'list_audit_log', 'cancel_bet']
    .forEach((name) => ok('存在 RPC: ' + name, fn(name).length > 0));

  const rb = fn('recalc_balance');
  ok('recalc_balance 不再重复扣 goods_redemptions', !rb.includes('goods_redemptions'));
  ok('recalc_balance 使用唯一权威公式', rb.includes('100 - v_staked + v_winnings + v_ledger'));

  const pb = fn('place_bet');
  ok('place_bet 锁用户行并校验队名与余额', /for update/.test(pb) && /v_team_a/.test(pb) && /v_bal < p_amount/.test(pb));
  ok('s5/s6_bet_bets 已收回直接 delete 权限', /revoke delete on public\.s6_bet_bets from anon/.test(sql));
  ok('s5_betting_groups 已开启 RLS', /alter table public\.s5_betting_groups enable row level security/.test(sql));

  const gr = fn('guard_event_registration');
  ok('候补分支晚于状态/截止时间校验', gr.indexOf("new.status = 'waitlist'") > gr.indexOf('reg_deadline < now()'));

  const frontFiles = fs.readdirSync(ROOT).filter((f) => f.endsWith('.html'))
    .concat(['js/layout.js', 'js/auth.js']);
  const directRevoked = frontFiles.filter((f) => /from\('(?:audit_log|login_attempts|admin_access_codes)'\)/.test(read(f)));
  ok('前端零直连已收回高危表', directRevoked.length === 0, directRevoked.join(', '));
  const ipifyFiles = frontFiles.filter((f) => /ipify\.org/.test(read(f)));
  ok('前端已移除 ipify.org 外链', ipifyFiles.length === 0, ipifyFiles.join(', '));

  const sched = read('schedule.html');
  ok('schedule.html 无硬编码 s6_match_schedule', !/from\('s6_match_schedule'\)/.test(sched));
  ok('autoSubmitDeterminedMatches 有管理员门禁', /async function autoSubmitDeterminedMatches\(\)\s*\{\s*if \(!isAdminRole\(\)\) return;/.test(sched));

  /* SEC-01 / SEC-02 / SEC-03 / SEC-06 */
  ok('收回 anon 读取 site_users 整表 SELECT（隐藏 password 列）', /revoke select on public\.site_users from anon/.test(sql));
  const selM = sql.match(/grant select \(([^)]+)\) on public\.site_users to anon/i);
  ok('site_users 列级 SELECT 不含 password', !!selM && !selM[1].split(',').map(s => s.trim()).includes('password'));
  ok('user_sessions 表对 anon 完全收回', /revoke all on public\.user_sessions from anon/.test(sql));
  ok('存在 get_login_challenge / verify_user_login / revoke_user_session',
    fn('get_login_challenge').length > 0 && fn('verify_user_login').length > 0 && fn('revoke_user_session').length > 0);
  const sph = fn('set_password_hash');
  ok('已移除旧版 2 参数零鉴权 set_password_hash', /drop function if exists public\.set_password_hash\(bigint, text\)/.test(sql));
  ok('set_password_hash 强制校验旧凭据或管理员会话', /_check_session/.test(sph) && /p_old_proof/.test(sph));
  ['set_user_role', 'set_user_ban', 'adjust_points', 'refund_redemption', 'create_season_tables',
   'list_admin_codes', 'restore_admin_code', 'list_audit_log', 'redeem_goods', 'place_bet', 'cancel_bet', 'redeem_admin_code']
    .forEach((name) => ok(name + ' 校验服务端 _check_session', /_check_session/.test(fn(name))));
  ok('redeem_admin_code 写服务端 temp_admin_until', /temp_admin_until/.test(fn('redeem_admin_code')));
  const authJs = read('js/auth.js');
  ok('auth.js 不再从 site_users 读取 password 列', !/select\('password'\)/.test(authJs));
  const layoutJs = read('js/layout.js');
  ok('layout.js 不再信任 localStorage.hw_admin_until', !/getItem\([^)]*ADMIN_KEY|getItem\('hw_admin_until'\)/.test(layoutJs));
  ok('layout.js 队长判定不再匹配可自助修改的 nickname', !/u\.nickname && (?:p|c)\.player_name === u\.nickname/.test(layoutJs));

  /* HALF-01 / HALF-02 / HALF-06 / BIZ-06 */
  ok('validSeasonKey 支持 s7 / s10 / s100 且拒绝非法串',
    L.validSeasonKey('S7') === 's7' && L.validSeasonKey('s12') === 's12' && L.validSeasonKey('bad;drop') === 's6');
  ok('seasonTable 正确拼接动态表名', L.seasonTable('s7', 'matches') === 's7_matches');
  ok('recalc_balance 动态遍历 public.seasons 表', /from public\.seasons/.test(fn('recalc_balance')));
  ok('changeGameId 写入 player_id_aliases 带 player_key', /select\('player_key'\)/.test(layoutJs) && /player_key:\s*pk/.test(layoutJs));
  ok('player.html 支持查 player_id_aliases 自动跳转', /from\('player_id_aliases'\)/.test(read('player.html')));
  ok('draft.html 可配置每队人数上限且按赛季隔离', /team-cap-input/.test(read('draft.html')) && /activeStatsTable/.test(read('draft.html')));
  const mg = read('manage.html');
  ok('manage.html CSV 导入支持匹配已有赛程与重算余额', /recalcAfterScoreChange\(currentSeason\)/.test(mg) && /keptPairs/.test(mg));

  /* VAL-06 / VAL-07 / HALF-07 / BIZ-10 */
  ['players.html', 'summary.html', 'player.html', 'betting.html', 'schedule.html'].forEach((f) =>
    ok(f + ' 使用回合加权 ACS（acsWSum / acsRounds）', /acsWSum/.test(read(f)) && /acsRounds/.test(read(f))));
  const tm = read('team.html');
  ok('team.html 区分大场与小图战绩且支持赛季切换', /id="tm-season"/.test(tm) && /大场 胜-负/.test(tm) && /小图 胜-负/.test(tm));
  const bt = read('betting.html');
  ok('betting.html 移除旧独立登录弹窗并双队赔率走势+撤注快照', !/id="login-modal"/.test(bt) && /valsB/.test(bt) && (bt.match(/bet_odds_snapshots/g) || []).length >= 3);
  ok('players.html 跨赛季去重并过滤 rejected', /seen\[gid\]/.test(read('players.html')) && /'rejected'/.test(read('players.html')));
  const sm = read('summary.html');
  ok('summary.html 过滤 pending/rejected 且雷达图适配浅色主题与跨组提示', /'rejected'/.test(sm) && /hw:theme/.test(sm) && /compare-cross-group-note/.test(sm));
  ok('shop.html 兑换记录查 status 并标识已退款', /status,\s*refund_reason/.test(read('shop.html')) && /已退款/.test(read('shop.html')));
  ok('manage.html 手工录赛果统一走北京时间转换', /toBJInputValue/.test(mg) && /fromBJInputValue/.test(mg));
  ok('manage.html 编辑已存地图反查选手姓名（不留空白）', /name:\s*playerNameById_\(pid\)/.test(mg) && /hydrateMapNames_/.test(mg));
  ok('manage.html 录入体验：快捷比分/粘贴速填/本地对照图/实时体检',
    /data-qs="a13"/.test(mg) && /openPasteMapModal_/.test(mg) && /setRefImage_/.test(mg) && /computeMapAudit_/.test(mg));
  ok('player.html 举报去重且改用站内弹窗', /openReportReasonModal_/.test(read('player.html')) && !/window\.prompt\s*\(/.test(read('player.html')));

  /* FEAT-03: 30-agent official CN role dictionary & team balance */
  const HW = dom.window.HWLayout;
  const agents = HW.VALORANT_AGENTS || [];
  ok('30 名国服英雄全部有官方定位映射', agents.length === 30 && agents.every((a) => ['决斗','先锋','控场','哨卫'].includes(HW.getAgentRole(a))));
  ok('新英雄定位准确：遐思=决斗 / 迷核=控场 / 禁灭=哨卫',
    HW.getAgentRole('遐思') === '决斗' && HW.getAgentRole('迷核') === '控场' && HW.getAgentRole('禁灭') === '哨卫');
  const bal = HW.analyzeTeamRoles([{ ch: '捷风' }, { ch: '雷兹' }, { ch: '芮娜' }, { ch: '零' }]);
  ok('analyzeTeamRoles 检测缺少控场/先锋与决斗偏多',
    bal && bal.counts['决斗'] === 3 && bal.missing.includes('控场') && bal.warnings.some((w) => /控场/.test(w)));
  ok('draft.html 集成位置均衡条与 reg_profiles 兜底', /analyzeTeamRoles/.test(read('draft.html')) && /reg_profiles/.test(read('draft.html')));

  /* FEAT-05: extended 4~9 segment parsePlayerData & computeMvpScore */
  const p9 = HW.parsePlayerData('285/24/12/6/5/2/178.5/76/31.2');
  ok('parsePlayerData 解析完整 9 段扩展指标',
    p9 && p9.acs === 285 && p9.fb === 5 && p9.hasFd && p9.fd === 2 && p9.hasExt &&
    p9.adr === 178.5 && p9.kast === 76 && p9.hs === 31.2);
  const mvpS = HW.computeMvpScore(p9);
  ok('computeMvpScore 计算准确（含 FB/FD）', mvpS === 285 + (24 - 12) * 4 + 6 * 1.5 + 5 * 8 - 2 * 4);
  ok('manage.html 支持半场/扩展列开关与向后兼容降级', /data-toggle-ext/.test(mg) && /half_scores/.test(mg) && /first_atk/.test(mg));
  ok('matches.html 展示 MVP/SVP、半场比分与分页', /computeMvpScore/.test(read('matches.html')) && /half_scores/.test(read('matches.html')) && /matchPage/.test(read('matches.html')));
  ok('summary.html 展示赛季荣誉榜 strip', /season-honors-strip/.test(sm) && /mvpCount/.test(sm));

  /* FEAT-04: map pool / half-score / role stats */
  ok('team.html 展示地图池攻防胜率与阵容定位/常用英雄', /id="tm-maps"/.test(tm) && /id="tm-roles"/.test(tm) && /id="tm-agents-tbl"/.test(tm));
  ok('player.html 展示地图胜率与位置分布模块 + 导出分享卡', /id="map-role-stats-section"/.test(read('player.html')) && /id="share-card-btn"/.test(read('player.html')));

  /* FEAT-01: online map veto tool */
  const vt = read('veto.html');
  ok('veto.html 支持 BO1/BO3/BO5 BP、联机房间、抛硬币与赛程回填',
    /match_veto_sessions/.test(vt) && /BO1/.test(vt) && /BO3/.test(vt) && /BO5/.test(vt) && /veto_result/.test(vt) && /HWLayout\.clock\(/.test(vt));
  ok('manage.html 关联地图 BP 链接并自动预填选图/先攻', /veto\.html/.test(mg) && /fx\.veto_result/.test(mg));

  /* FEAT-07: prop bets & streak boards */
  ok('install.sql 5.10 含 match_veto_sessions、bet_props 与三个 RPC 且使用 operator_id',
    /create table if not exists public\.match_veto_sessions/.test(sql) &&
    /create table if not exists public\.bet_props/.test(sql) &&
    /function public\.place_prop_bet/.test(sql) &&
    /function public\.cancel_prop_bet/.test(sql) &&
    /function public\.settle_prop_bets/.test(sql) &&
    !/insert into public\.points_ledger\s*\([^)]*created_by/.test(sql) &&
    !/_is_effective_admin\([^,)]+\)/.test(sql));
  ok('betting.html 支持趣味竞猜（比分/加时/最高ACS）与连胜/毒奶榜',
    /place_prop_bet/.test(bt) && /cancel_prop_bet/.test(bt) && /settle_prop_bets/.test(bt) && /streak-boards/.test(bt));

  /* FEAT-08: quick search, PWA, OG, share card, pagination, captions */
  ok('layout.js 提供 ⌘K 快速搜索与 SW 注册', typeof HW.openQuickSearch === 'function' && /hw-quick-search/.test(layoutJs) && /serviceWorker/.test(layoutJs));
  ok('PWA 离线外壳文件齐备且 build.js 已纳入',
    fs.existsSync(path.join(ROOT, 'manifest.json')) &&
    fs.existsSync(path.join(ROOT, 'sw.js')) &&
    fs.existsSync(path.join(ROOT, 'icon.svg')) &&
    fs.existsSync(path.join(ROOT, 'offline.html')) &&
    /manifest\.json/.test(read('scripts/build.js')));
  ok('events.html 支持导出赛事分享卡 PNG', /ev-share-card/.test(read('events.html')) && /toDataURL\('image\/png'\)/.test(read('events.html')));
  ok('admin.html 账号列表支持分页', /adm-perm-ps/.test(read('admin.html')) && /renderPermSlice/.test(read('admin.html')));
  ok('核心分享页均含 og:title 与 manifest 声明',
    ['index.html','events.html','player.html','team.html','matches.html','summary.html','schedule.html','betting.html','players.html','veto.html']
      .every((f) => /property="og:title"/.test(read(f)) && /rel="manifest"/.test(read(f))));

  /* ENG-01 / ENG-02 non-destructive migration scripts */
  ok('非破坏性迁移脚本 001（Supabase Auth）与 002（去分表规范化）存在',
    fs.existsSync(path.join(ROOT, 'supabase/migrations/001_supabase_auth_rls.sql')) &&
    fs.existsSync(path.join(ROOT, 'supabase/migrations/002_normalize_seasons_and_stats.sql')));

  /* Roster-change multi-party workflow (§5.11) + manage.html declutter */
  const teamHtml = read('team.html');
  const adminHtml = read('admin.html');
  const mgrHtml = read('manage.html');
  ok('install.sql §5.11 定义 roster_change_requests 与 5 个 SECURITY DEFINER RPC',
    /create table if not exists public\.roster_change_requests/.test(sql) &&
    /add column if not exists transfer_locked boolean/.test(sql) &&
    /revoke insert, update, delete on public\.roster_change_requests from anon, authenticated/.test(sql) &&
    /create or replace function public\.create_roster_change/.test(sql) &&
    /create or replace function public\.decide_roster_change/.test(sql) &&
    /create or replace function public\.cancel_roster_change/.test(sql) &&
    /create or replace function public\.admin_direct_roster_update/.test(sql) &&
    /create or replace function public\.set_season_transfer_lock/.test(sql));
  ok('install.sql §5.11 辅助函数兼容无 user_id 列的赛季表并处理特殊字符链接',
    /create or replace function public\._resolve_player_uid/.test(sql) &&
    /create or replace function public\._resolve_team_captain/.test(sql) &&
    /column_name = 'user_id'/.test(sql) &&
    /replace\(.*'%26'\)/.test(sql));
  ok('install.sql 的 $$ 与 $fn$ 定界符成对闭合',
    ((sql.match(/\$\$/g) || []).length % 2 === 0) &&
    ((sql.match(/\$fn\$/g) || []).length % 2 === 0));
  ok('manage.html 已精简为赛果录入：折叠元信息、图签切换与「⋯ 更多」菜单',
    /class="ed-meta-fold"/.test(mgrHtml) &&
    /data-map-tabs/.test(mgrHtml) &&
    /class="map-more"/.test(mgrHtml) &&
    /data-tab="ids-tab" hidden/.test(mgrHtml));
  ok('team.html 支持 ?name=/?team= 及四模式异动审批与队长转让',
    /params\.get\('name'\)\s*\|\|\s*params\.get\('team'\)/.test(teamHtml) &&
    /id="tm-rcr-modal"/.test(teamHtml) &&
    /create_roster_change/.test(teamHtml) &&
    /decide_roster_change/.test(teamHtml) &&
    /cancel_roster_change/.test(teamHtml) &&
    /team_transfer_requests/.test(teamHtml) &&
    !/window\.prompt\s*\(/.test(teamHtml));
  ok('admin.html 包含人员异动终审队列、转会窗锁与应急直调兜底',
    /id="roster-req-card"/.test(adminHtml) &&
    /set_season_transfer_lock/.test(adminHtml) &&
    /admin_direct_roster_update/.test(adminHtml) &&
    /decide_roster_change/.test(adminHtml) &&
    /cancel_roster_change/.test(adminHtml) &&
    /data-rcr-tab="awaiting_admin"/.test(adminHtml) &&
    /data-rcr-tab="awaiting_parties"/.test(adminHtml));
  ok('layout.js 审计文案含异动动作且快速搜索查询正确的 events 字段与战队链接',
    /'roster_change\.create'/.test(layoutJs) &&
    /'roster_change\.approve'/.test(layoutJs) &&
    /'roster\.admin_direct'/.test(layoutJs) &&
    /'season\.transfer_lock'/.test(layoutJs) &&
    /from\('events'\)\.select\('id, title, code, season, status'\)/.test(layoutJs) &&
    /team\.html\?season=s6&name=/.test(layoutJs));
}

setTimeout(() => {
  ok('CSV 导出释放 ObjectURL', revokedUrls.length >= 2, String(revokedUrls.length));
  console.log(`\n专项回归：${pass} 通过 / ${fail} 失败`);
  dom.window.close();
  process.exit(fail ? 1 : 0);
}, 160);
