# HWVCTS 全站整改与迭代 TODO 清单

> **建立日期**：2026-12-07  
> **基线提交**：`8b9a60f`（分支 `arena/06985467-hwvcts5`）  
> **维护约定**：
> - 未开始：`- [ ] **[编号] 标题**`
> - 进行中：`- [ ] **[编号] 🚧 标题**`
> - 已完成：`- [x] ~~**[编号] 标题**~~（YYYY-MM-DD / 提交说明）`
> - 每次完成任务后同步更新下方「进度总览」数字与文末「已完成变更记录」。
> - 涉及 `supabase/install.sql` 的改动，代码合并后**必须在 Supabase SQL Editor 中重新执行**对应段落。

---

## 进度总览

| 分组 | 编号前缀 | 总数 | 已完成 | 剩余 | 建议阶段 |
| --- | --- | ---: | ---: | ---: | --- |
| 一、P0 致命 Bug | `P0` | 9 | 9 | 0 | 第 1 批（立刻止血） |
| 二、主键与 Game ID 混用 | `DATA` | 5 | 5 | 0 | 第 2 批（数据一致性） |
| 三、安全与权限漏洞 | `SEC` | 10 | 10 | 0 | 第 1–2 批（安全加固） |
| 四、无畏契约（Valorant）专项 | `VAL` | 7 | 7 | 0 | 第 1–3 批（含新英雄遐思） |
| 五、半成品 / 假闭环功能 | `HALF` | 8 | 8 | 0 | 第 2–3 批（功能闭环） |
| 六、业务逻辑与交互 Bug | `BIZ` | 10 | 10 | 0 | 第 2–3 批（体验修复） |
| 七、新功能开发与补充 | `FEAT` | 7 | 6 | 1 | 第 4 批（仅 OCR 暂缓） |
| 八、工程底座与仓库配置 | `ENG` | 4 | 2 | 2 | 迁移脚本已就绪，待库侧切换 |
| **合计** | — | **60** | **57** | **3** | — |

---

## 一、P0 致命 Bug（立刻止血）

- [x] ~~**[P0-01] 修复新用户无法注册（`site_users` 被 `revoke insert`）**~~（2026-12-07 / 新增 `register_user` RPC 强制 `member`/100 分/`pbkdf2$`，`js/auth.js` 改调 RPC）
  - **位置**：`supabase/install.sql:1619, 1623`、`js/auth.js:398`
  - **现状**：5.7quater 收回了 `anon/authenticated` 对 `site_users` 的 `INSERT/UPDATE/DELETE`，只恢复了 5 个列的 `UPDATE`；前端 `register()` 仍直接 `insert`，新库执行后必报 `42501 permission denied`。
  - **方案**：新增 `SECURITY DEFINER` 注册 RPC（如 `register_user`，强制 `role='member'`、`balance=100`、校验用户名唯一与 `pbkdf2$` 格式），或按需收口列级权限并改造 `js/auth.js:register()`。
  - **验收**：匿名访客在全新执行 `install.sql` 的库上可正常注册且无法自设 `role` / `balance`。

- [x] ~~**[P0-02] 修复管理员封禁 / 解封用户失效**~~（2026-12-07 / 新增 `set_user_ban` RPC 校验角色+防自封+记审计，`admin.html` 改调 RPC）
  - **位置**：`supabase/install.sql:1619-1623`、`admin.html:945, 972`
  - **现状**：`admin.html` 直接 `update site_users set banned / banned_reason / banned_until`，这些列不在列级 `UPDATE` 白名单内。
  - **方案**：新增 `SECURITY DEFINER` RPC `set_user_ban(p_operator_id, p_user_id, p_banned, p_reason, p_until, ...)`（校验管理员身份 + 写 `audit_log`），`admin.html` 改调 RPC。
  - **验收**：管理员可封禁（含临时/永久）和解封用户，普通用户调用被拒，审计日志有记录。

- [x] ~~**[P0-03] 修复 `last_login_at` 最近登录时间无法更新**~~（2026-12-07 / `record_login_attempt(success=true)` 校验密文后原子刷新 `last_login_at`，并补 `touch_last_login` RPC）
  - **位置**：`supabase/install.sql:1623`、`js/auth.js:361-362`
  - **现状**：`last_login_at` 不在 `site_users` 列级 `UPDATE` 白名单内，登录后更新静默失败。
  - **方案**：在登录 RPC 内统一更新 `last_login_at = now()`（或在过渡期提供受控 RPC `touch_last_login`）。
  - **验收**：用户登录后 `site_users.last_login_at` 正确刷新。

- [x] ~~**[P0-04] 修复 `login_attempts` 被 revoke 导致登录限流静默失效**~~（2026-12-07 / 新增 `check_login_lock` 与 `record_login_attempt` RPC，`js/auth.js` 全量切换）
  - **位置**：`supabase/install.sql:1720`、`js/auth.js:49-68`
  - **现状**：`revoke all on public.login_attempts` 后，前端直接查/插/删全报错并被 `.catch(() => 0)` 吞掉，连续输错 5 次不锁定。
  - **方案**：将失败计数、记录与登录成功后清理下沉到 `SECURITY DEFINER` RPC（避免前端可任意删记录或恶意给他人塞失败次数）。
  - **验收**：同一账号 10 分钟内连续输错 5 次被服务端拦截锁定，10 分钟后或登录成功后解除。

- [x] ~~**[P0-05] 修复 `audit_log` 被 revoke 导致审计页报错与前端写入丢失**~~（2026-12-07 / 新增 `write_audit_log` 与 `list_audit_log` RPC，替换 `layout.js`/`admin.html`/`events.html` 全站直连）
  - **位置**：`supabase/install.sql:1721`、`admin.html:1485`、`js/layout.js:1543, 1586`、`events.html:847, 1109`
  - **现状**：`revoke all on public.audit_log` 后，`admin.html` 直接 `select` 永远报错并误导提示「审计表未就绪」；前端所有 `writeAudit()` 静默丢弃。
  - **方案**：新增 `list_audit_log(...)`（仅管理员可查，支持 action/时间/分页筛选）与 `write_audit_log(...)` RPC，替换全站直查直写。
  - **验收**：管理员在后台审计 Tab 可正常查看分页日志与筛选；关键操作均稳定落库。

- [x] ~~**[P0-06] 修复商城兑换双重扣分、退款被再扣及跨页余额口径不一致**~~（2026-12-07 / 统一口径 `100 - staked + winnings + ledgerNet`，移除 `recalc_balance` 与 `recalcBalanceClient` 重复扣 `goods_redemptions`，`index.html` 补齐 `points_ledger`）
  - **位置**：`supabase/install.sql:488-490, 999-1002, 1037, 1432-1438`、`js/layout.js:463-505`、`betting.html:498`、`index.html:256`
  - **现状**：
    - `redeem_goods` 同时写入 `goods_redemptions (cost)` 与 `points_ledger (delta = -cost, source = 'shop')`；
    - `recalc_balance` 与 `recalcBalanceClient` 同时 `+ v_ledger - v_redeem`，导致每笔兑换扣 `2 × cost`；
    - `refund_redemption` 往 `points_ledger` 补 `+cost` 但保留 `goods_redemptions`（`status = 'refunded'`），重算时仍被扣除；
    - `betting.html:498` 未减 `goods_redemptions`，`index.html:256` 兜底公式未算 `points_ledger`。
  - **方案**：明确唯一权威口径（建议以 `points_ledger` 统一承载商城扣款与退款，**`recalc_balance` 不再重复减 `goods_redemptions`**；若兼容无 `shop` 流水的历史旧兑换记录，仅对无对应流水的 `status <> 'refunded'` 记录扣减），并统一 `js/layout.js`、`betting.html`、`index.html` 全部走同一公式。
  - **验收**：初始 100 分 → 兑 60 分 → 余额 40 → 调 `recalc_balance` 仍为 40 → 退款 60 → 余额 100 → 调 `recalc_balance` 仍为 100；首页/竞猜/商城/后台四页显示完全一致。

- [x] ~~**[P0-07] 修复 5 段战绩（含首杀 FB）在 4 个数据页被整图丢弃**~~（2026-12-07 / 已抽 `HWLayout.parsePlayerData` 统一替换全站 8 处解析并修正 `seed.sql`）
  - **位置**：`manage.html:1091-1095`、`matches.html:259, 417`、`players.html:313`、`schedule.html:491`、`summary.html:311, 629`、`supabase/seed.sql:542`
  - **现状**：录入首杀后写入 `acs/k/d/a/fb`（5 段），但上述 6 处写死 `length !== 4` 直接 `continue`，导致该选手整张图的数据从 4 个页面消失。
  - **方案**：在 `js/layout.js` 抽统一解析函数 `parsePlayerData(raw)`（兼容 4 段及 5+ 段，`parts.length < 4 || parts.slice(0, 4).some(isNaN)`），替换全站 8 处手写 `split('/')`；顺便修正 `seed.sql:542` 明显偏低的测试 ACS（`'24/18/12/3/1'` → 合理值如 `'240/18/12/3/4'`）。
  - **验收**：填了首杀的比赛在 `matches / players / schedule / summary / player / betting` 全部正常计入且数值一致。

- [x] ~~**[P0-08] 修复 `schedule.html` 任意游客自动写库 & 写死覆盖 `s6_match_schedule`**~~（2026-12-07 / `autoSubmitDeterminedMatches` 加 `isAdminRole()` 门禁，全文件改 `seasonTable(...)` 动态表名）
  - **位置**：`schedule.html:503, 580, 651, 1451, 1462`
  - **现状**：`autoSubmitDeterminedMatches()` 在每次页面加载时无条件执行（无 `isAdminRole()` 校验），且第 580、1451、1462 行硬编码 `s6_match_schedule`；游客看 S5 赛程会把 S5 晋级对阵覆写进 S6。
  - **方案**：
    1. `autoSubmitDeterminedMatches()` 仅在 `isAdminRole()`（或活动组织者）时执行，或改为显式按钮触发；
    2. 全文件表名改由当前赛季动态计算（`scheduleTable = currentSeason + '_match_schedule'`）。
  - **验收**：未登录/普通用户打开任意赛季赛程页零写库请求；管理员在 S5/S6/S7 提交赛程只写对应赛季表。

- [x] ~~**[P0-09] 修复 `HWLayout.exportCsv` 双重转义导致 CSV 乱码与单行损坏**~~（2026-12-07 / 修正 `\ufeff` 与 `\r\n`、统一 `csvCell` 防公式注入并释放 ObjectURL）
  - **位置**：`js/layout.js:575-588, 1624-1638`、`players.html:444`、`shop.html:808`
  - **现状**：`exportCsv` 写成 `'\\ufeff' + lines.join('\\r\\n')`，导出内容开头为字面量 `\ufeff`，所有行粘成一行。
  - **方案**：改为 `'\ufeff' + lines.join('\r\n')`（或与 `downloadCsv` 合并为一处实现），并释放 `URL.revokeObjectURL`、对以 `= + - @ \t \r` 开头的单元格做防 CSV 公式注入转义。
  - **验收**：`players.html` 与 `shop.html` 导出的 CSV 在 Excel / WPS / 文本编辑器中换行正常、中文无乱码。

---

## 二、主键与 Game ID 混用（数据一致性）

- [x] ~~**[DATA-01] 修复 `resyncPlayers` 用自增主键覆盖 `*_player_stats.game_id`**~~（2026-12-07 / 同步时保留已有 `game_id`，不再写入自增主键 `x.id`）
  - **位置**：`manage.html:1280-1302`（重点第 `1291` 行）
  - **现状**：点击「重新同步选手页」把 `s6_player_ids.id`（整数如 `'1'`）写入 `s6_player_stats.game_id`，覆盖真实 Riot ID（如 `TESTER#001`），直接破坏队长识别和队长转让。
  - **方案**：同步时保留已有的 `s6_player_stats.game_id`（若 `*_player_ids` 后续新增 `game_id` 列则读该列），绝不把整数主键 `x.id` 写入 `game_id`。
  - **验收**：执行「重新同步选手页」后，所有选手的 `TESTER#001` 类 Riot ID 完好无损。

- [x] ~~**[DATA-02] 修复 `draft.html` 同步 `*_player_ids` 向自增 `id` 列写入字符串**~~（2026-12-07 / `upsert` 移除 `id` 列，仅在 `*_player_stats` 写 `game_id`）
  - **位置**：`draft.html:1289-1290`、`supabase/install.sql:587`
  - **现状**：`upsert({ name, id: gid, team, group })` 把字符串 `game_id` 塞进 `bigint generated always as identity`，必报 `428C9 / 22P02` 且被 `catch` 吞掉。
  - **方案**：`upsert` `*_player_ids` 时去掉 `id` 字段（仅写 `name / team / group`；若新增 `game_id` 列则写 `game_id`）。
  - **验收**：分队提交后 `*_player_ids` 与 `*_player_stats` 均同步成功，无控制台警告。

- [x] ~~**[DATA-03] 修复 `manage.html` 成员维护把自增主键 `id` 当可编辑字段提交**~~（2026-12-07 / `id` 存只读 `data-pk`，编辑列改为 `game_id` 并同步 `*_player_stats`，保存不再写 `id`）
  - **位置**：`manage.html:1207, 1255`
  - **现状**：表格将 `id` 渲染为可编辑 `<input data-col="id">`，保存时 `upsert` 带入 `id` 触发 Postgres `GENERATED ALWAYS` 报错。
  - **方案**：将数据库主键 `id` 设为只读/隐藏（`data-pk`），区分「数据库编号」与「游戏 ID（Riot ID，如 `Name#Tag`）」，新增/更新时不向 `id` 列传值。
  - **验收**：在「成员维护」新增、编辑老选手队伍/头像/荣誉均可正常保存。

- [x] ~~**[DATA-04] 修复 `players.html` 漏选 `player_name` 且主键与 `game_id` 错配**~~（2026-12-07 / 补选 `player_name`，按姓名/`gidLabel`/`gid` 正确映射 `role`，搜索兼容 `gidLabel`）
  - **位置**：`players.html:258, 323-328, 346`
  - **现状**：查询 `*_player_stats` 只 `select('game_id, role')` 漏了 `player_name`，导致 `gameIdByRowKey` 恒为空；第 346 行用整数 `row.gid` 查以 Riot ID 为键的 `roleByGid`，丢失角色标识。
  - **方案**：改为 `.select('player_name, game_id, role')`，按 `player_name`（及 `game_id` 兜底）正确映射显示用 Riot ID 与 `role`。
  - **验收**：全站选手页「游戏 ID」列显示真实 `Name#Tag`，队长角色徽章正常展示。

- [x] ~~**[DATA-05] 修复 `resolveMyTeams` 与多页直接把整数主键当「选手 ID」展示**~~（2026-12-07 / `manage`/`schedule`/`betting`/`team` 联合 `*_player_stats` 匹配并展示真实 Riot ID，`betting` 弹窗补 HTML 转义）
  - **位置**：`manage.html:1576`、`schedule.html:1488`、`betting.html:885`、`team.html:115`
  - **现状**：`manage.html:1576` 用 `String(x.id) === String(u.game_id)` 永远不命中；其余 3 页把数据库主键 `p.id`（如 `12`）直接显示在「选手 ID」位置。
  - **方案**：统一联合 `*_player_stats`（或给 `*_player_ids` 补充 `game_id` 列并回填）获取真实 Riot ID 用于匹配与展示。
  - **验收**：`schedule` 弹窗、`betting` 阵容弹窗、`team` 花名册均显示真实 Riot ID；改过昵称但绑定了正确 `game_id` 的选手能在 `manage.html` 正确认领本队比赛。

---

## 三、安全与权限漏洞

- [x] ~~**[SEC-01] 封死 `set_password_hash` RPC 零鉴权改任意人密码**~~（2026-12-07 / 删除旧版 2 参数重载；新 `set_password_hash` 强制校验旧凭据 `p_old_proof` 或管理员服务端 `p_session_token`，改密后吊销旧会话）
  - **位置**：`supabase/install.sql:1639-1668, 1713`、`js/auth.js:175, 484, 510`
  - **现状**：任何匿名者只需调用 `rpc('set_password_hash', { p_user_id: <超管id>, p_new_hash: 'pbkdf2$...' })` 即可接管任意账号。
  - **方案**：在未迁 Supabase Auth 前，拆分为受控入口或至少收回 `anon` 无条件写他人密码权限（改密校验旧密文/服务端会话 token，管理员重置校验服务端签发会话而非明文 `p_user_id`）；根本方案见 `[ENG-01]`。
  - **验收**：匿名请求无法修改他人密码哈希。

- [x] ~~**[SEC-02] 收回 `anon` 读取 `site_users.password` 哈希，修复 `ownCredentialHash` 绕过与 RPC 伪造 `p_operator_id`**~~（2026-12-07 / 列级 `SELECT` 隐藏 `password`；新增 `user_sessions`、`get_login_challenge`、`verify_user_login`、`verify_own_credential`；全部 12 个敏感 RPC 统一校验 `_check_session`）
  - **位置**：`supabase/install.sql:898-931, 1240-1477, 1616`、`js/auth.js:436-447`
  - **现状**：`site_users` 全列对 `anon` 可 `SELECT`，导致 `generate_admin_code` / `revoke_admin_code` 依赖的 `p_operator_hash` 可直接查表窃取；`set_user_role`、`adjust_points`、`refund_redemption`、`create_season_tables`、`list_admin_codes`、`restore_admin_code`、`redeem_goods` 仅信传入的 `p_operator_id` / `p_user_id`。
  - **方案**：用列级 `SELECT` 授权或安全视图隐藏 `password` 列，并将高危 RPC 统一绑定服务端可验证会话（长期与 `[ENG-01]` Supabase Auth `auth.uid()` 合并）。
  - **验收**：`anon` 执行 `select password from site_users` 返回权限拒绝；伪造 `p_operator_id` 调管理 RPC 被拒。

- [x] ~~**[SEC-03] 修复临时管理员口令前后割裂 & `localStorage.hw_admin_until` 伪造**~~（2026-12-07 / `redeem_admin_code` 写服务端 `site_users.temp_admin_until`（15 分钟），管理 RPC 认 `_is_effective_admin`，前端不再读取 `localStorage.hw_admin_until`）
  - **位置**：`js/layout.js:19, 781-802, 1335-1339, 1561-1579`、`supabase/install.sql:1283-1313`
  - **现状**：合法兑换一次性口令后只写本地 `localStorage.hw_admin_until`，不授予服务端临时管理员状态，调用 RPC 全被拒；反之任意用户在控制台改 `localStorage` 即可解锁管理界面。
  - **方案**：`redeem_admin_code` 在服务端记录有时效的临时提权会话（如 `temp_admin_until` / session token），管理 RPC 同时认 `role in ('admin','superadmin')` 或未过期的服务端临时授权；前端仅做展示同步，不把 `localStorage` 当权威。
  - **验收**：兑换有效口令后 15 分钟内可真正完成管理 RPC 操作，过期自动失效；手动改 `localStorage` 无法通过服务端校验。

- [x] ~~**[SEC-04] 修复 `manage.html` `resolveMyTeams` 漏按当前用户过滤 `event_captains`**~~（2026-12-07 / 按当前用户 `user_id`/`game_id`/名称过滤 `event_captains`，并为 `event_captains` 幂等补 `user_id` 列）
  - **位置**：`manage.html:1581-1595`
  - **现状**：未入队用户走 `event_captains` 兜底时，把该活动**所有队长**的队伍都算成了自己的 `myTeams`。
  - **方案**：先过滤 `event_captains` 中与当前用户 `u`（`user_id` / `game_id`）匹配的行，再反查对应队伍。
  - **验收**：未参赛/未入队的普通登录用户打开 `manage.html` 时 `myTeams` 为空，无法编辑任何队伍比赛。

- [x] ~~**[SEC-05] 为 `manage.html`「成员维护」「导入 / 工具」补齐 UI 隐藏与权限校验**~~（2026-12-07 / 按角色隐藏页签，`saveIds`/`deleteId`/`resyncPlayers`/`doImport`/`undoBatch`/`tm-rename`/`tm-transfer`/`decideTransfer` 全加权限校验，队长限本队）
  - **位置**：`manage.html:222-223, 1244, 1261, 1381, 1450, 1471-1521`
  - **现状**：两个 Tab 对所有登录用户可见可点，普通观众可删花名册、改任意队名、转让任意队长、撤销 CSV 导入批次。
  - **方案**：按 `perms.caps`（`members.manage` / `event.manage`）控制 Tab 可见性，并在 `saveIds`、`deleteId`、`resyncPlayers`、`doImport`、`undoBatch`、`tm-rename`、`tm-transfer`、`decideTransfer` 入口全部加权限校验（队长仅限操作本队）。
  - **验收**：普通队员/观众看不到管理 Tab，直接触发函数也会被拦截。

- [x] ~~**[SEC-06] 禁止通过自助修改 `nickname` 冒充队长权限**~~（2026-12-07 / 为 `s5/s6_player_stats` 幂等补 `user_id`；`layout.js` 与 `manage.html` 队长判定改为严格匹配 `user_id` 或唯一 `game_id`）
  - **位置**：`js/layout.js:893-895, 906-908`
  - **现状**：`u.nickname === p.player_name` 即可获得 `isCaptain` / `isEventCaptain`，而 `nickname` 可随意修改且无唯一约束。
  - **方案**：优先按不可伪造的 `user_id`（给 `*_player_stats` / `event_captains` 补 `user_id` 列）或经管理员核验绑定的唯一 `game_id` 判定队长；移除用可自由修改的 `nickname` 做鉴权。
  - **验收**：普通用户将昵称改成某队长真名后，不再获得分队/录赛果确认权限。

- [x] ~~**[SEC-07] 为 `lottery.html` 抽奖与提交结果增加权限门禁**~~（2026-12-07 / 接入 `HWLayout.access`，普通用户只读公示，仅管理员/组织者可抽奖与提交）
  - **位置**：`lottery.html:643-690`
  - **现状**：仅检查 `HWAuth.isLoggedIn()`，任意普通登录用户都能自选种子试抽并提交官方中奖记录。
  - **方案**：接入 `HWLayout.access(season, ev)`，仅 `isAdmin || isOrganizer` 可执行正式抽奖与提交（普通用户可保留只读公示视图，或加「本地试玩不入库」标签）。
  - **验收**：普通用户打开抽奖页只能查看历史公示，无法写入 `event_lottery_results`。

- [x] ~~**[SEC-08] 加固竞猜下单 `place_bet` 并新增服务端撤注 RPC**~~（2026-12-07 / `place_bet` 锁行校验封禁/队名/余额并扣分，新增 `cancel_bet` RPC 并收回 `s5/s6_bet_bets` 直接 DELETE 权限）
  - **位置**：`supabase/install.sql:1480-1514`、`betting.html:833, 991`
  - **现状**：`place_bet` 不校验余额、不扣减余额、不校验 `p_predicted_winner` 属于 `team_a/team_b`、未对用户行加锁；撤注是前端直删 `delete().eq('id', betId)`，无时间锁与归属校验。
  - **方案**：
    1. `place_bet` 内部锁用户行（`FOR UPDATE`），校验 `p_predicted_winner in (team_a, team_b)`、余额足够（含全局/活动封禁检查），原子扣减并写流水或重算；
    2. 新增 `cancel_bet(p_user_id, p_season, p_bet_id)` RPC，服务端校验归属、未开赛、未锁组、未结算后原子删单并退还积分，收回 `*_bet_bets` 直接 `DELETE` 权限。
  - **验收**：无法超额下注、无法投给不存在的队名、开赛后调用接口撤注被服务端拒绝。

- [x] ~~**[SEC-09] 评论区改为账号 `user_id` 鉴权，移除公网 IP 判定并防刷评分**~~（2026-12-07 / 移除 `ipify.org`，`s6_comments` 补 `user_id` 列，登录鉴权+本人/管理员删评+同人同选手主评分去重更新）
  - **位置**：`player.html:320-324, 357, 415-445`、`supabase/install.sql`（`s6_comments` 表）
  - **现状**：依赖 `https://api64.ipify.org` 获取 IP；公司内网同事同出口 IP 可互删评论；外网不通返回 `null` 时 `null === null` 导致全员显示删除按钮且阻塞评论加载；评分无需登录可无限刷。
  - **方案**：移除 `ipify.org` 请求；`s6_comments` 增加 `user_id` 列，要求登录后评论/评分；仅本人（`comment.user_id === session.id`）或管理员可删除；限制同一账号对同一选手仅保留 1 条主评分（支持修改）。
  - **验收**：离线/内网环境评论秒加载；同事之间不能互删评论；同一账号不能重复刷评分。

- [x] ~~**[SEC-10] 其他安全细节收尾**~~（2026-12-07 / `auth.js` 写缓存脱敏 `password`、`betting`/`draft` HTML 转义、`guard_event_registration` 候补顺位修正、`redeem_goods` `search_path`、`s5_betting_groups` RLS、`changeGameId` `ilike` 查重）
  - **位置**：
    - `js/auth.js:466, 518`（`updateProfile` / `changePassword` 写 `localStorage` 前漏 `delete pub.password`）
    - `betting.html:908, 925, 1039, 1069`（及 `draft.html`、`schedule.html` 等 `innerHTML` 未转义字段）
    - `supabase/install.sql:1770-1772`（`guard_event_registration` 候补分支早于状态/截止校验）
    - `supabase/install.sql:461`（`redeem_goods` 漏 `set search_path = public`）
    - `supabase/install.sql:1116`（`s5_betting_groups` 未 `enable row level security`）
    - `js/layout.js:1525`（`changeGameId` 用大小写敏感 `.eq()` 查重）
  - **方案**：逐条修复（`auth.js` 复用 `saveSession` 脱敏逻辑；模板插值统一经 `esc()`；候补仅允许 `registration/closed` 且未取消/未结束/未草稿的活动；补 `search_path` 与 RLS；查重改 `.ilike()` 或小写唯一索引）。
  - **验收**：`localStorage.hw_session` 任何操作后都不含 `password` 字段；含 `<img src=x onerror=alert(1)>` 的昵称/队名不弹窗；已结束/已取消活动插 `waitlist` 被触发器拦截。

---

## 四、无畏契约（Valorant）专项修正

- [x] ~~**[VAL-01] 补充新英雄「遐思」**~~（2026-12-07 / 已在 `js/layout.js` `VALORANT_AGENTS` 与 `manage.html` 补入，共 30 名）
  - **位置**：`manage.html:333`（`CHARS` 数组；全仓检索确认目前仅此一处维护完整英雄列表，共 29 名）
  - **现状**：`CHARS` 缺少新英雄 **「遐思」**，录赛果下拉框无法选择。
  - **方案**：在 `manage.html:333` 的 `CHARS` 中补入 `'遐思'`（扩充至 30 名）；建议同步抽离为 `js/layout.js` 的公共常量（如 `HWLayout.VALORANT_AGENTS` / `VALORANT_MAPS`），便于后续多页（地图池、定位统计、BP 工具）复用。
  - **验收**：`manage.html` 逐图录入的英雄选择器中可选中「遐思」，保存后在 `matches.html` / `player.html` 正常展示与统计。

- [x] ~~**[VAL-02] 修正地图名错别字：`幽邃地库` → `幽邃地窟`**~~（2026-12-07 / 已修正 `VALORANT_MAPS`、`manage.html` 录入/导入/回显及 `install.sql` 5.9 幂等迁移）
  - **位置**：`manage.html:332`（`MAPS` 数组）
  - **现状**：Abyss 国服官方译名为 **「幽邃地窟」**，当前错写成 `'幽邃地库'`，容易与 CSV 导入数据分裂成两张图。
  - **方案**：修正 `MAPS` 数组为 `'幽邃地窟'`，并在 `supabase/install.sql`（或一次性迁移 SQL）中补 `update s6_matches / s5_matches set map = '幽邃地窟' where map = '幽邃地库'`。
  - **验收**：下拉框与历史数据统一为「幽邃地窟」。

- [x] ~~**[VAL-03] 修复首杀（FB/FK）校验逻辑（按回合而非按图）**~~（2026-12-07 / 已改为非负整数、`fb <= kills`、全图总和 `<= 总回合数`）
  - **位置**：`manage.html:999-1005`
  - **现状**：校验写死 `fbN > 1` 就报警「一张图只有一个首杀」，这是 MOBA 逻辑；无畏契约每回合都有一次首杀，单图 20+ 回合决斗位拿 4~8 个首杀完全正常；且注释写了「不能超过击杀数」但代码未实现。
  - **方案**：改为：
    - `fbN` 须为非负整数；
    - `fbN > kills` 提示异常（首杀数不可能超过总击杀数）；
    - 同图双方 10 人首杀之和 `> (score_a + score_b)` 时提示异常（总首杀数不可能超过总回合数）。
  - **验收**：录入 `13:9` 比赛中某选手 `kills=22, fb=6` 不再误报；录入 `kills=5, fb=6` 或全图首杀总和 `25 > 22` 时正确提示。

- [x] ~~**[VAL-04] 修正国服段位软校验与术语细节**~~（2026-12-07 / 全站段位统一为国服描述 `赋能战魂/神话/超凡/钻石/铂金/黄金/白银/青铜/黑铁/未定级`，新增 `parseRank/normalizeRankCN/isRankInverted`、`register.html` datalist、位置 `哨卫` 兼容旧值、`review/draft/seed/install.sql` 归一化）
  - **位置**：`register.html:104, 107, 246-265`
  - **现状**：
    - `RANK_ORDER` 缺少国服最高段位 **「赋能战魂 / 无畏战魂」**（仅写了台服/国际服 `'辐能'`）；
    - 同义段位被排成不同高低档：`不朽` > `神话`、`白金` > `铂金`、`青铜` > `黄铜`；
    - 不支持罗马数字 `Ⅰ/Ⅱ/Ⅲ` 或中文数字 `一/二/三`；
    - 顺带统一第 `104` 行 `'哨位'` vs `'哨卫'`（注意兼容历史已存报名数据）与第 `107` 行占位符示例（如 `神话 2`）。
  - **方案**：改用「同义词 → 同一大段分值」映射表（赋能/无畏战魂/辐能=9，神话/不朽=8，超凡=7，钻石=6，铂金/白金=5，黄金=4，白银=3，青铜/黄铜=2，黑铁=1），并解析阿拉伯/罗马/中文子段位（1–3）及赋能/神话 RR 分数。
  - **验收**：「当前神话 3 / 历史赋能战魂」「当前不朽 1 / 历史神话 3」「当前白金 2 / 历史铂金 2」均不误报倒挂；「当前超凡 2 / 历史钻石 3」正常黄字提醒。

- [x] ~~**[VAL-05] 补充无畏契约单图比分与加时合法性校验**~~（2026-12-07 / 新增 `isStandardValMapScore` 校验 13 胜与加时差 2、`team_a !== team_b` 及 CSV 缺列保护，修正 `seed.sql` 大比分）
  - **位置**：`manage.html:979-1009, 1349-1359`、`supabase/seed.sql:522`
  - **现状**：手工录赛果与 CSV 导入均允许 `10:5`、`13:13`、`15:14`、`999:0` 及 `team_a === team_b`；`seed.sql:522` 将小图回合分 `13:5` 写入大比分 `s6_match_schedule`。
  - **方案**：
    - 校验 `team_a !== team_b`；
    - 单图常规胜负：`max === 13 && min <= 11`；
    - 加时胜负：`max >= 14 && (max - min) === 2`（软提示，兼容弃权/特殊平局赛制如 `12:12` 或 `13:13` 协议平局）；
    - 清理 `seed.sql` 中 `score_a/score_b` 口径。
  - **验收**：异常比分（如 `10:5`、`15:14`）有明确确认提示，正常 `13:9`、`14:12`、`18:16` 零干扰。

- [x] ~~**[VAL-06] 优化场均 ACS 统计口径（回合加权）**~~（2026-12-07 / `players.html`、`summary.html`、`player.html`、`betting.html`、`schedule.html` 全部改为按回合加权平均 ACS，无回合比分时自动退回按图平均并标注口径提示）
  - **位置**：`players.html:306-318`、`summary.html:310-330, 590-640`、`player.html`、`schedule.html:490`、`betting.html:622`
  - **现状**：目前为按图算术平均（`sum(acs) / mapCount`），13:0 与 18:16 权重相同。
  - **方案**：改为按回合加权平均（`sum(acs * mapRounds) / totalRounds`，若 `mapRounds === 0` 则退回按图平均），并在表头 Tooltip 注明统计口径。
  - **验收**：多页场均 ACS 数值完全一致，且长加时对局权重更符合 VLR / 官方口径。

- [x] ~~**[VAL-07] 完善战队页 `team.html` 赛果口径与对局信息**~~（2026-12-07 / 区分大场 胜-负（赛程）与小图 胜-负/回合净胜（单图），过滤待确认/驳回场次，近期记录补地图徽章、我方英雄阵容与 `matches.html` 详情链接）
  - **位置**：`team.html:88-145`
  - **现状**：将 `*_matches`（单图）直接标为「X 场比赛」，混淆小图与大场胜负；近期记录缺少地图名、英雄阵容及比赛详情链接。
  - **方案**：分别展示「大场 胜-负（来自 `*_match_schedule`）」与「小图 胜-负 & 回合得失差（来自 `*_matches`）」；近期列表补充地图徽章、英雄阵容并支持跳转 `matches.html`。
  - **验收**：战队页一眼可区分大场战绩、小图战绩、净胜回合与每图详情。

---

## 五、“看起来做了，但没用 / 半成品”功能闭环

- [x] ~~**[HALF-01] 全站去除 `s5` / `s6` 硬编码，让「新建赛季（S7+）」真正可用**~~（2026-12-07 / `layout.js` 新增 `validSeasonKey`/`seasonTable`/`getSeasonKeys` 并贯通全站页面；`recalc_balance` 与客户端兜底/赛后重算均动态遍历 `seasons` 表）
  - **位置**：`manage.html:359`、`betting.html:324, 413, 433, 443, 657`、`matches.html:189-190`、`schedule.html:580, 616-618, 1451, 1462, 1548`、`summary.html:565-566`、`team.html:64`、`shop.html:557`、`index.html:225-226, 416-418`、`js/layout.js:468-469, 557-560, 866, 915`、`supabase/install.sql:1008`（`recalc_balance`）
  - **现状**：后台建出 `s7_*` 表后，全站页面依然把非 `s5` 全映射到 `s6_*`，甚至污染 S6 数据。
  - **方案**：在 `js/layout.js` 提供 `validSeasonKey(k)`（校验 `/^s\d{1,3}$/`）与 `seasonTable(k, base)`，结合 `getSeasons()` 动态渲染赛季选择器；`recalc_balance` 与 `recalcAfterScoreChange` 遍历 `seasons` 表汇总所有赛季竞猜。
  - **验收**：后台新建 `s7` 后，建活动、分队、排赛程、录赛果、查数据、竞猜、算余额全链路均读写 `s7_*`，不影响 `s6_*`。

- [x] ~~**[HALF-02] 修复「更换游戏 ID 自动跟随与旧地址跳转」闭环**~~（2026-12-07 / `changeGameId` 取回 `player_key` 正确写 `player_id_aliases` 并同步活跃赛季 `*_player_stats`/`event_captains`；`player.html` 直查未命中时查别名表自动跳转并显示曾用名提示）
  - **位置**：`js/layout.js:1525-1555, 1816`、`supabase/install.sql:742`、`player.html`
  - **现状**：弹窗文案承诺改名后选手页/评论/队长权限自动跟随、旧地址自动跳转；实际未更新 `*_player_stats.game_id`、`player_id_aliases` 插入漏传 `NOT NULL` 的 `player_key` 每次报错被吞、全站无任何页面读别名表。
  - **方案**：`upsert player_identities` 时 `.select('player_key').single()` 拿到 `player_key` 再写 `player_id_aliases`；同步更新当前活跃赛季 `*_player_stats.game_id`；`player.html` 在直查未命中时查 `player_id_aliases` 并自动跳转到新 ID 页面。
  - **验收**：改名后 `player_id_aliases` 正确落库，队长权限不掉，访问旧 ID 选手页自动跳转并提示曾用名。

- [x] ~~**[HALF-03] 补齐登录弹窗「忘记 / 重置密码」入口并统一密码长度提示**~~（2026-12-07 / 登录弹窗新增「忘记 / 重置密码」指引面板并随锁定/错误提示自动展开；`layout.js` 与 `admin.html` 占位符统一改为「至少 6 位」）
  - **位置**：`js/auth.js:340, 350, 495, 535-562`、`js/layout.js:1373, 1802`
  - **现状**：登录报错引导用户点「下方重置密码」，但登录弹窗里根本没有该按钮（`hw-pwd-modal` 仅登录后可用且需原密码）；且 `hw-pwd-new` 占位符写 `至少 4 位`，实际校验 `至少 6 位`。
  - **方案**：统一占位符为 `至少 6 位`；短期在登录弹窗增加「忘记密码 / 重置指引」弹窗（展示联系管理员/自助密保或一次性重置码流程），长期接入邮箱/企微验证码找回。
  - **验收**：被锁账号或输错 3 次的用户按报错提示操作能找到真实可用入口，无死路文案。

- [x] ~~**[HALF-04] 修复归档赛季只读保护被动态逻辑重新解锁**~~（2026-12-07 / `manage.html` 维护 `isSeasonArchived`、`draft.html` 维护 `__hwDraftArchived`，所有动态刷新与提交入口统一拦死）
  - **位置**：`manage.html:1364, 1656-1671`、`draft.html:450-452, 1194`
  - **现状**：仅在启动时给当时存在的按钮加 `disabled`，后续 CSV 预检、展开赛果编辑器、分队 `updateControls()` 都会重新启用按钮，且改名/转让/撤销/抽签按钮完全未禁。
  - **方案**：维护页面级 `isSeasonArchived` 状态，所有写操作按钮渲染、状态更新（`updateControls` / `csv-precheck` / `wireEditor`）与提交函数入口统一判断 `if (isSeasonArchived) return;`。
  - **验收**：归档赛季下任何录入、导入、撤销、改名、转让、抽签、提交按钮均不可用且无法提交。

- [x] ~~**[HALF-05] 修复活动队长被锁在分队页门外**~~（2026-12-07 / `draft.html` 改调 `HWLayout.can(perms, 'draft.manage')` 放行 `isEventCaptain` 并更新门禁文案）
  - **位置**：`draft.html:460, 475`
  - **现状**：门禁写成 `perms.isAdmin || perms.isCaptain || perms.isOrganizer`，漏了 `perms.isEventCaptain`；开赛前任命的活动队长进不去分队页。
  - **方案**：统一改为 `HWLayout.can(perms, 'draft.manage')`（内部已包含 `isEventCaptain`），并更新锁定提示文案。
  - **验收**：通过 `events.html` 添加到 `event_captains` 的新赛季队长可正常进入 `draft.html?event=<id>`。

- [x] ~~**[HALF-06] 修复分队页 `draft.html` 旧表缺字段、跨赛季共用与赛季参数丢失**~~（2026-12-07 / `install.sql` 幂等补齐 `hw_score/rank_tier/player_role/acs/kda/adr/kast/user_id`；`draft.html` 从 `boundEvent` 解析赛季按 `{season}_player_stats` 隔离（S6 兼容旧表），新增可配置每队人数上限 `#team-cap-input`）
  - **位置**：`draft.html:885, 1138, 1204, 1262, 1278`、`supabase/install.sql:618-627`
  - **现状**：Pane 2 读写无前缀的 `player_stats` / `player_ids` 导致多赛季互相覆盖；`install.sql` 建表缺 `hw_score / rank_tier / player_role / acs / kda / adr / kast`；从 `?event=xx` 进入时无 `?season=` 参数一律回落 `s6`。
  - **方案**：补齐 `player_stats` 缺失列（或直接迁到 `{season}_player_stats`）；从已解析的 `boundEvent` 取 `season` 而非仅读 `?season=`；同时为 `draft.html` 抽签提供 5 人首发 + 替补人数可配置（替代写死 `>= 6`）。
  - **验收**：新库分队卡片正常显示段位/位置/ACS/KDA/ADR/KAST/华为分；S5/S6/S7 分队互不干扰。

- [x] ~~**[HALF-07] 补齐 3 处半成品 UI（赔率图 / 战队页赛季切换 / 竞猜登录弹窗）**~~（2026-12-07 / 赔率图升级双队曲线 + 坐标刻度 + 时间轴 + 悬停 Tooltip + 撤注写快照；`team.html` 新增动态赛季切换下拉；`betting.html` 移除旧 `#login-modal` 统一调 `HWAuth.openModal`）
  - **位置**：`betting.html:225, 329, 711-736, 741, 991`、`team.html:25-35, 64`
  - **现状**：赔率走势图无坐标轴刻度/时间轴/Tooltip/B队线且撤注不写快照；`team.html` 缺赛季切换 UI；`betting.html` 保留独立旧登录弹窗。
  - **方案**：赔率图改用 Chart.js 或补齐双队曲线 + 起止/最值刻度 + Hover 提示 + 撤注写快照；`team.html` 加动态赛季下拉切换；`betting.html` 移除旧 `#login-modal`，统一调 `HWAuth.openModal({ stay: true })`。
  - **验收**：三处交互与主站风格一致、信息可读完整。

- [x] ~~**[HALF-08] 修复 `game.html` 动画变量未定义与外链立绘防盗链风险**~~（2026-12-07 / 引入 `css/theme.css`、补 `<meta name="referrer" content="no-referrer">` 及立绘 `referrerpolicy`/`onerror` 兜底）
  - **位置**：`game.html:8-445, 492-553`
  - **现状**：未引入 `css/theme.css`，但 10+ 处引用 `--t-panel / --t-swap / --t-hover / --ease-out / --ease-standard / --ease-settle`，动画与过渡全部失效；角色立绘直接外链 `storage.moegirl.org.cn` 易 403。
  - **方案**：在 `game.html` 的 `:root` 补齐 motion token（或按需引入精简 token / `theme.css`）；为立绘加 `referrerpolicy="no-referrer"` + `onerror` 兜底占位，或托管至自有存储桶/静态资源目录。
  - **验收**：`game.html` 过场、选项、计分板动画流畅播放，无破图。

---

## 六、业务逻辑、数据口径与交互 Bug

- [x] ~~**[BIZ-01] 修复抽奖转盘提前剧透 & 漏按 `event_id` 过滤 & 跨轮次防重**~~（2026-12-07 / 滚动期不再剧透姓名、按 `event_id` 隔离同季活动、新增默认勾选的「排除本活动历史已中奖者」）
  - **位置**：`lottery.html:565, 600-601, 649`
  - **现状**：动画未结束就先显示「`{中奖者}` 即将揭晓」；拉 `*_matches` 未按 `event_id` 过滤导致同赛季多活动混池；只去重当前未提交轮次，不排除历史已中奖者。
  - **方案**：滚动期间只显示「正在抽取第 X 位…」；落停回调后再揭晓姓名；按 `event_id` 过滤（兼容无 `event_id` 旧数据）；新增「排除本活动历史已中奖者」勾选开关（默认勾选）。
  - **验收**：转盘停稳前不剧透姓名；同赛季多活动名单互不串池；勾选防重后不会重复中奖。

- [x] ~~**[BIZ-02] 修复竞猜预计赢利公式失真与文案矛盾**~~（2026-12-07 / `wPool` 计入待下单 `amt`，明确展示净赚、总返还与预计赔率并标注以封盘奖池为准）
  - **位置**：`betting.html:775-781, 1032`
  - **现状**：预览赔率分母 `wPool` 未计入当前待下单的 `amt`，且将「含本金总返还 `amt + profit`」写成「预计赢利 `+win`」，与历史记录列的「净盈利 `+profit`」矛盾。
  - **方案**：`wPool = (onA ? pA : pB) + amt`，同时展示 `预计净赚 +${profit}（总返还 ${amt + profit}，预计赔率 ${odds}x）`，并提示“最终以封盘奖池为准”。
  - **验收**：0:0 奖池预览下注 100 分，显示净赚 `+50`、总返还 `150`、与实际结算完全一致。

- [x] ~~**[BIZ-03] 修复撤注后靠队名字符串反查比赛在二番战时错位**~~（2026-12-07 / 改用 `betModal.dataset.matchId` 精确刷新，顺带修正 `showHistory` `new Date(a,b)` 排序笔误）
  - **位置**：`betting.html:998`
  - **现状**：用 `${m.team_a} vs ${m.team_b} === betModalHeader.textContent` 查 `matchId`，两队同赛季多次交手时会刷错场次。
  - **方案**：打开弹窗时在 `betModal.dataset.matchId` 保存精确 `match.id`，撤注后直接按 ID 刷新。
  - **验收**：同对阵两场比赛分别下注/撤注，列表刷新精准无串场。

- [x] ~~**[BIZ-04] 修复队伍改名不同步 `*_bet_bets.predicted_winner`**~~（2026-12-07 / 改名时同步更新未结算赛程（含 `0:0` 旧行）及对应 `*_bet_bets.predicted_winner`）
  - **位置**：`manage.html:1495-1496`
  - **现状**：改名只更新了未开打赛程的 `team_a/team_b`，未同步已存在的竞猜 `predicted_winner`，导致赛前押注该队的玩家结算时全员判输。
  - **方案**：改名时查出受影响的未结算 `match_id` 列表，同步更新 `*_bet_bets` 中 `predicted_winner = oldName` → `newName`（并兼容 `0:0` 未开赛场次，见 `[BIZ-07]`）。
  - **验收**：下注 A 队 → A 队改名为 A' 队 → A' 队获胜 → 押注玩家正常派彩。

- [x] ~~**[BIZ-05] 修复 `initTeamMgmt` 改名后重复绑定事件监听器**~~（2026-12-07 / 拆出 `refreshTeamMgmtOptions()` 与 `_wired` 一次性绑定）
  - **位置**：`manage.html:1471-1505`（重点第 `1500` 行）
  - **现状**：改名成功后再次调用 `initTeamMgmt()`，重复给 `change` / `tm-rename` / `tm-transfer` 绑 `addEventListener`，第 N 次操作触发多次弹窗与写库。
  - **方案**：拆分「刷新队伍下拉选项 `refreshTeamMgmtOptions()`」与「一次性事件绑定（`_wired` 标记）」。
  - **验收**：连续改名 3 次，每次仅弹 1 个确认框、发 1 组请求。

- [x] ~~**[BIZ-06] 修复 CSV 批量导入的 5 个缺陷**~~（2026-12-07 / 优先匹配更新未结算已有赛程；已确认导入后调用 `recalcAfterScoreChange`；撤销保留已确认赛程对应逐图；缺列短行校验与可读行号报错；赛季正则已升至 `/^s\d{1,3}$/i`）
  - **位置**：`manage.html:1349-1465, 1609`
  - **现状**：
    1. 永远新建 `IMP-xxx` 赛程，不匹配已有赛程（原有竞猜无法结算）；
    2. 导入已确认赛果后未调用 `HWLayout.recalcAfterScoreChange()`；
    3. 撤销批次会删光所有逐图行，即使对应赛程因 `confirmed` 被保留；
    4. CSV 缺列短行 `r[idx[...]].trim()` 抛 `TypeError`；
    5. 第 `1609` 行正则 `/^s\d$/i` 仅支持个位数赛季（S10 失效）。
  - **方案**：逐一修复：优先按 `(group, team_a, team_b, 未结算)` 匹配更新已有赛程；确认导入后触发余额重算；撤销时跳过保留的已确认赛程对应逐图；单元格取值 `(r[idx[k]] || '').trim()`；正则改为 `/^s\d{1,3}$/i`。
  - **验收**：导入缺列 CSV 给出可读行号报错；导入匹配已有赛程后竞猜自动结算；撤销不留孤儿数据。

- [x] ~~**[BIZ-07] 统一未开打 `0:0` 赛程判定**~~（2026-12-07 / `schedule.html` 自动生成赛程默认写 `null`，`manage.html` 兼容旧库 `0:0` 无状态无图行判为 `unrecorded`）
  - **位置**：`schedule.html:542`、`manage.html:392, 1495-1496`、`betting.html:516`
  - **现状**：自动生成的季后赛默认写 `score_a: 0, score_b: 0`；`betting.html` 视为未开打，但 `manage.html:392` 判 `!= null` 直接标为「已生效」，改名 `.is('score_a', null)` 也漏掉。
  - **方案**：自动生成赛程默认写 `score_a: null, score_b: null`；同时在 `manage.html` 兼容旧库 `0:0` 且无 `result_status` 且无逐图记录时判定为 `unrecorded`。
  - **验收**：新晋级但未打的淘汰赛在 `schedule / manage / betting` 状态一致显示为未开始/未录入。

- [x] ~~**[BIZ-08] 修复候补用户无撤回按钮 & 截止/开赛后仍可改报名队名**~~（2026-12-07 / `waitlist` 显示「撤回报名」，`saveRegEdit` 按 `evState` 拦截截止/开赛后改队名及结束/取消后修改）
  - **位置**：`register.html:560, 628`
  - **现状**：`mine.status === 'waitlist'` 不显示「撤回报名」按钮；`saveRegEdit()` 不检查 `evState`，活动已截止/进行中/结束后仍可修改队伍。
  - **方案**：`st-cancel` 条件加入 `'waitlist'`；`saveRegEdit()` 校验活动状态，截止后禁止改关键字段（如 `team_name`），结束/取消后禁止修改。
  - **验收**：候补用户可主动退出；活动截止后尝试修改队伍被明确提示拦截。

- [x] ~~**[BIZ-09] 修复登录 / 注册弹窗 3 处交互 Bug**~~（2026-12-07 / 注册失败恢复「注 册」按钮文案、支持 `Esc` 与点遮罩关闭并解绑监听、并发 `openModal` 复用 Promise）
  - **位置**：`js/auth.js:608, 650, 712`
  - **现状**：注册失败时未恢复 `submitBtn.textContent = '注 册'`，按钮卡死在 `处理中...`；弹窗不支持 `Esc` 键或点击遮罩关闭；重复调用 `openModal()` 时返回永不 resolve/reject 的 Promise。
  - **方案**：`catch` 中按当前 `mode` 恢复按钮文案；补充 `Esc` 与遮罩点击关闭（销毁时解绑 `keydown`）；复用进行中的 modal Promise。
  - **验收**：注册失败（如密码 < 6 位、重名）后按钮恢复「注 册」；按 `Esc` 可关闭弹窗。

- [x] ~~**[BIZ-10] 修复全站数据页口径、时区与主题细节**~~（2026-12-07 / `players.html` 过滤 `rejected` 并跨赛季去重合并；`summary.html` 过滤 `pending/rejected`、雷达图适配浅色主题与跨组口径说明；`shop.html` 展示「已退款」徽章；`manage.html` 统一北京时间；`player.html` 举报查重并改用站内弹窗）
  - **位置**：
    - `players.html:271, 338`（漏过滤 `rejected`；「全部赛季」拼接名单漏 `if (seen[gid]) return` 导致跨赛季老选手重复两行）
    - `summary.html:310, 628, 668, 680`（漏过滤 `pending / rejected`；浅色模式雷达图网格 `rgba(255,255,255,0.08)` 看不见；跨组对比百分位按各自组别计算未标注）
    - `shop.html:771`（兑换记录未查 `status`，已退款订单看起来像已完成）
    - `manage.html:368-375, 1393`（手工录赛果用浏览器本地时区，CSV 导入用北京时间 UTC+8）
    - `player.html:386-394`（同一用户可无限重复举报同一评论；使用原生 `window.prompt`）
  - **方案**：按项修复；`summary.html` 雷达图响应 `data-theme="light"` 并在跨组对比时加说明提示（或提供「同池/组内」切换）；`shop.html` 展示「已退款」徽章；`manage.html` 统一 `HWLayout.toBJInputValue / fromBJInputValue`；举报加去重并改用统一弹窗。
  - **验收**：跨赛季切换无重复行；浅色模式下雷达图网格清晰；已退款记录在商城页明确标识；手工与 CSV 时间一致。

---

## 七、新功能开发与体验补充（Valorant 生态 & 运营增强）

- [x] ~~**[FEAT-01] 在线地图 BP（Veto）工具**~~（2026-12-07 / 新增 `veto.html` 支持 BO1/BO3/BO5 Ban-Pick-选攻防、抛硬币、联机房间 `match_veto_sessions`、通过 `HWLayout.clock` 实时观战、文字战报复制与 `veto_result` 回填，`manage.html` 自动预填 BP 选图与先攻）
  - 支持 BO1 / BO3 / BO5 标准 Ban-Pick-选攻防流程，基于当前有效图池（含「幽邃地窟」等），双方队长轮流操作，观众可实时观战，结束后自动回填赛程选图与先手。

- [ ] **[FEAT-02] 赛果结算截图自动 OCR（暂缓；录入体验与粘贴速填已完成）**
  - ✅ 已于 2026-12-07 完成 `manage.html` 录入体验优化：Excel/群聊文本一键「粘贴速填」与单元格直接 `Ctrl+V`（含 `245/20/14/5/3` 斜杠行与多行网格）、本地对照截图（`Ctrl+V` / 选图，不上传）、`13:□`/`□:13`/`⇄` 快捷比分、`+ 加一图` 沿用上局首发、同上局英雄、按 ACS 排序、键盘 `Enter`/`↑`/`↓` 与 `Ctrl+S`、防滚轮误改数字、底部实时小计与异常体检，并修复编辑已存地图时选手姓名全空的 Bug。
  - ⏸ 截图自动 OCR（如视觉模型代理 / 本地 Tesseract）按要求暂不实施，后续有需要再接入。

- [x] ~~**[FEAT-03] 英雄定位字典与分队位置均衡提示**~~（2026-12-07 / `js/layout.js` 配置全部 30 名国服英雄官方定位含「遐思=决斗 / 迷核=控场 / 禁灭=哨卫」及 `analyzeTeamRoles`，`draft.html` 实时提示缺口与溢出并接入 `reg_profiles` 兜底，`manage.html` 英雄下拉按定位分组并补新英雄中英别名）
  - 为全部 30 名英雄（含「遐思」）配置官方定位（决斗 / 先锋 / 控场 / 哨卫），在 `draft.html` 实时提示各队位置缺口（如“缺少控场/烟位”“决斗位过多”）。

- [x] ~~**[FEAT-04] 地图池胜率与英雄 / 定位 / 攻防半场统计**~~（2026-12-07 / `install.sql` 5.10 幂等新增 `half_scores`/`first_atk`，`team.html` 新增地图池攻防胜率/净胜回合/定位分布/常用英雄 Top 8，`player.html` 新增 `#map-role-stats-section` 地图胜率与四定位分布）
  - 在 `team.html` 与 `player.html` 增加每张地图的出场次数、胜率、净胜回合（赛前 BP 依据），以及常用英雄/定位胜率、攻防半场胜率统计。

- [x] ~~**[FEAT-05] 扩展瓦核心战绩指标与 MVP / 特色荣誉榜**~~（2026-12-07 / `parsePlayerData` 向后兼容 4~9 段 `fd/adr/kast/hs` + `computeMvpScore`；`manage.html` 可选展开半场/扩展列且旧库降级；`matches.html` 展示单图 MVP/SVP、半场比分与动态扩展列；`summary.html` 新增赛季荣誉榜条含 MVP/ACS/首杀/助攻/控场劳模/最稳生存及自动扩展奖）
  - 赛果录入可选补录 `ADR`、`KAST%`、`HS%`、`FD`（首死，算 `FK-FD` 差值）、多杀/残局；自动评选单场 MVP / SVP 及赛季「首杀王 / 残局大师 / 控场劳模 / 助攻王」榜单。

- [x] ~~**[FEAT-07] 丰富竞猜玩法**~~（2026-12-07 / `install.sql` 5.10 新增 `bet_props` 与 `place_prop_bet`/`cancel_prop_bet`/`settle_prop_bets` RPC（无人命中自动流局退款）；`betting.html` 赛事详情新增猜大比分/是否加时/最高 ACS 盘口与管理一键结算，排行榜新增连胜榜「神算子」与连黑榜「毒奶榜」）
  - 除胜负外扩展「猜大比分（2:0 / 2:1）」「是否加时」「单场最高 ACS 选手」，增加连胜榜与连黑榜（毒奶榜）。

- [x] ~~**[FEAT-08] 通用体验与运营增强**~~（2026-12-07 / `matches.html` 与 `admin.html` 补分页（`shop.html` 已有服务端分页）；`player.html`/`events.html` 新增 Canvas PNG 分享卡导出；10 页补齐 OG 社交标签；`js/layout.js` 新增 `⌘K`/`Ctrl+K` 全站快速搜索与 `sw.js` 注册；新增 `manifest.json`/`icon.svg`/`sw.js`/`offline.html` 并纳入 `build.js`；补齐无障碍 `<caption>` 与跳转主内容链接）
  - 长列表分页（`matches / admin / shop`）、活动/选手页分享卡片与 OG 标签、全局搜索（`⌘K`）、PWA / 离线提示页、无障碍（跳转主内容链接、表格 `caption`）。

---

## 八、工程底座与仓库配置优化

- [ ] **[ENG-01] 迁移至 Supabase Auth + 严格 RLS**（非破坏性准备脚本已落盘：`supabase/migrations/001_supabase_auth_rls.sql`，待线上使用 `service_role` 导入 `auth.users` 后切流）
  - 按 `supabase/install.sql` 内 `AUTH_MIGRATION` 规划，批量导入 `auth.users`，前端改为 `supabase.auth.signInWithPassword`，启用基于 `auth.uid()` 与角色表的真正行级安全策略。

- [ ] **[ENG-02] 数据模型规范化（去分表 & 拆战绩字符串）**（非破坏性双轨脚本已落盘：`supabase/migrations/002_normalize_seasons_and_stats.sql`，含统一表、幂等回填函数 `backfill_normalized_season` 与聚合视图 `v_career_player_stats`，待线上回填校验后切流）
  - 评估将 `s5_* / s6_* / s7_*` 物理分表收拢为带 `season_key` 列的统一表 + `(season_key, event_id)` 索引；将 `team_a_player1_data` 字符串拆为 `match_player_stats` 规范化子表。

- [x] ~~**[ENG-03] 补强自动化审计与测试**~~（2026-12-07 / `audit-design.js` 新增动效 token 与 `theme.css` 引入校验；新增 `scripts/test-fixes.js` 49 项单测并接入 `npm test`）
  - 在 `scripts/audit-design.js` 中增加「引用 `theme.css` 变量但未引入 `theme.css`」检查（防止 `game.html` 类漏网）；
  - 补充单测：`recalc_balance`（初始 + 下注 + 结算 + 商城兑换 + 退款）、`parsePlayerData`（4/5/6 段）、CSV 导出转义（BOM + CRLF + 防公式注入）、`install.sql` 权限矩阵验证。

- [x] ~~**[ENG-04] 清理仓库配置冗余与过期版本**~~（2026-12-07 / 移除未用 `lucide-static` 并同步 lockfile，Node 升至 `22`，`.gitignore` 补 `.env*` 规则，`scripts/build.js` 去重 `404.html` 复制）
  - **位置**：`package.json:25, 30-32`、`netlify.toml:8`、`.gitignore:6`、`scripts/build.js:21, 42`
  - **内容**：
    - 确认并移除未在源码/脚本中引用的 `dependencies.lucide-static`；
    - 升级已 EOL 的 Node 运行时配置（`package.json` `engines.node >= 18` 与 `netlify.toml` `NODE_VERSION = "20"` 统一升至当前 LTS 如 `22` / `24`）；
    - 更新 `.gitignore` 过时注释 `# Node tooling (if added later)` 并补充 `.env` / `.env.*` 忽略规则；
    - 移除 `scripts/build.js` 中与 `*.html` 遍历重叠的 `INCLUDE_FILES = ['404.html']` 重复复制。

---

## 回归验证命令速查

```bash
# 基础语法 / CSS 括号平衡
npm run check

# SQL 字段契约（insert / select 与 schema 对齐）
npm run check:fields

# 设计系统与状态机审计
npm run audit:design

# SQL 语法校验（需 python3 + pglast）
npm run check:sql

# 全量 jsdom 集成测试（需先 npm ci / npm install）
npm test

# 构建静态产物 dist/
npm run build
```

---

## 已完成变更记录

- **2026-12-07 · 第 1 批（`VAL-01` ~ `VAL-05`, `P0-07`）**：新增 `js/layout.js` 国服常量与解析工具（`VALORANT_MAPS` 修正 `幽邃地窟`、`VALORANT_AGENTS` 补充新英雄 `遐思` 共 30 人、`VALORANT_RANKS`/`parseRank`/`normalizeRankCN`/`isRankInverted` 全站段位国服化、`parsePlayerData` 统一兼容 4/5+ 段战绩）；更新 `register.html`、`review.html`、`draft.html`、`game.html`、`manage.html`、`matches.html`、`players.html`、`schedule.html`、`summary.html`、`betting.html`、`player.html`、`supabase/install.sql`（5.9 幂等归一化）、`supabase/seed.sql`（修复 `避风港`→`隐世修所` 与 3 段测试数据）；`npm run check:fields` 与全量 `npm test` 通过。
- **2026-12-07 · 第 2 批（`P0-01` ~ `P0-06`, `P0-08`, `P0-09`，P0 全部清零 9/9）**：`supabase/install.sql` 新增 5.7quinquies 受控 RPC（`register_user`/`set_user_ban`/`check_login_lock`/`record_login_attempt`/`touch_last_login`/`write_audit_log`/`list_audit_log`），`redeem_goods` 增加封禁校验与 `search_path`，`recalc_balance` 消除 `goods_redemptions` 重复扣分；`js/auth.js`/`js/layout.js`/`admin.html`/`events.html`/`index.html` 全量切换 RPC 与统一余额口径；`exportCsv`/`downloadCsv` 修复 BOM/CRLF 双重转义并防公式注入；`schedule.html` 禁止游客自动写库并改动态赛季表名；全量测试与针对性断言通过。
- **2026-12-07 · 第 3 批（`DATA-01` ~ `DATA-05` 全部清零 5/5 + `SEC-04`）**：彻底分离 `*_player_ids.id` 自增主键与 `*_player_stats.game_id`（Riot ID）：`manage.html` 成员维护/同步/队长认领、`draft.html` 分队同步、`players.html` 补选 `player_name` 与角色映射、`schedule.html`/`betting.html`/`team.html` 展示真实游戏 ID；修复 `resolveMyTeams` 未按当前用户过滤 `event_captains` 的越权漏洞并为 `event_captains` 幂等补 `user_id` 列；全量测试与字段契约通过。
- **2026-12-07 · 第 4 批（`SEC-05`, `SEC-07` ~ `SEC-10`, `BIZ-01` ~ `BIZ-05`）**：`supabase/install.sql` 加固 `place_bet`（锁行+封禁+队名+余额）并新增 `cancel_bet` RPC 收回 `s5/s6_bet_bets` 直接 DELETE、补 `s6_comments.user_id`、`s5_betting_groups` RLS、修正 `guard_event_registration` 候补顺位；`betting.html` 切 `cancel_bet`、修预计赢利公式/二番战串场/历史排序笔误与 XSS 转义；`lottery.html` 接入权限门禁、去剧透、按 `event_id` 隔离并默认排除历史中奖者；`player.html` 移除 `ipify.org` 改账号 `user_id` 鉴权并防刷评分；`manage.html` 隐藏并校验管理页签、队伍改名同步竞猜且去重监听器；`auth.js`/`layout.js`/`draft.html` 细节加固；全量测试通过。
- **2026-12-07 · 第 5 批（`HALF-03`, `HALF-04`, `HALF-05`, `HALF-08`, `BIZ-07`, `BIZ-08`, `BIZ-09`, `ENG-03`, `ENG-04`）**：登录/注册弹窗补「忘记/重置密码」指引、Esc/遮罩关闭、失败恢复文案、并发复用 Promise，密码长度提示统一 6 位；`draft.html` 改 `HWLayout.can(perms, 'draft.manage')` 放行活动队长并加固归档只读；`register.html` 支持候补撤回与截止后禁改队名；统一未开打 `0:0` 赛程判定；`game.html` 引入 `css/theme.css` 与 `no-referrer` 兜底；移除未用 `lucide-static`、Node 升至 `22`、`.gitignore` 补 `.env*`、`build.js` 去重 `404.html`；新增 `scripts/test-fixes.js`（49 项单测）与 `audit-design.js` `theme.css` 检查并接入 `npm test`。
- **2026-12-07 · 第 6 批（`SEC-01` ~ `SEC-03`, `SEC-06` — `SEC` 全部清零 10/10）**：`supabase/install.sql` 5.7sexies 收回 `anon` 读取 `site_users.password` 列权限；新增服务端 `user_sessions` 与 `get_login_challenge` / `verify_user_login` / `revoke_user_session` / `verify_own_credential`；删除零鉴权 2 参数 `set_password_hash` 改为强制校验旧凭据或管理员会话并吊销旧会话；`redeem_admin_code` 写入服务端 `temp_admin_until`（15 分钟），全部 12 个高危 RPC 统一校验 `_check_session` 与 `_is_effective_admin`；移除 `localStorage.hw_admin_until` 伪造面；`s5/s6_player_stats` 补 `user_id` 列，队长判定脱离可自助修改的 `nickname`。
- **2026-12-07 · 第 7 批（`HALF-01`, `HALF-02`, `HALF-06`, `BIZ-06`）**：全站去 `s5`/`s6` 硬编码并贯通 `validSeasonKey`/`seasonTable`/`getSeasonKeys`（`recalc_balance` 动态遍历 `seasons` 支持 S7+）；修复 `changeGameId` 写 `player_id_aliases` 漏 `player_key`、同步活跃赛季与队长表并在 `player.html` 支持旧 ID 自动跳转提示；补齐 `player_stats` 缺失列、`draft.html` 按赛季隔离与可配置人数上限；修复 CSV 导入匹配已有赛程、触发余额重算、撤销不留孤儿与缺列报错。
- **2026-12-07 · 第 8 批（`VAL-06`, `VAL-07`, `HALF-07`, `BIZ-10` — 全部缺陷与半成品组 49/49 清零！）**：全站 5 页统一回合加权 ACS 口径；`team.html` 区分大场/小图战绩、回合净胜、地图/英雄阵容并补动态赛季切换；`betting.html` 升级双队赔率走势图（刻度/时间轴/悬停 Tooltip/撤注快照）并移除旧独立登录弹窗统一走 `HWAuth.openModal`；`players.html`/`summary.html`/`player.html` 过滤 `pending`/`rejected`、跨赛季去重、浅色雷达图与跨组提示；`shop.html` 标示「已退款」；`manage.html` 统一北京时间；`player.html` 举报去重并改用站内弹窗。
- **2026-12-07 · 第 9 批（清单调整 + `manage.html` 赛果录入体验优化）**：按需求移除 `[FEAT-06]`（赛前签到/Webhook 群通知），暂缓 `[FEAT-02]` 截图自动 OCR；重点优化 `manage.html` 录入体验——修复编辑已存地图时选手姓名全空（`rowToMap` 未按 ID 反查姓名）与替换替补残留旧 ID 的 Bug、去重 `<datalist>` ID 并附 Riot ID 提示、新增 `13:□`/`□:13`/`⇄` 快捷比分、`+ 加一图` 沿用上局首发、同上局英雄/按 ACS 排序/重填名单/清空数据、单元格 `Ctrl+V` 斜杠与 Excel 多行粘贴、「粘贴速填」预览弹窗（含中英英雄别名与花名册匹配）、纯本地对照截图（`Ctrl+V`/选图不上传）、`Enter`/`↑`/`↓`/`Ctrl+S` 快捷键、屏蔽数字框滚轮误改、每图实时小计与体检条（重复英雄 / `FB>K` / 首杀超回合 / 杀死亡差偏大），`save()` 补传 `currentSeason` 给 `recalcAfterScoreChange` 并在改值后自动清旧警告。
- **2026-12-07 · 第 10–14 批（`FEAT-01`, `FEAT-03`, `FEAT-04`, `FEAT-05`, `FEAT-07`, `FEAT-08` + `ENG-01`/`ENG-02` 非破坏性迁移脚本，`57/60` 完成）**：
  - `FEAT-03`：补全 30 名国服英雄官方定位字典（含 `遐思`=决斗、`迷核`=控场、`禁灭`=哨卫）与 `analyzeTeamRoles`，`draft.html` 增加位置均衡条与 `reg_profiles` 兜底，`manage.html` 英雄下拉按定位分组并新增英文/中文别名。
  - `FEAT-04` / `FEAT-05`：`supabase/install.sql` 5.10 幂等补 `half_scores`/`first_atk`/`veto_result`；`parsePlayerData` 扩展支持 4–9 段（`fd/adr/kast/hs`）与 `computeMvpScore`；`manage.html` 支持可选「半场/扩展」列与旧库降级；`team.html` 增加地图池攻防胜率/定位/Top 8 英雄；`player.html` 新增 `#map-role-stats-section`；`matches.html` 增加单图 MVP/SVP、半场比分与动态扩展列；`summary.html` 新增赛季荣誉榜 strip。
  - `FEAT-01`：新增 `veto.html` 在线地图 BP（BO1/BO3/BO5 Ban-Pick-选攻防、抛硬币、联机房间 `match_veto_sessions`、`HWLayout.clock` 观战同步、文字战报复制、`veto_result` 回填），接入 `EV_TABS`/页脚及 `manage.html` 自动预填。
  - `FEAT-07`：`install.sql` 5.10 新增 `bet_props` 与 `place_prop_bet`/`cancel_prop_bet`/`settle_prop_bets` RPC（无人命中自动退款）；`betting.html` 新增猜大比分/是否加时/最高 ACS 盘口、管理结算弹窗及连胜「神算子」/连黑「毒奶榜」。
  - `FEAT-08`：`js/layout.js` 新增 `⌘K`/`Ctrl+K` 全站快速搜索与 SW 注册；新增 `manifest.json`/`icon.svg`/`sw.js`/`offline.html` 并纳入 `build.js`；`matches.html`/`admin.html` 补分页；`player.html`/`events.html` 支持导出 PNG 分享卡；10 页补齐 OG 标签与表格 `<caption>`。
  - `ENG-01` / `ENG-02`：提供非破坏性双轨迁移脚本 `supabase/migrations/001_supabase_auth_rls.sql` 与 `002_normalize_seasons_and_stats.sql`（保留原库与测试契约零破坏，待线上 `service_role` 切流后勾选）。
