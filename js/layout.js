/**
 * HWVCTS · shared layout (Phase 3 — event-centric IA)
 *
 * Renders on every page:
 *   1. Theme boot (synchronous, before first paint): localStorage `hw_theme`
 *      → <html data-theme="dark|light">; nav holds the toggle button.
 *   2. Glass nav — TOP LEVEL IS ONLY 主页 / 活动 (matches, summary, betting,
 *      schedule, draft, admin are all EVENT-SCOPED, see eventBar below).
 *   3. Footer — 剧情模式 only (no first-level admin/draft/schedule links).
 *   4. Auth chip (+ admin indicator).
 *
 * Event context API (used by matches/summary/betting/schedule/draft/admin):
 *   HWLayout.resolveEvent()            → Promise<event|null>   (?event=<id>)
 *   HWLayout.access(seasonKey, ev?)     → Promise<{isAdmin,isCaptain,captainTeams,isEventCaptain}>
 *   HWLayout.eventBar({event, perms})  → renders #event-bar host
 *
 * Permission model:
 *   admin   = site_users.role='admin' OR in-browser password session
 *             (localStorage hw_admin_until, 15 min, marked via markAdmin())
 *   captain = logged-in user whose game_id/nickname/username matches a
 *             `{season}_player_stats` row with role='队长'
 *
 * Required script order: supabase CDN → js/auth.js → js/layout.js → page script
 * Mark the page: <body data-page="matches" data-crumb="events">
 */
(function () {
  'use strict';

  /* ---------------- Theme (runs synchronously from <head>) ---------------- */
  var THEME_KEY = 'hw_theme';
  var THEME_EVENT = 'hw:theme';

  function getTheme() {
    var stored = null;
    try { stored = localStorage.getItem(THEME_KEY); } catch (e) { /* private mode */ }
    if (stored === 'light' || stored === 'dark') return stored;
    /* 首次访问跟随系统深浅色：系统能判断的，不问用户 */
    try {
      if (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches) {
        return 'light';
      }
    } catch (e) { /* 老浏览器 */ }
    return 'dark';
  }
  function setTheme(mode) {
    var t = mode === 'light' ? 'light' : 'dark';
    document.documentElement.setAttribute('data-theme', t);
    try { localStorage.setItem(THEME_KEY, t); } catch (e) { /* private mode */ }
    document.dispatchEvent(new CustomEvent(THEME_EVENT, { detail: t }));
  }
  setTheme(getTheme()); // boot: attribute applied before body renders

  /* ---------------- Navigation model ---------------- */
  var NAV = [
    { id: 'index',   href: 'index.html',   label: '主页' },
    { id: 'events',  href: 'events.html',  label: '活动' },
    { id: 'players', href: 'players.html', label: '数据中心' },
    { id: 'shop',    href: 'shop.html',    label: '积分商店' },
    { id: 'admin',   href: 'admin.html',   label: '管理后台' }
  ];

  var FOOTER_LINKS = [
    { href: 'veto.html', label: '地图 BP 工具' },
    { href: 'game.html', label: '剧情模式' }
  ];

  var EV_TABS = [
    { page: 'events',   href: 'events.html?open={id}', label: '概况' },
    { page: 'register', href: 'register.html?event={id}', label: '报名' },
    { page: 'schedule', href: 'schedule.html?event={id}', label: '赛程' },
    { page: 'veto',     href: 'veto.html?event={id}',     label: '地图 BP' },
    { page: 'matches',  href: 'matches.html?event={id}',  label: '比赛' },
    { page: 'summary',  href: 'summary.html?event={id}',  label: '数据' },
    { page: 'betting',  href: 'betting.html?event={id}',  label: '竞猜' },
    { page: 'draft',    href: 'draft.html?event={id}',    label: '分队', need: 'staff' },
    { page: 'manage',   href: 'manage.html?event={id}',   label: '数据录入', need: 'manage' },
    { page: 'review',   href: 'review.html?event={id}',   label: '审核', need: 'admin' }
  ];

  var SUN_SVG = '<svg class="ic-sun" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg>';
  var MOON_SVG = '<svg class="ic-moon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg>';

  var BELL_SVG = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M18 8A6 6 0 0 0 6 8c0 7-3 9-3 9h18s-3-2-3-9"/><path d="M13.73 21a2 2 0 0 1-3.46 0"/></svg>';

  /* Lucide 图标（coss.com/ui 所用图标库）内联集 */
  var ICONS = {
    "calendar": "<path d=\"M8 2v4\" />\n  <path d=\"M16 2v4\" />\n  <rect width=\"18\" height=\"18\" x=\"3\" y=\"4\" rx=\"2\" />\n  <path d=\"M3 10h18\" />",
    "gamepad": "<line x1=\"6\" x2=\"10\" y1=\"12\" y2=\"12\" />\n  <line x1=\"8\" x2=\"8\" y1=\"10\" y2=\"14\" />\n  <line x1=\"15\" x2=\"15.01\" y1=\"13\" y2=\"13\" />\n  <line x1=\"18\" x2=\"18.01\" y1=\"11\" y2=\"11\" />\n  <rect width=\"20\" height=\"12\" x=\"2\" y=\"6\" rx=\"2\" />",
    "chart-column": "<path d=\"M3 3v16a2 2 0 0 0 2 2h16\" />\n  <path d=\"M18 17V9\" />\n  <path d=\"M13 17V5\" />\n  <path d=\"M8 17v-3\" />",
    "target": "<circle cx=\"12\" cy=\"12\" r=\"10\" />\n  <circle cx=\"12\" cy=\"12\" r=\"6\" />\n  <circle cx=\"12\" cy=\"12\" r=\"2\" />",
    "trophy": "<path d=\"M6 9H4.5a2.5 2.5 0 0 1 0-5H6\" />\n  <path d=\"M18 9h1.5a2.5 2.5 0 0 0 0-5H18\" />\n  <path d=\"M4 22h16\" />\n  <path d=\"M10 14.66V17c0 .55-.47.98-.97 1.21C7.85 18.75 7 20.24 7 22\" />\n  <path d=\"M14 14.66V17c0 .55.47.98.97 1.21C16.15 18.75 17 20.24 17 22\" />\n  <path d=\"M18 2H6v7a6 6 0 0 0 12 0V2Z\" />",
    "ban": "<circle cx=\"12\" cy=\"12\" r=\"10\" />\n  <path d=\"m4.9 4.9 14.2 14.2\" />",
    "clipboard-list": "<rect width=\"8\" height=\"4\" x=\"8\" y=\"2\" rx=\"1\" ry=\"1\" />\n  <path d=\"M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2\" />\n  <path d=\"M12 11h4\" />\n  <path d=\"M12 16h4\" />\n  <path d=\"M8 11h.01\" />\n  <path d=\"M8 16h.01\" />",
    "lock": "<rect width=\"18\" height=\"11\" x=\"3\" y=\"11\" rx=\"2\" ry=\"2\" />\n  <path d=\"M7 11V7a5 5 0 0 1 10 0v4\" />",
    "circle-check": "<circle cx=\"12\" cy=\"12\" r=\"10\" />\n  <path d=\"m9 12 2 2 4-4\" />",
    "circle-x": "<circle cx=\"12\" cy=\"12\" r=\"10\" />\n  <path d=\"m15 9-6 6\" />\n  <path d=\"m9 9 6 6\" />",
    "zap": "<path d=\"M4 14a1 1 0 0 1-.78-1.63l9.9-10.2a.5.5 0 0 1 .86.46l-1.92 6.02A1 1 0 0 0 13 10h7a1 1 0 0 1 .78 1.63l-9.9 10.2a.5.5 0 0 1-.86-.46l1.92-6.02A1 1 0 0 0 11 14z\" />",
    "pen-line": "<path d=\"M12 20h9\" />\n  <path d=\"M16.376 3.622a1 1 0 0 1 3.002 3.002L7.368 18.635a2 2 0 0 1-.855.506l-2.872.838a.5.5 0 0 1-.62-.62l.838-2.872a2 2 0 0 1 .506-.854z\" />",
    "crown": "<path d=\"M11.562 3.266a.5.5 0 0 1 .876 0L15.39 8.87a1 1 0 0 0 1.516.294L21.183 5.5a.5.5 0 0 1 .798.519l-2.834 10.246a1 1 0 0 1-.956.734H5.81a1 1 0 0 1-.957-.734L2.02 6.02a.5.5 0 0 1 .798-.519l4.276 3.664a1 1 0 0 0 1.516-.294z\" />\n  <path d=\"M5 21h14\" />",
    "image": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" ry=\"2\" />\n  <circle cx=\"9\" cy=\"9\" r=\"2\" />\n  <path d=\"m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21\" />",
    "triangle-alert": "<path d=\"m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3\" />\n  <path d=\"M12 9v4\" />\n  <path d=\"M12 17h.01\" />",
    "badge-check": "<path d=\"M3.85 8.62a4 4 0 0 1 4.78-4.77 4 4 0 0 1 6.74 0 4 4 0 0 1 4.78 4.78 4 4 0 0 1 0 6.74 4 4 0 0 1-4.77 4.78 4 4 0 0 1-6.75 0 4 4 0 0 1-4.78-4.77 4 4 0 0 1 0-6.76Z\" />\n  <path d=\"m9 12 2 2 4-4\" />",
    "filter": "<polygon points=\"22 3 2 3 10 12.46 10 19 14 21 14 12.46 22 3\" />",
    "list-checks": "<path d=\"m3 17 2 2 4-4\" />\n  <path d=\"m3 7 2 2 4-4\" />\n  <path d=\"M13 6h8\" />\n  <path d=\"M13 12h8\" />\n  <path d=\"M13 18h8\" />",
    "square-check": "<rect width=\"18\" height=\"18\" x=\"3\" y=\"3\" rx=\"2\" />\n  <path d=\"m9 12 2 2 4-4\" />",
    "chevron-right": "<path d=\"m9 18 6-6-6-6\" />",
    "fingerprint": "<path d=\"M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4\" />\n  <path d=\"M14 13.12c0 2.38 0 6.38-1 8.88\" />\n  <path d=\"M17.29 21.02c.12-.6.43-2.3.5-3.02\" />\n  <path d=\"M2 12a10 10 0 0 1 18-6\" />\n  <path d=\"M2 16h.01\" />\n  <path d=\"M21.8 16c.2-2 .131-5.354 0-6\" />\n  <path d=\"M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2\" />\n  <path d=\"M8.65 22c.21-.66.45-1.32.57-2\" />\n  <path d=\"M9 6.8a6 6 0 0 1 9 5.2v2\" />",
    "camera": "<path d=\"M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z\" />\n  <circle cx=\"12\" cy=\"13\" r=\"3\" />",
    "upload": "<path d=\"M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4\" />\n  <polyline points=\"17 8 12 3 7 8\" />\n  <line x1=\"12\" x2=\"12\" y1=\"3\" y2=\"15\" />",
    "bell": "<path d=\"M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9\" />\n  <path d=\"M10.3 21a1.94 1.94 0 0 0 3.4 0\" />",
    "plus": "<path d=\"M5 12h14\" />\n  <path d=\"M12 5v14\" />",
    "x": "<path d=\"M18 6 6 18\" />\n  <path d=\"m6 6 12 12\" />",
    "check": "<path d=\"M20 6 9 17l-5-5\" />",
    "search": "<circle cx=\"11\" cy=\"11\" r=\"8\" />\n  <path d=\"m21 21-4.3-4.3\" />",
    "star": "<path d=\"M11.525 2.295a.53.53 0 0 1 .95 0l2.31 4.679a2.123 2.123 0 0 0 1.595 1.16l5.166.756a.53.53 0 0 1 .294.904l-3.736 3.638a2.123 2.123 0 0 0-.611 1.878l.882 5.14a.53.53 0 0 1-.771.56l-4.618-2.428a2.122 2.122 0 0 0-1.973 0L6.396 21.01a.53.53 0 0 1-.77-.56l.881-5.139a2.122 2.122 0 0 0-.611-1.879L2.16 9.795a.53.53 0 0 1 .294-.906l5.165-.755a2.122 2.122 0 0 0 1.597-1.16z\" />",
    "users": "<path d=\"M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2\" />\n  <circle cx=\"9\" cy=\"7\" r=\"4\" />\n  <path d=\"M22 21v-2a4 4 0 0 0-3-3.87\" />\n  <path d=\"M16 3.13a4 4 0 0 1 0 7.75\" />",
    "shield-check": "<path d=\"M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z\" />\n  <path d=\"m9 12 2 2 4-4\" />",
    "chevron-down": "<path d=\"m6 9 6 6 6-6\" />",
    "user": "<path d=\"M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2\" />\n  <circle cx=\"12\" cy=\"7\" r=\"4\" />",
    "key": "<path d=\"m15.5 7.5 2.3 2.3a1 1 0 0 0 1.4 0l2.1-2.1a1 1 0 0 0 0-1.4L19 4\" />\n  <path d=\"m21 2-9.6 9.6\" />\n  <circle cx=\"7.5\" cy=\"15.5\" r=\"5.5\" />",
    "log-out": "<path d=\"M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4\" />\n  <polyline points=\"16 17 21 12 16 7\" />\n  <line x1=\"21\" x2=\"9\" y1=\"12\" y2=\"12\" />",
    "gift": "<rect x=\"3\" y=\"8\" width=\"18\" height=\"4\" rx=\"1\" />\n  <path d=\"M12 8v13\" />\n  <path d=\"M19 12v7a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-7\" />\n  <path d=\"M7.5 8a2.5 2.5 0 0 1 0-5A4.8 8 0 0 1 12 8a4.8 8 0 0 1 4.5-5 2.5 2.5 0 0 1 0 5\" />",
    "dices": "<rect width=\"12\" height=\"12\" x=\"2\" y=\"10\" rx=\"2\" ry=\"2\" />\n  <path d=\"m17.92 14 3.5-3.5a2.24 2.24 0 0 0 0-3l-5-4.92a2.24 2.24 0 0 0-3 0L10 6\" />\n  <path d=\"M6 18h.01\" />\n  <path d=\"M10 14h.01\" />\n  <path d=\"M15 6h.01\" />\n  <path d=\"M18 9h.01\" />",
    "download": "<path d=\"M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4\" />\n  <polyline points=\"7 10 12 15 17 10\" />\n  <line x1=\"12\" x2=\"12\" y1=\"15\" y2=\"3\" />"
  };

  function ico(name, size) {
    var body = ICONS[name];
    if (!body) return '';
    var s = size || 18;
    return '<svg class="ico ico-' + name + '" width="' + s + '" height="' + s + '" viewBox="0 0 24 24" fill="none" ' +
      'stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' + body + '</svg>';
  }

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function buildNav() {
    var page = document.body.dataset.page || '';
    var crumb = document.body.dataset.crumb || '';

    /* 键盘用户的第一站：跳到主内容（屏幕阅读器同样受益） */
    if (!document.getElementById('hw-skip-link')) {
      var skip = document.createElement('a');
      skip.id = 'hw-skip-link';
      skip.className = 'skip-link';
      skip.href = '#hw-main';
      skip.textContent = '跳到主内容';
      skip.addEventListener('click', function (e) {
        var mainEl = document.querySelector('main') || document.getElementById('hw-main');
        if (!mainEl) return;
        e.preventDefault();
        if (!mainEl.id) mainEl.id = 'hw-main';
        mainEl.setAttribute('tabindex', '-1');
        mainEl.focus();
      });
      document.body.insertBefore(skip, document.body.firstChild);
    }

    var evCtx = null;
    try {
      var qpNav = new URLSearchParams(window.location.search);
      evCtx = qpNav.get('event') || qpNav.get('open'); /* 活动详情页 ?open= 同样携带上下文 */
    } catch (e) { evCtx = null; }
    var linksHtml = NAV.map(function (item) {
      var active = item.id === page || (crumb && item.id === crumb);
      var href = item.href;
      /* 活动页内跳转数据中心 → 直接筛选当前活动 */
      if (evCtx && item.href.indexOf('players.html') === 0) {
        href = 'players.html?event=' + encodeURIComponent(evCtx);
      }
      return '<a class="nav-link' + (active ? ' active' : '') + '" href="' + href + '">' + item.label + '</a>';
    }).join('');

    var nav = document.createElement('nav');
    nav.className = 'glass-nav';
    nav.setAttribute('aria-label', '主导航');
    nav.innerHTML =
      '<a class="nav-brand" href="index.html" aria-label="HWVCTS 主页">' +
      '  <span class="brand-diamond"></span>' +
      '  <span class="brand-name">HWVCTS</span>' +
      '</a>' +
      '<div class="nav-links">' + linksHtml + '</div>' +
      '<div class="nav-auth">' +
      '  <button class="theme-toggle" id="nav-bell" type="button" aria-label="通知" title="通知">' +
            BELL_SVG + '<span class="bell-badge" id="nav-bell-badge" hidden>0</span>' +
      '  </button>' +
      '  <button class="theme-toggle" id="nav-theme-btn" type="button" aria-label="切换浅色/深色模式" title="浅色 / 深色模式">' +
            SUN_SVG + MOON_SVG +
      '  </button>' +
      '  <button type="button" class="nav-search-btn" id="nav-search-btn" aria-label="全站快速搜索 (Ctrl+K)" title="全站快速搜索 (Ctrl+K / ⌘K)">' +
      '    <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="11" cy="11" r="7"/><path d="M20 20l-3.5-3.5"/></svg>' +
      '    <span class="qs-txt">搜索</span><kbd>⌘K</kbd>' +
      '  </button>' +
      '  <span id="nav-auth"></span>' +
      '</div>' +
      '<div class="bell-panel" id="nav-bell-panel" hidden></div>';
    document.body.appendChild(nav);

    var searchBtn = document.getElementById('nav-search-btn');
    if (searchBtn) searchBtn.addEventListener('click', openQuickSearch);

    var themeBtn = document.getElementById('nav-theme-btn');
    if (themeBtn) {
      themeBtn.addEventListener('click', function () {
        setTheme(getTheme() === 'light' ? 'dark' : 'light');
      });
    }

    var bellBtn = document.getElementById('nav-bell');
    if (bellBtn) {
      bellBtn.addEventListener('click', function (e) {
        e.stopPropagation();
        var panel = document.getElementById('nav-bell-panel');
        if (!panel) return;
        if (panel.hidden) openBell(); else panel.hidden = true;
      });
    }
    document.addEventListener('click', function (e) {
      var panel = document.getElementById('nav-bell-panel');
      if (!panel || panel.hidden) return;
      if (panel.contains(e.target) || (bellBtn && bellBtn.contains(e.target))) return;
      panel.hidden = true;
    });
  }

  /* ---------------- 通知中心（右上角铃铛） ---------------- */
  /**
   * toast(msg, type, opts)
   *  · 已经是同类提示就合并计数，不再叠一摞（「重复操作」不该刷屏）
   *  · 鼠标悬停/聚焦时暂停倒计时（不打断正在读的人）
   *  · opts.action = {label, onClick} 时给一条可撤回的路（"按下去能收回"）
   *  · 错误提示不自动消失（onSticky），信息提示 3 秒走
   */
  function toast(msg, type, opts) {
    var host = document.getElementById('hw-toasts');
    if (!host) {
      host = document.createElement('div');
      host.id = 'hw-toasts';
      host.setAttribute('role', 'status');
      host.setAttribute('aria-live', 'polite');
      document.body.appendChild(host);
    }
    if (!type) {
      var s = String(msg == null ? '' : msg);
      if (/失败|错误|请先|请输入|请填写|请选择|无法|不能|为空|未通过|已满|中止|报错|不可|不存在|口令|最多|只能|暂无/.test(s)) type = 'err';
      else if (/成功|已保存|已同步|已生成|已通过|已提交|已撤回|已设置|已更新|✓/.test(s)) type = 'ok';
      else type = 'info';
    }
    opts = opts || {};
    var text = String(msg == null ? '' : msg);

    /* 合并同类：同样的提示连点 5 次，只该有一次声音 */
    var same = host.querySelector('.hw-toast:not(.out) .hw-toast-msg[data-same="' + cssEsc(text) + '"]');
    if (same) {
      var row = same.closest('.hw-toast');
      var cnt = row.querySelector('.hw-toast-count');
      if (!cnt) {
        cnt = document.createElement('span');
        cnt.className = 'hw-toast-count';
        cnt.dataset.n = '1';
        row.appendChild(cnt);
      }
      cnt.dataset.n = String((parseInt(cnt.dataset.n, 10) || 1) + 1);
      cnt.textContent = '×' + cnt.dataset.n;
      reveal(row);
      return;
    }

    var t = document.createElement('div');
    t.className = 'hw-toast' + (type === 'err' ? ' err' : type === 'ok' ? '' : ' info');
    t.setAttribute('role', type === 'err' ? 'alert' : 'status');

    var body = document.createElement('span');
    body.className = 'hw-toast-msg';
    body.dataset.same = text;
    body.textContent = text;
    t.appendChild(body);

    if (opts.action && opts.action.label) {
      var undo = document.createElement('button');
      undo.type = 'button';
      undo.className = 'hw-toast-action';
      undo.textContent = opts.action.label;
      undo.addEventListener('click', function () {
        dismiss();
        try { opts.action.onClick(); } catch (e) { /* 撤回失败不影响主流程 */ }
      });
      t.appendChild(undo);
    }
    host.appendChild(t);

    var timer = null;
    function dismiss() {
      if (timer) { clearTimeout(timer); timer = null; }
      if (t.classList.contains('out')) return;
      t.classList.add('out');
      setTimeout(function () { if (t.parentNode) t.parentNode.removeChild(t); }, 320);
    }
    /* 错误必须由人确认（点一下 / 悬停在外），信息类 3 秒自动走 */
    if (type !== 'err' || opts.autoDismiss) {
      var start = function () {
        timer = setTimeout(dismiss, opts.duration || 3000);
      };
      start();
      t.addEventListener('mouseenter', function () { if (timer) { clearTimeout(timer); timer = null; } });
      t.addEventListener('mouseleave', function () { if (!t.classList.contains('out')) start(); });
      t.addEventListener('focusin', function () { if (timer) { clearTimeout(timer); timer = null; } });
    } else {
      t.classList.add('hw-toast-sticky');
      t.addEventListener('click', dismiss);
    }
  }

  function cssEsc(v) {
    return String(v).replace(/["\\]/g, '\\$&');
  }

  /** 内容切换时轻微淡入，交代「这一块换了」 */
  function reveal(el) {
    if (!el) return;
    el.classList.remove('reveal-in');
    void el.offsetWidth;
    el.classList.add('reveal-in');
    setTimeout(function () { el.classList.remove('reveal-in'); }, 300);
  }

  /**
   * 列表/容器整体替换内容时，用「错峰进入」交代「这里换了」而不是硬闪。
   * 只给前 N 项加延迟，避免长列表尾部延迟过久。
   */
  function stagger(host, sel) {
    if (!host) return;
    var items = host.querySelectorAll(sel || ':scope > *');
    var n = Math.min(items.length, 12);
    for (var i = 0; i < n; i++) {
      items[i].style.setProperty('--i', String(i));
      items[i].classList.add('m-enter');
      (function (el) {
        setTimeout(function () { el.classList.remove('m-enter'); el.style.removeProperty('--i'); }, 700);
      })(items[i]);
    }
  }

  /** 视图切换（同文档内）：出→入，有来有去 */
  function viewSwap(el, render) {
    if (!el) { if (render) render(); return; }
    var reduce = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (reduce) { if (render) render(); return; }
    /* 先让旧内容快速退场（120ms 足够），再渲染新内容并进入 */
    el.style.transition = 'opacity 120ms cubic-bezier(0.4,0,1,1), transform 120ms cubic-bezier(0.4,0,1,1)';
    el.style.opacity = '0';
    el.style.transform = 'translate3d(0,-4px,0)';
    setTimeout(function () {
      if (render) render();
      el.style.transition = 'none';
      el.style.opacity = '';
      el.style.transform = '';
      el.classList.remove('view-enter');
      void el.offsetWidth;
      el.classList.add('view-enter');
      setTimeout(function () { el.classList.remove('view-enter'); }, 400);
    }, 120);
  }

  /**
   * 数字变化：数值真的变了才动（不变就一点动静都没有 = 克制）。
   * 支持 1200 → 1240 的滚动计数，只在 |Δ| ≤ 999 时使用，避免长数字闪烁。
   */
  function setNum(el, next, opts) {
    if (!el) return;
    opts = opts || {};
    var prev = el.dataset.numValue;
    el.dataset.numValue = String(next);
    if (prev === String(next)) return;
    var reduce = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    var a = Number(prev), b = Number(next);
    if (reduce || !isFinite(a) || !isFinite(b) || Math.abs(b - a) > 999 || opts.plain) {
      el.textContent = String(next);
      if (!reduce) { el.classList.remove('m-count'); void el.offsetWidth; el.classList.add('m-count'); }
      return;
    }
    var t0 = performance.now(), dur = 320;
    (function tick(now) {
      var p = Math.min(1, (now - t0) / dur);
      var eased = 1 - Math.pow(1 - p, 3);
      el.textContent = String(Math.round(a + (b - a) * eased));
      if (p < 1) requestAnimationFrame(tick);
    })(t0);
  }

  /** 数字/内容变化时轻微上浮一下，交代「这里变了」 */
  function bump(el) {
    if (!el) return;
    el.classList.remove('num-bump');
    void el.offsetWidth; /* 重启动画 */
    el.classList.add('num-bump');
    setTimeout(function () { el.classList.remove('num-bump'); }, 300);
  }

  /** 骨架屏片段：加载中用占位块代替「加载中…」文字 */
  function skeletonRows(cols, rows) {
    cols = cols || 4; rows = rows || 5;
    var cells = '';
    for (var c = 0; c < cols; c++) cells += '<td><div class="skeleton skeleton-line w60"></div></td>';
    var tr = '<tr>' + cells + '</tr>', out = '';
    for (var r = 0; r < rows; r++) out += tr;
    return out;
  }
  function skeletonCards(count) {
    var out = '';
    for (var i = 0; i < (count || 6); i++) {
      out += '<div class="card skeleton-card" aria-hidden="true">' +
        '<div class="skeleton skeleton-line w60"></div>' +
        '<div class="skeleton skeleton-line"></div>' +
        '<div class="skeleton skeleton-line w40"></div>' +
        '</div>';
    }
    return out;
  }

  /** 给某位用户写站内通知（右上角铃铛） */
  function notifyUser(userId, title, body, link) {
    if (!userId) return Promise.resolve(null);
    var sb = supa();
    if (!sb) return Promise.resolve(null);
    return sb.from('notifications').insert([{
      user_id: userId, title: String(title || ''), body: String(body || ''), link: String(link || '')
    }]).then(function (r) { refreshBell(); return r; }).catch(function () { return null; });
  }

  /** 给全体管理员写站内通知 */
  function notifyAdmins(title, body, link) {
    var sb = supa();
    if (!sb) return Promise.resolve(null);
    return sb.from('site_users').select('id').in('role', ['admin', 'superadmin'])
      .then(function (res) {
        var ids = ((res && !res.error && res.data) || []).map(function (x) { return x.id; });
        if (!ids.length) return null;
        return sb.from('notifications').insert(ids.map(function (id) {
          return { user_id: id, title: String(title || ''), body: String(body || ''), link: String(link || '') };
        }));
      }).then(function (r) { refreshBell(); return r; }).catch(function () { return null; });
  }

  /* ===================================================================
   * P13c/e/f/g：积分重算 / 导出 / 封禁 / 候补递补 / 广播
   * =================================================================== */

  /**
   * 积分权威重算（优先服务端 RPC，避免把全部下注拉到浏览器）。
   * 公式：100 − 投注 + 赢利 + 积分流水净额 − 商城兑换
   */
  function recalcBalance(userId) {
    var sb = supa();
    if (!sb || !userId) return Promise.resolve(null);
    return sb.rpc('recalc_balance', { p_user_id: userId }).then(function (res) {
      if (res.error) {
        var missing = res.error.code === 'PGRST202' ||
          /could not find the function/i.test(res.error.message || '');
        if (missing) return recalcBalanceClient(userId);
        return null;
      }
      return res.data == null ? recalcBalanceClient(userId) : res.data;
    }).catch(function () { return recalcBalanceClient(userId); });
  }

  /** HALF-01：统一赛季 key 校验与动态表名拼接，支持 S7+ */
  function validSeasonKey(k, fallback) {
    var s = String(k || '').trim().toLowerCase();
    if (/^s\d{1,3}$/.test(s)) return s;
    return (fallback && /^s\d{1,3}$/i.test(fallback)) ? String(fallback).toLowerCase() : 's6';
  }
  function seasonTable(k, base) {
    return validSeasonKey(k) + '_' + String(base || '');
  }
  function getSeasonKeys() {
    return getSeasons().then(function (list) {
      var seen = {}, out = [];
      (list || []).slice().reverse().forEach(function (row) {
        var sk = String((row && row.season_key) || '').trim().toLowerCase();
        if (/^s\d{1,3}$/.test(sk) && !seen[sk]) { seen[sk] = 1; out.push(sk); }
      });
      ['s6', 's5'].forEach(function (sk) {
        if (!seen[sk]) { seen[sk] = 1; out.push(sk); }
      });
      return out;
    }, function () { return ['s6', 's5']; });
  }

  /** 旧版客户端重算：仅在 recalc_balance RPC 未部署时兜底（支持多赛季 S5/S6/S7+） */
  function recalcBalanceClient(userId) {
    var sb = supa();
    if (!sb || !userId) return Promise.resolve(null);
    return getSeasonKeys().then(function (keys) {
      var calls = [
        sb.from('site_users').select('id, balance, balance_synced_at').eq('id', userId).maybeSingle(),
        sb.from('points_ledger').select('delta').eq('user_id', userId)
      ];
      keys.forEach(function (sk) {
        calls.push(sb.from(sk + '_bet_bets').select('*').then(function (x) { return x; }, function () { return { data: [] }; }));
        calls.push(sb.from(sk + '_match_schedule').select('id, team_a, team_b, score_a, score_b').then(function (x) { return x; }, function () { return { data: [] }; }));
      });
      return Promise.all(calls).then(function (rs) {
        if (!rs || (rs[0] && rs[0].error) || (rs[1] && rs[1].error)) return null;
        var me = rs[0] && rs[0].data;
        if (!me) return null;
        var led = (rs[1] && rs[1].data) || [];
        var staked = 0, winnings = 0;
        for (var i = 0; i < keys.length; i++) {
          var rb = rs[2 + i * 2], rm = rs[3 + i * 2];
          if ((rb && rb.error) || (rm && rm.error)) continue;
          var bets = (rb && rb.data) || [], sched = (rm && rm.data) || [];
          var matchMap = {};
          sched.forEach(function (m) { matchMap[m.id] = m; });
          var pools = {};
          bets.forEach(function (b) {
            if (!pools[b.match_id]) pools[b.match_id] = { a: 0, b: 0 };
            var m = matchMap[b.match_id];
            if (!m) return;
            if (b.predicted_winner === m.team_a) pools[b.match_id].a += b.amount;
            else pools[b.match_id].b += b.amount;
          });
          bets.filter(function (b) { return b.user_id === userId; }).forEach(function (b) {
            staked += b.amount;
            var m = matchMap[b.match_id];
            if (m && m.score_a != null && m.score_b != null && m.score_a !== m.score_b) {
              var winner = m.score_a > m.score_b ? m.team_a : m.team_b;
              if (b.predicted_winner === winner) {
                var pool = pools[b.match_id];
                var winnerPool = winner === m.team_a ? 100 + pool.a : 100 + pool.b;
                var loserPool = winner === m.team_a ? 100 + pool.b : 100 + pool.a;
                winnings += b.amount + Math.ceil((b.amount / winnerPool) * loserPool);
              }
            }
          });
        }
        var ledgerNet = led.reduce(function (s, r) { return s + (r.delta || 0); }, 0);
        /* 唯一权威公式：100 − 投注 + 赢利 + 积分流水净额（商城兑换 -cost 与退款 +cost 均已入 points_ledger） */
        return Math.round(100 - staked + winnings + ledgerNet);
      });
    }).catch(function () { return null; });
  }

  /** .ics 日历导出（P13h）：items = [{title, start, end?, desc?, loc?}] */
  function exportIcs(filename, items) {
    try {
      var pad = function (n) { return (n < 10 ? '0' : '') + n; };
      var fmt = function (d) {
        var dt = d instanceof Date ? d : new Date(d);
        if (isNaN(dt.getTime())) return null;
        return dt.getUTCFullYear() + pad(dt.getUTCMonth() + 1) + pad(dt.getUTCDate()) + 'T' +
          pad(dt.getUTCHours()) + pad(dt.getUTCMinutes()) + pad(dt.getUTCSeconds()) + 'Z';
      };
      var escIcs = function (v) { return String(v == null ? '' : v).replace(/([,;\\])/g, '\\$1').replace(/\n/g, '\\n'); };
      var lines = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//HWVCTS//Schedule//CN', 'CALSCALE:GREGORIAN'];
      var now = fmt(new Date());
      (items || []).forEach(function (it, i) {
        var s = fmt(it && it.start);
        if (!s) return;
        var e = fmt((it && it.end) || it.start) || s;
        lines.push('BEGIN:VEVENT');
        lines.push('UID:hwvcts-' + Date.now() + '-' + i + '@hwvcts');
        if (now) lines.push('DTSTAMP:' + now);
        lines.push('DTSTART:' + s);
        lines.push('DTEND:' + e);
        lines.push('SUMMARY:' + escIcs(it.title));
        if (it.desc) lines.push('DESCRIPTION:' + escIcs(it.desc));
        if (it.loc) lines.push('LOCATION:' + escIcs(it.loc));
        lines.push('END:VEVENT');
      });
      lines.push('END:VCALENDAR');
      var blob = new Blob([lines.join('\r\n')], { type: 'text/calendar;charset=utf-8' });
      var a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = filename;
      document.body.appendChild(a);
      a.click();
      document.body.removeChild(a);
      toast('已导出 ' + filename);
    } catch (e) {
      toast('日历导出失败', 'err');
    }
    return true;
  }

  /** 赛果写入后：重算有投注记录的用户余额（支持指定赛季或遍历全部赛季 S5/S6/S7+） */
  function recalcAfterScoreChange(seasonKeyOpt) {
    var sb = supa();
    if (!sb) return Promise.resolve(0);
    var pKeys = seasonKeyOpt ? Promise.resolve([validSeasonKey(seasonKeyOpt)]) : getSeasonKeys();
    return pKeys.then(function (keys) {
      return Promise.all(keys.map(function (sk) {
        return sb.from(sk + '_bet_bets').select('user_id').then(function (r) {
          return (r && !r.error && r.data) || [];
        }, function () { return []; });
      }));
    }).then(function (lists) {
      var rows = [];
      lists.forEach(function (arr) { rows = rows.concat(arr); });
      return { error: null, data: rows };
    })
      .then(function (res) {
        var rows = (res && !res.error && res.data) || [];
        var ids = {};
        rows.forEach(function (b) { if (b.user_id != null) ids[b.user_id] = 1; });
        var list = Object.keys(ids);
        return list.reduce(function (p, id) {
          return p.then(function (n) {
            return recalcBalance(id).then(function () { return n + 1; });
          });
        }, Promise.resolve(0));
      }).catch(function () { return 0; });
  }

  /** CSV 单元格转义（RFC4180 + 防 Excel/WPS 公式注入） */
  function csvCell(v, alwaysQuote) {
    var s = v == null ? '' : String(v);
    if (/^[=+\-@\t\r]/.test(s)) s = "'" + s;
    if (alwaysQuote || /[",\r\n]/.test(s)) return '"' + s.replace(/"/g, '""') + '"';
    return s;
  }

  /** CSV 导出（UTF-8 BOM + CRLF + RFC4180 转义 + 防公式注入），toast 提示 */
  function exportCsv(filename, header, rows) {
    try {
      var q = function (v) { return csvCell(v, true); };
      var lines = [(header || []).map(q).join(',')];
      (rows || []).forEach(function (r) { lines.push((r || []).map(q).join(',')); });
      var blob = new Blob(['\ufeff' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
      var url = URL.createObjectURL(blob);
      var a = document.createElement('a');
      a.href = url;
      a.download = filename;
      document.body.appendChild(a);
      a.click();
      setTimeout(function () { URL.revokeObjectURL(url); if (a.parentNode) a.parentNode.removeChild(a); }, 100);
      toast('已导出 ' + filename);
    } catch (e) {
      toast('导出失败', 'err');
    }
    return true;
  }

  /* ---- 封禁（P13f） ---- */
  function isBannedUser(u) {
    if (!u || !u.banned) return false;
    if (u.banned_until && new Date(u.banned_until).getTime() < Date.now()) return false;
    return true;
  }
  function bannedBadgeHtml() {
    return '<span class="badge badge-ban" title="已禁赛">' + ico('ban', 12) + ' 已禁赛</span>';
  }
  function fetchEventBan(eventId, userId) {
    var sb = supa();
    if (!sb || !eventId || !userId) return Promise.resolve(null);
    return sb.from('event_bans').select('*').eq('event_id', eventId).eq('user_id', userId).maybeSingle()
      .then(function (r) {
        var row = r && !r.error && r.data;
        if (!row) return null;
        if (row.until && new Date(row.until).getTime() < Date.now()) return null;
        return row;
      }).catch(function () { return null; });
  }
  function myBanState() {
    var u = (typeof HWAuth !== 'undefined') ? HWAuth.getSession() : null;
    var sb = supa();
    if (!u || !sb) return Promise.resolve(null);
    return sb.from('site_users').select('banned, banned_reason, banned_until').eq('id', u.id).maybeSingle()
      .then(function (r) { return (r && !r.error && r.data) || null; })
      .catch(function () { return null; });
  }

  /* ---- 候补递补（P13h）：撤销/退出后把 waitlist → pending 并双向通知 ---- */
  function promoteWaitlist(ev) {
    var sb = supa();
    if (!sb || !ev || !ev.id) return Promise.resolve(0);
    var maxSlots = parseInt(ev.max_slots, 10) || 0;
    if (!maxSlots) return Promise.resolve(0);
    return sb.from('event_registrations').select('*').eq('event_id', ev.id)
      .then(function (res) {
        var rows = (res && !res.error && res.data) || [];
        var approved = 0, pending = 0;
        rows.forEach(function (r) {
          if (r.status === 'approved') approved++;
          else if (r.status === 'pending') pending++;
        });
        var room = maxSlots - approved - pending;
        var wl = rows.filter(function (r) { return r.status === 'waitlist'; })
          .sort(function (a, b) { return String(a.created_at || '') < String(b.created_at || '') ? -1 : 1; });
        var up = wl.slice(0, Math.max(0, room));
        if (!up.length) return 0;
        return Promise.all(up.map(function (r) {
          return sb.from('event_registrations').update({ status: 'pending' }).eq('id', r.id)
            .then(function () {
              notifyUser(r.user_id, '候补递补',
                '你在「' + (ev.title || '') + '」的候补已递补为「待审核」，请等待管理员处理。',
                'register.html?event=' + ev.id);
              return 1;
            }).catch(function () { return 0; });
        })).then(function (arr) {
          var n = arr.filter(Boolean).length;
          if (n) notifyAdmins('候补递补待审核', '「' + (ev.title || '') + '」有 ' + n + ' 名候补用户已递补为待审核。', 'admin.html');
          return n;
        });
      }).catch(function () { return 0; });
  }

  /* ---- 全员广播（P13b）：scope = all / members / organizers ---- */
  function broadcastNotifications(scope, title, body, link) {
    var sb = supa();
    if (!sb) return Promise.resolve(0);
    return sb.from('site_users').select('id, role').then(function (res) {
      var rows = (res && !res.error && res.data) || [];
      var ids = rows.filter(function (u) {
        if (scope === 'organizers') return u.role === 'organizer' || u.role === 'admin' || u.role === 'superadmin';
        if (scope === 'members') return !u.role || u.role === 'member';
        return true;
      }).map(function (u) { return u.id; });
      var payloads = ids.map(function (id) {
        return { user_id: id, title: String(title || ''), body: String(body || ''), link: String(link || '') };
      });
      var chunks = [];
      for (var i = 0; i < payloads.length; i += 200) chunks.push(payloads.slice(i, i + 200));
      return chunks.reduce(function (p, ch) {
        return p.then(function (n) {
          return sb.from('notifications').insert(ch)
            .then(function () { return n + ch.length; })
            .catch(function () { return n; });
        });
      }, Promise.resolve(0)).then(function (n) { refreshBell(); return n; });
    }).catch(function () { return 0; });
  }

  function refreshBell() {
    var badge = document.getElementById('nav-bell-badge');
    if (!badge) return;
    var user = (typeof HWAuth !== 'undefined') ? HWAuth.getSession() : null;
    if (!user) { badge.hidden = true; badge.textContent = '0'; return; }
    var sb = supa();
    if (!sb) return;
    sb.from('notifications').select('id').eq('user_id', user.id).eq('read', false)
      .then(function (res) {
        var rows = (res && !res.error && res.data) || [];
        var n = rows.length;
        badge.hidden = n === 0;
        badge.textContent = n > 99 ? '99+' : String(n);
      }).catch(function () {});
  }

  function bellTime(iso) {
    try {
      var d = new Date(iso);
      if (isNaN(d.getTime())) return '';
      return d.toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' });
    } catch (e) { return ''; }
  }

  function renderBellList(rows) {
    var list = document.getElementById('bell-list');
    if (!list) return;
    if (!rows.length) { list.innerHTML = '<div class="bell-empty">暂无通知</div>'; return; }
    list.innerHTML = rows.map(function (n) {
      var tag = n.link ? 'a' : 'div';
      var hrefAttr = n.link ? ' href="' + esc(n.link) + '"' : '';
      return '<' + tag + ' class="bell-item' + (n.read ? '' : ' unread') + '" data-id="' + n.id + '"' + hrefAttr + '>' +
        '<div class="t">' + esc(n.title) + '</div>' +
        (n.body ? '<div class="b">' + esc(n.body) + '</div>' : '') +
        '<div class="time">' + bellTime(n.created_at) + '</div>' +
        '</' + tag + '>';
    }).join('');
    Array.prototype.forEach.call(list.querySelectorAll('.bell-item'), function (el) {
      el.addEventListener('click', function () {
        var sb = supa();
        if (sb) sb.from('notifications').update({ read: true }).eq('id', el.dataset.id)
          .then(function () { refreshBell(); }).catch(function () {});
      });
    });
  }

  function openBell() {
    var panel = document.getElementById('nav-bell-panel');
    if (!panel) return;
    panel.hidden = false;
    var user = (typeof HWAuth !== 'undefined') ? HWAuth.getSession() : null;
    if (!user) { panel.innerHTML = '<div class="bell-empty">登录后接收通知</div>'; return; }
    panel.innerHTML =
      '<div class="bell-head"><span>通知</span>' +
      '<button class="bell-read-all" id="bell-read-all" type="button">全部已读</button></div>' +
      '<div class="bell-list" id="bell-list"><div class="bell-empty">加载中…</div></div>';
    var sb = supa();
    if (!sb) return;
    sb.from('notifications').select('*').eq('user_id', user.id)
      .order('created_at', { ascending: false }).limit(30)
      .then(function (res) {
        var rows = (res && !res.error && res.data) || [];
        renderBellList(rows);
        var all = document.getElementById('bell-read-all');
        if (all) all.addEventListener('click', function (e) {
          e.stopPropagation();
          sb.from('notifications').update({ read: true }).eq('user_id', user.id).eq('read', false)
            .then(function () { refreshBell(); openBell(); }).catch(function () {});
        });
      }).catch(function () {
        var list = document.getElementById('bell-list');
        if (list) list.innerHTML = '<div class="bell-empty">加载失败</div>';
      });
  }

  function buildFooter() {
    var links = FOOTER_LINKS.map(function (l) {
      return '<a href="' + l.href + '">' + l.label + '</a>';
    }).join('');

    var footer = document.createElement('footer');
    footer.className = 'site-footer';
    footer.innerHTML =
      '<div class="footer-inner">' +
      '  <div class="footer-links">' + links + '</div>' +
      '  <div class="footer-meta">' +
      '    <span>HWVCTS</span><span class="pipe">|</span>' +
      '    <span>VALORANT TOURNAMENT</span><span class="pipe">|</span>' +
      '    <span>v3.0</span>' +
      '  </div>' +
      '</div>';
    document.body.appendChild(footer);
  }

  /* ---------------- Permissions ---------------- */
  /* SEC-03：临时管理员有效期以服务端 site_users.temp_admin_until 为准，
     不再信任可被控制台任意篡改的 localStorage.hw_admin_until。 */
  var tempAdminUntilMs = 0;

  function adminRemainingMs() {
    var u = typeof HWAuth !== 'undefined' && HWAuth.getSession ? HWAuth.getSession() : null;
    var serverMs = (u && u.temp_admin_until) ? new Date(u.temp_admin_until).getTime() : 0;
    if (!isFinite(serverMs)) serverMs = 0;
    var best = Math.max(serverMs, tempAdminUntilMs || 0);
    return Math.max(0, best - Date.now());
  }
  function markAdmin(minutes, serverUntilIso) {
    var ms = serverUntilIso ? new Date(serverUntilIso).getTime() : (Date.now() + (minutes || 15) * 60000);
    if (!isFinite(ms)) ms = Date.now() + (minutes || 15) * 60000;
    tempAdminUntilMs = ms;
    var u = typeof HWAuth !== 'undefined' && HWAuth.getSession ? HWAuth.getSession() : null;
    if (u) u.temp_admin_until = new Date(ms).toISOString();
    try { localStorage.removeItem('hw_admin_until'); } catch (e) {}
  }
  /* P13b：角色秩 guest0 member1 organizer2 admin3 superadmin4 */
  var ROLE_RANK = { guest: 0, member: 1, organizer: 2, admin: 3, superadmin: 4 };
  function roleRank(r) { return ROLE_RANK[r] || 0; }
  function sessionRole() {
    var u = typeof HWAuth !== 'undefined' ? HWAuth.getSession() : null;
    return (u && u.role) || 'guest';
  }
  /** 有效秩：临时管理员（markAdmin）按 admin 算，但永不超过 admin */
  function effectiveRank() {
    var r = roleRank(sessionRole());
    if (adminRemainingMs() > 0) r = Math.max(r, 3);
    return Math.min(r, 3 + (roleRank(sessionRole()) >= 4 ? 1 : 0));
  }
  function isRoleAdmin() { return roleRank(sessionRole()) >= 3; }
  function isAdminNow() { return isRoleAdmin() || adminRemainingMs() > 0; }
  function isSuperAdminNow() { return roleRank(sessionRole()) >= 4; }
  /** 至少某角色（组织者以上等判断；临时管理员=admin，不升 superadmin） */
  function atLeast(minRole) { return effectiveRank() >= roleRank(minRole); }

  /* ★ Supabase 连接配置全站唯一出处：其他文件一律经 HWLayout.supa()
     或 HWAuth.getClient() 取得客户端，不得再自带 URL/KEY 副本。 */
  var SUPABASE_URL = 'https://odjmanvkhwiirswscrht.supabase.co';
  var SUPABASE_KEY = 'sb_publishable_LVXTUDdXTQ8vlRS0U0G1xQ_qMnEiylO';
  function supa() {
    if (typeof supabase === 'undefined' || !supabase.createClient) return null;
    if (!supa._c) supa._c = supabase.createClient(SUPABASE_URL, SUPABASE_KEY);
    return supa._c;
  }

  /** Best-effort: promote the logged-in account to role='admin' after a password verify. */
  /**
   * 口令验证通过后把当前账号升为 admin。
   * 优先走服务端 RPC（promote_self_admin，服务端再校验一次口令）；
   * 仅当数据库尚未部署 supabase/install.sql（PGRST202 函数不存在）时，
   * 才回退到旧的前端直写，避免升级期间管理员功能整体失效。
   */
  function promoteRole(pwd) {
    /* Phase 14（V3 权限地基）：管理口令不再把账号永久提升为 admin。
       角色只认 site_users.role（由超管/管理员在权限管理里授予）；
       口令验证通过仅写 15 分钟二次确认会话（调用方 markAdmin），不再回写任何角色。
       保留函数名兼容既有调用方（events/review 口令门禁）。 */
    return Promise.resolve(false);
  }

  /**
   * 五层权限 → 能力集（V3 唯一口径，见 DESIGN.md 14.2）。
   * 旧字段（isAdmin 等）保留兼容；新代码一律查 caps.xxx，不再自拼角色判断。
   * caps 的范围语义：captain=本活动本队，organizer=本活动，admin/superadmin=全站。
   */
  function buildCaps(perms, ev, u) {
    var globalAdmin = !!perms.isAdmin;              /* admin/superadmin（含口令二次确认会话） */
    var organizerHere = !!perms.isOrganizer;        /* 本活动组织者 */
    var captainHere = !!(perms.isCaptain || perms.isEventCaptain);
    var logged = !!u;
    return {
      logged: logged,
      globalAdmin: globalAdmin,
      'event.manage': globalAdmin || organizerHere,
      'event.review': globalAdmin || organizerHere,
      'event.delete': globalAdmin,                  /* 软删对管理员开放；组织者删自己草稿单独判断 */
      'honor.award': globalAdmin || organizerHere,  /* 组织者限本活动、管理员全站 */
      'draft.manage': globalAdmin || organizerHere || captainHere,
      'result.submit': logged,                      /* 范围（本队）在录入页内再收窄 */
      'result.confirm': globalAdmin || organizerHere || captainHere,
      'result.editAll': globalAdmin || organizerHere,
      'members.manage': globalAdmin || organizerHere || captainHere
    };
  }
  function can(perms, cap) { return !!(perms && perms.caps && perms.caps[cap]); }

  var accessCache = {};
  /**
   * @param seasonKey 's6' | 's5'
   * @param ev 可选活动行；提供时额外解析该活动的 event_captains 绑定 → isEventCaptain
   * @returns Promise<{isAdmin, isCaptain, captainTeams, isEventCaptain}>
   */
  function access(seasonKey, ev) {
    seasonKey = (seasonKey || 's6').toLowerCase();
    seasonKey = validSeasonKey(seasonKey);
    var u = typeof HWAuth !== 'undefined' ? HWAuth.getSession() : null;
    var admin = isAdminNow();
    var evId = ev && ev.id ? String(ev.id) : '';
    var userKey = u ? String(u.id) : 'anon';
    var cacheKey = seasonKey + '|' + evId + '|' + userKey + '|' + (admin ? 'a' : '');
    if (accessCache[cacheKey]) return Promise.resolve(accessCache[cacheKey]);

    var base = { isAdmin: admin, isCaptain: false, captainTeams: [], isEventCaptain: admin };
    if (!u) { accessCache[cacheKey] = base; return Promise.resolve(base); }

    var sb = supa();
    if (!sb) { accessCache[cacheKey] = base; return Promise.resolve(base); }

    /* SEC-06：赛季队长严格按不可伪造的 user_id 或已绑定的唯一 game_id 匹配，
       禁止通过自助修改可重复的 nickname 冒充队长权限。 */
    var myGidNorm = u.game_id ? String(u.game_id).trim().toLowerCase() : '';
    function checkTable(table) {
      return sb.from(table).select('*')
        .eq('role', '队长')
        .then(function (res) {
          if (res.error || !res.data) return null;
          return res.data.filter(function (p) {
            if (!p) return false;
            if (u.id != null && p.user_id != null && String(p.user_id) === String(u.id)) return true;
            if (myGidNorm && p.game_id && String(p.game_id).trim().toLowerCase() === myGidNorm) return true;
            return false;
          });
        }).catch(function () { return null; });
    }

    /* 活动队长：event_captains 行与本人严格按 user_id / game_id 匹配（管理员直通） */
    function attachEventCaptain(result) {
      if (!evId) { accessCache[cacheKey] = result; return Promise.resolve(result); }
      if (admin) { result.isEventCaptain = true; accessCache[cacheKey] = result; return Promise.resolve(result); }
      return sb.from('event_captains').select('*').eq('event_id', ev.id)
        .then(function (res) {
          var rows = (res && res.data) || [];
          result.isEventCaptain = rows.some(function (c) {
            if (!c) return false;
            if (u.id != null && c.user_id != null && String(c.user_id) === String(u.id)) return true;
            if (myGidNorm && c.game_id && String(c.game_id).trim().toLowerCase() === myGidNorm) return true;
            return false;
          });
          accessCache[cacheKey] = result;
          return result;
        })
        .catch(function () { accessCache[cacheKey] = result; return result; });
    }

    return checkTable(seasonKey + '_player_stats').then(function (hits) {
      if (hits && hits.length) return hits;
      // 兼容：跨赛季兼任队长不锁死（动态查全部赛季）
      return getSeasonKeys().then(function (keys) {
        var others = keys.filter(function (k) { return k !== seasonKey; });
        var run = Promise.resolve(null);
        others.forEach(function (okKey) {
          run = run.then(function (found) {
            if (found && found.length) return found;
            return checkTable(okKey + '_player_stats');
          });
        });
        return run;
      });
    }).then(function (hits) {
      var result = {
        isAdmin: admin,
        isCaptain: !!(hits && hits.length),
        captainTeams: (hits || []).map(function (p) { return p.team; }).filter(Boolean),
        isEventCaptain: admin,
        isOrganizer: false
      };
      return attachEventCaptain(result).then(function (r2) {
        /* 活动组织者：只获得「本活动」能力组，不再等同全站 isAdmin（V3 五层权限）。
           isEventCaptain 保留置真，兼容活动栏/数据台等按活动口径的入口判断。 */
        if (ev && u && ev.organizer_id != null && String(ev.organizer_id) === String(u.id)) {
          r2.isOrganizer = true;
          r2.isEventCaptain = true;
        }
        r2.caps = buildCaps(r2, ev, u);
        return r2;
      });
    }).catch(function () {
      var fallback = { isAdmin: admin, isCaptain: false, captainTeams: [], isEventCaptain: admin, isOrganizer: false };
      fallback.caps = buildCaps(fallback, ev, (typeof HWAuth !== 'undefined' ? HWAuth.getSession() : null));
      accessCache[cacheKey] = fallback;
      return fallback;
    });
  }

  /* ---------------- Event context ---------------- */
  var evCache = {};
  /** ?event=<numeric id> (or code) → events row, else null. */
  function resolveEvent() {
    var raw;
    try { raw = new URLSearchParams(window.location.search).get('event'); } catch (e) { raw = null; }
    if (!raw) return Promise.resolve(null);
    if (evCache.hasOwnProperty(raw)) return Promise.resolve(evCache[raw]);
    var sb = supa();
    if (!sb) { evCache[raw] = null; return Promise.resolve(null); }

    var q;
    if (/^\d+$/.test(raw)) q = sb.from('events').select('*').eq('id', Number(raw)).maybeSingle();
    else q = sb.from('events').select('*').eq('code', raw).maybeSingle();

    return q.then(function (res) {
      var ev = res.error ? null : (res.data || null);
      evCache[raw] = ev;
      return ev;
    }).catch(function () { evCache[raw] = null; return null; });
  }

  /** 'S6' → 's6' (table prefixes), '' → 's6'. */
  function seasonKey(ev) {
    var s = ev && ev.season ? String(ev.season) : 's6';
    return s.toLowerCase();
  }

  var EV_STATUS_ZH = { draft: '草稿', registration: '报名中', ongoing: '进行中', finished: '已结束', cancelled: '已取消', deleted: '已删除' };

  /* ═══════════════════════════════════════════════════════════════
     evState · 全站唯一的活动状态口径
     ───────────────────────────────────────────────────────────────
     原则：「系统能判断的不留给用户」。时间事实优先于人工字段：
     · 已经过了 end_time          → 已结束（哪怕 status 还是 registration）
     · 已经在 start/end 之间      → 进行中
     · 报名截止时间已过            → 报名已截止（这是原 bug 的根源）
     · 名额已满                    → 名额已满（可候补）
     人工 status 只在时间信息缺失时兜底，管理员的「覆盖」永远优先。

     返回 {
       phase,        // draft|deleted|cancelled|ended|live|closed|full|closing|open|upcoming
       label,        // 徽章文案（已经算好「报名已截止」而不是「报名中」）
       tone,         // quiet|coral|green|gold|danger  → badge-*
       joinable,     // 此刻能不能报名
       blockedReason,// 不能报名时的一句话原因（界面自己说明自己）
       hint,         // 与 phase 无关的补充说明（「还剩 3 小时」「已满，可候补」）
       coarse        // 应写回数据库的粗粒度 status（不变则 null）
     }
     ═══════════════════════════════════════════════════════════════ */
  var EV_TONE = { open: 'coral', closing: 'gold', full: 'gold', closed: 'quiet',
                  live: 'green', ended: 'quiet', upcoming: 'blue',
                  draft: 'quiet', cancelled: 'quiet', deleted: 'quiet' };

  function evPad(n) { return (n < 10 ? '0' : '') + n; }
  function evShort(iso) {
    var d = new Date(iso);
    if (isNaN(d.getTime())) return '';
    return evPad(d.getMonth() + 1) + '-' + evPad(d.getDate()) + ' ' + evPad(d.getHours()) + ':' + evPad(d.getMinutes());
  }
  /* 相对时长：3 小时 / 2 天 / 15 分钟（用于「还剩…」） */
  function evSpan(ms) {
    if (ms <= 0) return '0 分钟';
    var m = Math.floor(ms / 60000);
    if (m < 60) return Math.max(1, m) + ' 分钟';
    var h = Math.round(m / 60);
    if (h < 48) return h + ' 小时';
    return Math.round(h / 24) + ' 天';
  }

  /**
   * @param {object} ev   events 行
   * @param {object} [opts] { regs: 报名行数组（判定满员）, now: Date|string（测试注入） }
   */
  function evState(ev, opts) {
    opts = opts || {};
    ev = ev || {};
    var now = opts.now ? new Date(opts.now) : new Date();
    var nowMs = now.getTime();
    var raw = ev.status || 'registration';
    var start = ev.start_time ? new Date(ev.start_time).getTime() : NaN;
    var end = ev.end_time ? new Date(ev.end_time).getTime() : NaN;
    var dl = ev.reg_deadline ? new Date(ev.reg_deadline).getTime() : NaN;
    var hasStart = !isNaN(start), hasEnd = !isNaN(end), hasDl = !isNaN(dl);

    /* 名额：pending/approved 占位，waitlist 不算（与全站口径一致） */
    var taken = null, maxSlots = parseInt(ev.max_slots, 10) || 0;
    if (opts.regs && maxSlots) {
      taken = opts.regs.filter(function (r) {
        return r.event_id === ev.id && (r.status === 'pending' || r.status === 'approved');
      }).length;
    }
    var full = !!(maxSlots && taken !== null && taken >= maxSlots);

    function out(phase, label, extra) {
      extra = extra || {};
      return {
        phase: phase,
        label: label,
        tone: extra.tone || EV_TONE[phase] || 'quiet',
        joinable: !!extra.joinable,
        blockedReason: extra.blockedReason || '',
        hint: extra.hint || '',
        coarse: extra.coarse === undefined ? null : extra.coarse,
        taken: taken,
        maxSlots: maxSlots
      };
    }

    /* 1. 终态优先：人工状态说了算 */
    if (raw === 'deleted') return out('deleted', '已删除', { blockedReason: '该活动已被删除。' });
    if (raw === 'cancelled') return out('cancelled', '已取消', { blockedReason: '活动已取消。' });
    if (raw === 'draft') return out('draft', '草稿', { blockedReason: '活动尚未发布。' });
    if (raw === 'finished') return out('ended', '已结束', { blockedReason: '活动已结束。' });

    /* 2. 时间事实优先于 registration / ongoing */
    if (hasEnd && nowMs > end) {
      /* 落后的中间态（registration / closed）先补成 finished，一步到位；
         ongoing 本来就是 ongoing，只有以 finished 收尾才算"按时间该到终态"。 */
      return out('ended', '已结束', {
        blockedReason: '活动已于 ' + evShort(ev.end_time) + ' 结束。',
        coarse: raw === 'registration' || raw === 'closed' ? 'finished' : null
      });
    }
    if (hasStart && nowMs >= start) {
      return out('live', '进行中', {
        blockedReason: '活动已开始，报名通道已关闭。',
        coarse: raw === 'registration' || raw === 'closed' ? 'ongoing' : null
      });
    }
    if (raw === 'ongoing') {
      return out('live', '进行中', { blockedReason: '活动已开始，报名通道已关闭。' });
    }

    /* 3. 报名期：把「能不能报」一次算清
       库里已写 closed（报名截止但还没开赛）→ 显示不变，且不再回写（幂等） */
    if (raw === 'closed' || (hasDl && nowMs > dl)) {
      return out('closed', '报名已截止', {
        blockedReason: hasDl ? '报名已于 ' + evShort(ev.reg_deadline) + ' 截止。' : '报名已截止。',
        /* 库里还没写 closed 就交还服务端写；已经写了就不再回写（幂等，不会每 30 秒发一次请求） */
        coarse: raw === 'closed' ? null : 'closed'
      });
    }
    if (full) {
      return out('full', '名额已满', {
        blockedReason: '名额已满。',
        hint: '可加入候补，有人撤回时自动递补。',
        joinable: true          /* 满员仍可进候补流程，register 页据此切「提交候补」 */
      });
    }
    if (hasDl && dl - nowMs < 24 * 3600 * 1000) {
      return out('closing', '即将截止', { joinable: true, hint: '还剩 ' + evSpan(dl - nowMs) });
    }
    if (hasStart && start - nowMs < 48 * 3600 * 1000) {
      return out('closing', '报名中', { joinable: true, hint: evSpan(start - nowMs) + '后开赛' });
    }
    return out('open', '报名中', { joinable: true });
  }

  /* ── 结果状态（三页共用：manage / schedule / matches） ────────────────
     unrecorded 未录入 · pending 待确认 · confirmed 已生效 · locked 已锁定 · rejected 已驳回
     与 manage.html 内的 resultState() 完全同一口径（无状态列的旧数据 = 已生效）。 */
  var RS_ZH = { unrecorded: '未录入', pending: '待确认', confirmed: '已生效', locked: '已锁定', rejected: '已驳回' };
  var RS_TONE = { unrecorded: 'quiet', pending: 'gold', confirmed: 'green', locked: 'blue', rejected: 'danger' };

  function resultStateOf(fixture, hasMaps) {
    if (!fixture) return 'unrecorded';
    var hasScore = fixture.score_a != null && fixture.score_b != null;
    if (!hasScore) return hasMaps ? 'pending' : 'unrecorded';
    var rs = fixture.result_status;
    if (rs === 'locked') return 'locked';
    if (rs === 'pending') return 'pending';
    if (rs === 'rejected') return 'rejected';
    return 'confirmed';
  }

  function resultBadge(st) {
    return '<span class="badge badge-' + (RS_TONE[st] || 'quiet') + '" data-rs="' + st + '">' +
      esc(RS_ZH[st] || st) + '</span>';
  }

  /** 徽章 HTML（全站同一套） */
  function evBadge(ev, opts) {
    var s = evState(ev, opts);
    return '<span class="badge badge-' + s.tone + '" data-ev-phase="' + s.phase + '">' + esc(s.label) + '</span>';
  }

  /** 应回写数据库的粗粒度状态（不变返回 null；供 syncEventStatus 使用） */
  function evStatusTarget(ev, now) {
    return evState(ev, { now: now }).coarse;
  }

  /**
   * 把「时间已经推进但没人改 status」的活动落库（PR 方案 B）。
   * 幂等、低频（默认 10 分钟内不重复）、失败静默——纯前端派生已保证展示正确，
   * 这一步只是让导出的数据、第三方读库与页面看到的一致。
   * 返回 Promise<number>（更新的行数）
   */
  var _syncAt = 0;
  /**
   * 让数据库里的 events.status 追上时间（报名截止 / 开赛 / 结束）。
   *
   * 为什么走 RPC 而不是前端直写：
   *   events 的 RLS 是 for all using(true)，前端直写等于任何登录用户都能改正别人的活动状态。
   *   判定 + 写入都放到 security definer 的 sync_event_status() 里，前端只负责「提醒」。
   *
   * 幂等：10 分钟节流；服务端自己再按时间事实算一遍，算不出来就不动。
   * 失败静默：展示永远由 evState 前端派生保证正确，这一步只是让库里也一致。
   */
  function syncEventStatuses(force) {
    var sb = supa();
    if (!sb || !sb.rpc) return Promise.resolve(0);
    var KEY = 'hw_evsync_at';
    var last = force ? 0 : Math.max(_syncAt, parseInt(sessionStorage.getItem(KEY) || '0', 10) || 0);
    if (Date.now() - last < 10 * 60 * 1000) return Promise.resolve(0);
    _syncAt = Date.now();
    try { sessionStorage.setItem(KEY, String(_syncAt)); } catch (e) { /* private mode */ }
    return sb.rpc('sync_event_status').then(function (r) {
      if (r && r.error) return 0;
      return typeof r.data === 'number' ? r.data : 0;
    }).catch(function () { return 0; });
  }

  /**
   * 全站注册：任何页面打开都会在「窗口聚焦 / 回前台」时让数据库对齐一次。
   * 界面本身由各页面的 clock(tick) 负责；这里只管落库这一件事。
   */
  function autoSyncStatuses() {
    clock({ sync: function () { syncEventStatuses(); } });
  }

  /**
   * Renders the event context bar into #event-bar (pages place the host).
   * opts: { event, active, perms } — perms from access(); perms optional.
   */
  function eventBar(opts) {
    var host = document.getElementById('event-bar');
    if (!host) return;
    opts = opts || {};
    var ev = opts.event;
    if (!ev) {
      /* 无活动：整条隐藏（此刻没用的不出现） */
      host.hidden = true;
      host.innerHTML = '';
      return;
    }
    host.hidden = false;

    var perms = opts.perms || {};
    var id = ev.id;
    var tabs = EV_TABS.filter(function (t) {
      if (t.need === 'staff') return can(perms, 'draft.manage') || perms.isCaptain || perms.isAdmin;
      if (t.need === 'manage') return can(perms, 'result.submit') || perms.isAdmin || perms.isEventCaptain;
      if (t.need === 'admin') return can(perms, 'event.review') || perms.isAdmin;
      return true;
    }).map(function (t) {
      if (t.page === 'events') return '<a class="ev-tab" href="#" data-ev-ov="1">概况</a>';
      var active = document.body.dataset.page === t.page ? ' active' : '';
      var href = t.href.replace('{id}', id);
      return '<a class="ev-tab' + active + '" href="' + href + '">' + t.label + '</a>';
    }).join('');

    var badge = perms.isAdmin ? '<span class="badge badge-coral">ADMIN</span>'
              : (perms.isCaptain || perms.isEventCaptain) ? '<span class="badge badge-blue">CAPTAIN</span>' : '';

    host.innerHTML =
      '<div class="event-bar">' +
      '  <a class="ev-back" href="events.html" title="返回活动大厅">← 活动</a>' +
      '  <span class="ev-identity">' +
      '    <span class="ev-title">' + esc(ev.title) + '</span>' +
      '    <span class="ev-sub">' + esc(String(ev.season || 'S6').toUpperCase()) + ' · <span data-ev-phase="' + evState(ev).phase + '">' + esc(evState(ev).label) + '</span></span>' +
         badge +
      '  </span>' +
      '  <div class="ev-tabs">' + tabs + '</div>' +
      '</div>';

    var ovTab = host.querySelector('[data-ev-ov]');
    if (ovTab) ovTab.addEventListener('click', function (e) { e.preventDefault(); openEventOverview(ev); });
  }

  /* 概况浮层：当前页内展示活动概览（不再跳回活动大厅） */
  function openEventOverview(ev) {
    var old = document.getElementById('ev-overview');
    if (old) old.remove();

    function fmt(t) {
      if (!t) return '';
      var d = new Date(t);
      if (isNaN(d.getTime())) return esc(String(t));
      return esc(d.toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' }));
    }
    function cell(k, v) {
      if (!v) return '';
      return '<div style="background:var(--obsidian);border:1px solid var(--border);border-radius:10px;padding:10px 12px;">' +
        '<div style="font-family:var(--font-mono);font-size: 12px;letter-spacing:.06em;text-transform:uppercase;color:var(--smoke);">' + k + '</div>' +
        '<div style="margin-top:4px;font-size: 15px;color:var(--mist);">' + v + '</div></div>';
    }

    var typeZh = { tournament: '锦标赛', scrim: '训练赛', showmatch: '表演赛', activity: '活动' }[ev.event_type] || ev.event_type || '';
    var evs0 = evState(ev);
    var statusZh = evs0.label;
    var cover = ev.cover_image
      ? '<div style="margin:-28px -28px 16px;overflow:hidden;border-radius:var(--r-card-lg) var(--r-card-lg) 0 0;">' +
        '<img src="' + esc(ev.cover_image) + '" alt="" style="width:100%;height:170px;object-fit:cover;display:block;"></div>'
      : '';

    var m = document.createElement('div');
    m.id = 'ev-overview';
    m.className = 'modal-backdrop';
    m.style.display = 'flex';
    m.style.opacity = '1';
    m.style.visibility = 'visible';
    m.innerHTML =
      '<div class="modal-panel" style="position:relative;" role="dialog" aria-modal="true">' +
      cover +
      '<button class="modal-close" data-ov-close type="button" aria-label="关闭">&times;</button>' +
      '<span class="modal-eyebrow">Overview</span>' +
      '<h2 style="margin:8px 0 6px;font-size:20px;font-weight:600;color:var(--pure-white);">' + esc(ev.title) + '</h2>' +
      '<div style="display:flex;gap:6px;flex-wrap:wrap;margin-bottom:14px;">' +
        (typeZh ? '<span class="badge badge-quiet">' + esc(typeZh) + '</span>' : '') +
        (statusZh ? '<span class="badge badge-' + evs0.tone + '" data-ev-phase="' + evs0.phase + '">' + esc(statusZh) + '</span>' : '') +
        (ev.season ? '<span class="badge badge-quiet">' + esc(String(ev.season).toUpperCase()) + '</span>' : '') +
      '</div>' +
      '<div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;">' +
        cell('开始时间', fmt(ev.start_time)) +
        cell('报名截止', fmt(ev.reg_deadline)) +
        cell('赛制', esc(ev.format || '')) +
        cell('分组', ev.group_count ? (ev.group_count + ' 组') : '') +
        cell('参赛队伍', esc(ev.teams || '')) +
        cell('地点 / 房间', esc(ev.venue || '')) +
      '</div>' +
      (ev.description ? '<p style="font-size: 15px;line-height:1.75;color:var(--ash);margin:14px 0 0;">' + esc(ev.description) + '</p>' : '') +
      (ev.rules
        ? '<div style="font-family:var(--font-mono);font-size: 12px;letter-spacing:.06em;text-transform:uppercase;color:var(--smoke);margin:16px 0 6px;">赛制 / 规则</div>' +
          '<div style="font-size: 15px;line-height:1.7;color:var(--mist);">' + esc(ev.rules) + '</div>'
        : '') +
      '<div class="modal-actions" style="display:flex;gap:10px;justify-content:flex-end;margin-top:20px;">' +
        '<a class="btn btn-ghost" href="events.html?open=' + ev.id + '">完整详情</a>' +
        '<button class="btn btn-primary" data-ov-close type="button">知道了</button>' +
      '</div>' +
      '</div>';

    document.body.appendChild(m);
    m.addEventListener('click', function (e) {
      /* Phase 11：点空白不关闭，仅手动 ×/按钮 */
      if (e.target.closest && e.target.closest('[data-ov-close]')) m.remove();
    });
  }

  /** 赛程时间已过且未录赛果 → 通知双方队长填写（幂等：同场次只发一次） */
  function notifyMatchDue(match, evId) {
    var sb = supa();
    if (!sb || !match) return Promise.resolve(null);
    var title = '赛果待填写：' + (match.team_a || '') + ' vs ' + (match.team_b || '');
    var link = 'manage.html?event=' + (evId || '');
    /* 双方队长 = 该活动下两队报名记录的提交人 + 活动队长表中相关选手 */
    return Promise.all([
      sb.from('event_registrations').select('user_id, team_name')
        .eq('event_id', Number(evId)).in('status', ['approved', 'pending']),
      sb.from('event_captains').select('game_id').eq('event_id', Number(evId))
    ]).then(function (rs) {
      var regs = (rs[0] && !rs[0].error && rs[0].data) || [];
      var caps = (rs[1] && !rs[1].error && rs[1].data) || [];
      var ids = {};
      regs.forEach(function (r) {
        if (r.team_name === match.team_a || r.team_name === match.team_b) ids[r.user_id] = 1;
      });
      var gids = caps.map(function (c) { return c.game_id; }).filter(Boolean);
      if (!gids.length) return Object.keys(ids).map(Number);
      return sb.from('site_users').select('id').in('game_id', gids)
        .then(function (ur) {
          (ur && !ur.error && ur.data || []).forEach(function (u) {
            if (u.id) ids[u.id] = 1;
          });
          return Object.keys(ids).map(Number);
        });
    }).then(function (uids) {
      if (!uids.length) return null;
      return sb.from('notifications').select('id')
        .eq('title', title).in('user_id', uids).limit(1)
        .then(function (ex) {
          if (ex && !ex.error && ex.data && ex.data.length) return null; /* 已通知过 */
          return sb.from('notifications').insert(uids.map(function (id) {
            return { user_id: id, title: title, body: '预定比赛时间已过，尚未录入赛果，请尽快填写。', link: link };
          }));
        });
    }).catch(function () { return null; });
  }

  /* ---------------- Auth chip ---------------- */
  function currentRole() {
    var u = (typeof HWAuth !== 'undefined') ? HWAuth.getSession() : null;
    if (!u) return adminRemainingMs() > 0 ? 'admin' : 'guest';
    if (u.role === 'superadmin') return 'superadmin';
    if (u.role === 'admin') return 'admin';
    if (u.role === 'organizer') return 'organizer';
    if (adminRemainingMs() > 0) return 'admin';
    return 'member';
  }

  function renderAuth() {
    /* 全站鉴权标记：所有页面 body[data-role] = guest|member|organizer|admin */
    if (document.body) document.body.dataset.role = currentRole();
    var host = document.getElementById('nav-auth');
    if (!host) return;

    if (typeof HWAuth === 'undefined') { host.innerHTML = ''; return; }

    var user = HWAuth.getSession();
    if (user) {
      var initial = esc((user.nickname || user.username || '?').charAt(0).toUpperCase());
      var admin = isAdminNow();
      var avUrl = user.avatar || '';
      host.innerHTML =
        '<div class="nav-user-wrap">' +
        '  <button class="nav-user" id="nav-user-btn" type="button" aria-haspopup="true" aria-expanded="false" title="账号菜单' + (admin ? ' · 管理员' : '') + '">' +
        (avUrl
          ? '<img class="nav-avatar nav-avatar-img' + (admin ? ' is-admin' : '') + '" src="' + esc(avUrl) + '" alt="">'
          : '<span class="nav-avatar' + (admin ? ' is-admin' : '') + '">' + initial + '</span>') +
        '    <span class="nav-username">' + esc(user.nickname || user.username) + '</span>' +
        '    <span class="nav-caret">' + ico('chevron-down', 14) + '</span>' +
        '  </button>' +
        '  <div class="nav-menu" id="nav-menu" hidden>' +
        '    <div class="nav-menu-head">' +
        '      <span class="nav-menu-name">' + esc(user.nickname || user.username) + '</span>' +
        '      <span class="badge ' + roleBadgeClass(currentRole()) + '">' + esc(ROLE_ZH[currentRole()] || currentRole()) + '</span>' +
        '    </div>' +
        '    <button type="button" data-act="avatar">' + ico('image', 15) + '头像</button>' +
        '    <button type="button" data-act="account">' + ico('user', 15) + '账号</button>' +
        '    <button type="button" data-act="profile">' + ico('pen-line', 15) + '编辑资料</button>' +
        '    <button type="button" data-act="password">' + ico('key', 15) + '重置密码</button>' +
        '    <button type="button" data-act="logout" class="nav-menu-danger">' + ico('log-out', 15) + '退出登录</button>' +
        '  </div>' +
        '</div>';
      wireAvatarMenu();
    } else {
      host.innerHTML = '<button class="btn btn-primary" id="nav-login-btn" type="button">登录 / 注册</button>';
      var btn = document.getElementById('nav-login-btn');
      if (btn) {
        btn.addEventListener('click', function () {
          HWAuth.openModal({ stay: true })
            .then(function () { renderAuth(); document.dispatchEvent(new CustomEvent('hw:login')); })
            .catch(function () {});
        });
      }
    }
    refreshBell();
  }

  /* ---------------- 头像菜单 + 账号弹框 ---------------- */
  var ROLE_ZH = { guest: '未登录', member: '普通成员', organizer: '活动组织者', admin: '管理员', superadmin: '超级管理员' };
  function roleBadgeClass(r) {
    return r === 'superadmin' ? 'badge-gold'
         : r === 'admin' ? 'badge-coral'
         : r === 'organizer' ? 'badge-blue'
         : 'badge-quiet';
  }

  function wireAvatarMenu() {
    var user = typeof HWAuth !== 'undefined' ? HWAuth.getSession() : null;
    var btn = document.getElementById('nav-user-btn');
    var menu = document.getElementById('nav-menu');
    if (!btn || !menu) return;
    ensureAccountModals();
    /* P13f：本人被禁赛 → 头像角标 + body.user-banned */
    if (user && user.id) {
      myBanState().then(function (d) {
        if (!isBannedUser(d)) return;
        document.body.classList.add('user-banned');
        var chip = document.getElementById('nav-user-btn');
        if (chip && !chip.querySelector('.ban-dot')) {
          chip.insertAdjacentHTML('beforeend',
            '<span class="ban-dot" title="已禁赛' + (d.banned_reason ? '：' + esc(d.banned_reason) : '') + '">' + ico('ban', 12) + '</span>');
        }
      });
    }
    btn.addEventListener('click', function (e) {
      e.stopPropagation();
      var willOpen = menu.hidden;
      menu.hidden = !willOpen;
      btn.setAttribute('aria-expanded', String(willOpen));
      if (willOpen) {
        var closer = function (ev) {
          if (menu.hidden) { document.removeEventListener('click', closer); return; }
          var t = ev.target;
          if (menu.contains(t) || btn.contains(t)) return;
          menu.hidden = true;
          btn.setAttribute('aria-expanded', 'false');
          document.removeEventListener('click', closer);
        };
        document.addEventListener('click', closer);
      }
    });
    menu.addEventListener('click', function (e) {
      var b = e.target.closest ? e.target.closest('button[data-act]') : null;
      if (!b) return;
      menu.hidden = true;
      btn.setAttribute('aria-expanded', 'false');
      accountAction(b.dataset.act);
    });
  }

  function accountAction(act) {
    var u = HWAuth.getSession();
    if (!u) return;
    if (act === 'avatar') {
      var avFileInput = document.getElementById('hw-av-file');
      if (avFileInput) avFileInput.value = '';
      updateAvPreview(u.avatar || '');
      openModalById('hw-av-modal');
    } else if (act === 'account') {
      var rows = [
        ['头像', u.avatar ? '<img src="' + esc(u.avatar) + '" alt="" style="width:34px;height:34px;border-radius:50%;object-fit:cover;vertical-align:middle;">' : esc(initialOf(u))],
        ['用户名', esc(u.username || '')],
        ['昵称', esc(u.nickname || '')],
        ['账号 ID', '<span class="mono">' + u.id + '</span>'],
        ['角色', esc(ROLE_ZH[currentRole()] || currentRole())],
        ['游戏 ID', u.game_id ? esc(u.game_id) : '—'],
        ['个人简介', u.bio ? esc(u.bio) : '—'],
        ['注册时间', esc(u.created_at ? String(u.created_at).slice(0, 10) : '—')]
      ];
      document.getElementById('hw-acct-rows').innerHTML = rows.map(function (r) {
        return '<div style="display:flex; justify-content:space-between; gap:12px; font-size:14px; border-bottom:1px solid var(--border); padding-bottom:8px;">' +
          '<span class="smoke">' + r[0] + '</span><span style="text-align:right; color:var(--mist); min-width:0; word-break:break-all;">' + r[1] + '</span></div>';
      }).join('');
      openModalById('hw-acct-modal');
    } else if (act === 'profile') {
      document.getElementById('hw-prof-nickname').value = u.nickname || '';
      document.getElementById('hw-prof-gameid').value = u.game_id || '';
      document.getElementById('hw-prof-bio').value = u.bio || '';
      openModalById('hw-prof-modal');
    } else if (act === 'password') {
      document.getElementById('hw-pwd-old').value = '';
      document.getElementById('hw-pwd-new').value = '';
      openModalById('hw-pwd-modal');
    } else if (act === 'logout') {
      try { HWAuth.logout(); } catch (e) { /* ignore */ }
      renderAuth();
      toast('已退出登录');
    }
  }

  function initialOf(u) {
    return esc(((u && (u.nickname || u.username)) || '?').charAt(0).toUpperCase());
  }

  function openModalById(id) {
    var m = document.getElementById(id);
    if (m) m.classList.add('visible');
  }
  function closeModalById(id) {
    var m = document.getElementById(id);
    if (m) m.classList.remove('visible');
  }
  function updateAvPreview(url) {
    var pv = document.getElementById('hw-av-preview');
    if (!pv) return;
    if (url) {
      pv.innerHTML = '<img src="' + esc(url) + '" alt="" style="width:100%;height:100%;object-fit:cover;border-radius:50%;">';
    } else {
      var u = HWAuth.getSession() || {};
      pv.textContent = initialOf(u);
    }
  }

  var modalsInjected = false;
  /**
   * 更换游戏 ID（V3 阶段 2）：账号 + 报名档案原子更新，花名册/别名 best-effort，
   * 历史 matches 的 ID 快照不回写（解析时靠别名归一）。新 ID 被占用直接拦截。
   */
  function changeGameId(user, newId) {
    var sb = supa();
    if (!sb) return Promise.reject(new Error('数据连接不可用'));
    var oldId = user.game_id || '';
    var lower = String(newId).toLowerCase();
    var occupied = function (rows, key) {
      return (rows || []).some(function (r) {
        return r && String(r[key] || '').toLowerCase() === lower && String(r.id) !== String(user.id);
      });
    };
    var likePat = String(newId).replace(/[\\%_]/g, function (c) { return '\\' + c; });
    var checks = [
      sb.from('site_users').select('id, game_id').ilike('game_id', likePat).limit(5)
        .then(function (r) { return occupied(r.data, 'game_id'); }).catch(function () { return false; }),
      sb.from('player_id_aliases').select('game_id').ilike('game_id', likePat).limit(1)
        .then(function (r) { return !!(r.data && r.data.length); }).catch(function () { return false; })
    ];
    return Promise.all(checks).then(function (flags) {
      if (flags[0]) throw new Error('该游戏 ID 已被其他账号绑定，如有问题请联系管理员');
      /* flags[1] 别名占用：可能正是本人历史 ID，允许继续（管理员合并场景走后台） */
      return HWAuth.updateProfile({ game_id: newId });
    }).then(function () {
      /* HALF-02：先拿到 player_identities.player_key 再写 player_id_aliases（NOT NULL），
         并同步活跃赛季 *_player_stats.game_id 与 event_captains.game_id，防止队长权限丢失。 */
      var aliasFlow = sb.from('player_identities').upsert({
        user_id: user.id, real_name: user.nickname || user.username || '', current_game_id: newId
      }, { onConflict: 'user_id' }).select('player_key').single()
        .then(function (r) {
          var pk = r && !r.error && r.data && r.data.player_key;
          if (!pk) return;
          var ops = [
            sb.from('player_id_aliases').update({ is_current: false }).eq('player_key', pk)
              .then(function () {
                return sb.from('player_id_aliases').insert([{ game_id: newId, player_key: pk, is_current: true }])
                  .then(function (ir) {
                    if (ir && ir.error) {
                      return sb.from('player_id_aliases').update({ is_current: true, player_key: pk }).ilike('game_id', likePat);
                    }
                  });
              }).catch(function () {})
          ];
          if (oldId && oldId.toLowerCase() !== lower) {
            var oldPat = String(oldId).replace(/[\\%_]/g, function (c) { return '\\' + c; });
            ops.push(
              sb.from('player_id_aliases').insert([{ game_id: oldId, player_key: pk, is_current: false }])
                .then(function (ir) {
                  if (ir && ir.error) {
                    return sb.from('player_id_aliases').update({ is_current: false }).ilike('game_id', oldPat).eq('player_key', pk);
                  }
                }).catch(function () {})
            );
          }
          return Promise.all(ops);
        }, function () {});

      var syncStatsFlow = getSeasons().then(function (list) {
        var activeKeys = (list || []).filter(function (s) { return s && s.status !== 'archived'; })
          .map(function (s) { return validSeasonKey(s.season_key); });
        if (!activeKeys.length) activeKeys = ['s6'];
        var tasks = [];
        activeKeys.forEach(function (sk) {
          var tbl = sk + '_player_stats';
          tasks.push(sb.from(tbl).update({ game_id: newId }).eq('user_id', user.id).then(function () {}, function () {}));
          if (oldId) {
            tasks.push(sb.from(tbl).update({ game_id: newId }).eq('game_id', oldId).then(function () {}, function () {}));
          }
        });
        tasks.push(sb.from('event_captains').update({ game_id: newId }).eq('user_id', user.id).then(function () {}, function () {}));
        if (oldId) {
          tasks.push(sb.from('event_captains').update({ game_id: newId }).eq('game_id', oldId).then(function () {}, function () {}));
        }
        return Promise.all(tasks);
      }, function () {});

      return Promise.all([
        sb.from('reg_profiles').update({ game_id: newId }).eq('user_id', user.id)
          .then(function () {}, function () {}),
        aliasFlow,
        syncStatsFlow,
        writeAudit('gameid.change', 'user', user.id, { old: oldId, next: newId })
      ]).then(function () { return { ok: true }; });
    });
  }


  /* ---------------- 本轮新增：一次性口令 / 赛季 / 审计 / 工具 ---------------- */

  /** 兑换一次性临时管理员口令：成功后开启 15 分钟管理员会话（最高 admin）。 */
  function redeemAdminCode(code) {
    var sb = supa();
    var u = (typeof HWAuth !== 'undefined' && HWAuth.getSession) ? HWAuth.getSession() : null;
    if (!sb) return Promise.resolve({ ok: false, error: '数据连接不可用' });
    if (!u || !u.id) return Promise.resolve({ ok: false, error: '请先登录再兑换口令（口令需绑到账号以便追溯）' });
    var tok = (typeof HWAuth !== 'undefined' && HWAuth.getSessionToken) ? HWAuth.getSessionToken() : '';
    return sb.rpc('redeem_admin_code', { p_code: String(code || '').trim(), p_user_id: u.id, p_session_token: tok })
      .then(function (r) {
        if (r.error) {
          if (/could not find the function|PGRST202|404/i.test(r.error.message || '')) {
            return { ok: false, error: '数据库尚未部署一次性口令，请先执行 supabase/install.sql' };
          }
          return { ok: false, error: r.error.message || '兑换失败' };
        }
        var d = r.data || {};
        if (d.error) return { ok: false, error: d.error };
        markAdmin(15, d.temp_admin_until);
        if (typeof HWAuth !== 'undefined' && HWAuth.refresh) HWAuth.refresh().catch(function () {});
        return { ok: true, temp_admin_until: d.temp_admin_until };
      }, function (e) { return { ok: false, error: (e && e.message) || '兑换失败' }; });
  }

  /** 统一审计写入（走 write_audit_log RPC，best effort，失败不挡业务） */
  function writeAudit(action, targetType, targetId, detail) {
    var sb = supa();
    if (!sb || typeof sb.rpc !== 'function') return Promise.resolve();
    var u = (typeof HWAuth !== 'undefined' && HWAuth.getSession) ? HWAuth.getSession() : null;
    var tok = (typeof HWAuth !== 'undefined' && HWAuth.getSessionToken) ? HWAuth.getSessionToken() : '';
    return sb.rpc('write_audit_log', {
      p_actor_id: u ? u.id : null,
      p_action: action,
      p_target_type: targetType || '',
      p_target_id: String(targetId == null ? '' : targetId),
      p_detail: detail || {},
      p_session_token: tok
    }).then(function () {}, function () {});
  }

  var ACTION_ZH = {
    'account.register': '注册账号', 'account.ban': '封禁账号', 'account.unban': '解除封禁',
    'account.password_change': '修改密码', 'account.self_promote': '口令升级管理员',
    'admin_code.generate': '生成临时口令', 'admin_code.redeem': '兑换临时口令', 'admin_code.revoke': '撤销临时口令',
    'event.delete': '删除活动', 'event.restore': '恢复活动', 'honor.award': '发放荣誉', 'honor.revoke': '撤销荣誉',
    'gameid.change': '修改游戏ID', 'player.resync': '重新同步选手页', 'role.change': '调整角色',
    'points.adjust': '调整积分', 'shop.refund': '商城退款', 'season.create': '新建赛季',
    'season.archive': '归档赛季', 'season.unarchive': '恢复赛季', 'season.current': '设为当前赛季',
    'bet.group_lock': '锁定竞猜组别', 'bet.group_unlock': '解锁竞猜组别',
    'registration.edit': '修改报名', 'team.rename': '队伍改名', 'team.transfer': '队长转让',
    'roster_change.create': '发起人员异动', 'roster_change.party_ok': '异动单方确认',
    'roster_change.ready_admin': '异动待终审', 'roster_change.approve': '异动终审通过',
    'roster_change.reject': '异动驳回/拒绝', 'roster_change.cancel': '撤回异动申请',
    'roster.admin_direct': '管理员直调花名册', 'season.transfer_lock': '锁定换队窗口', 'season.transfer_unlock': '开放换队窗口',
    'comment.hide': '隐藏评论', 'comment.restore': '恢复评论', 'import.create': 'CSV导入赛果', 'import.undo': '撤销CSV导入'
  };

  /* 赛季注册表：拉 seasons 表，失败回退内置 s5/s6（不白屏） */
  var _seasonsCache = null;
  function getSeasons() {
    if (_seasonsCache) return _seasonsCache;
    var fallback = [
      { season_key: 's5', name: '第五赛季', status: 'archived', is_current: false },
      { season_key: 's6', name: '第六赛季', status: 'active', is_current: true }
    ];
    var sb = supa();
    if (!sb) { _seasonsCache = Promise.resolve(fallback); return _seasonsCache; }
    _seasonsCache = sb.from('seasons').select('*').order('id', { ascending: true })
      .then(function (r) {
        if (r.error || !r.data || !r.data.length) return fallback;
        return r.data;
      }, function () { return fallback; });
    return _seasonsCache;
  }
  function clearSeasonsCache() { _seasonsCache = null; }

  /* ---------------- 无畏契约（国服）公共常量与解析 ---------------- */

  var VALORANT_MAPS = [
    '源工重镇', '隐世修所', '霓虹町', '亚海悬城', '幽邃地窟', '森寒冬港',
    '微风岛屿', '莲华古城', '日落之城', '深海明珠', '裂变峡谷', '盐海矿镇', '天枢云阙'
  ];

  var VALORANT_AGENTS = [
    '遐思', '幻棱', '钛狐', '维斯', '暮蝶', '零', '禁灭', '迷核', 'K/O', '壹决',
    '不死鸟', '捷风', '蝰蛇', '雷兹', '炼狱', '猎枭', '奇乐', '芮娜', '铁臂',
    '贤者', '幽影', '尚勃勒', '斯凯', '霓虹', '夜露', '海神', '星礈', '盖可',
    '钢锁', '黑梦'
  ];

  /* FEAT-03：国服全部 30 位英雄官方定位（2026-12，含遐思/迷核/禁灭） */
  var VALORANT_ROLES = ['决斗', '先锋', '控场', '哨卫'];
  var VALORANT_AGENT_ROLES = {
    /* 决斗 (9) */
    '遐思': '决斗', '幻棱': '决斗', '壹决': '决斗', '不死鸟': '决斗', '捷风': '决斗',
    '雷兹': '决斗', '芮娜': '决斗', '霓虹': '决斗', '夜露': '决斗',
    /* 先锋 (7) */
    '钛狐': '先锋', 'K/O': '先锋', '猎枭': '先锋', '铁臂': '先锋', '斯凯': '先锋',
    '盖可': '先锋', '黑梦': '先锋',
    /* 控场 (7) */
    '迷核': '控场', '暮蝶': '控场', '蝰蛇': '控场', '炼狱': '控场', '幽影': '控场',
    '海神': '控场', '星礈': '控场',
    /* 哨卫 (7) */
    '禁灭': '哨卫', '维斯': '哨卫', '零': '哨卫', '奇乐': '哨卫', '贤者': '哨卫',
    '尚勃勒': '哨卫', '钢锁': '哨卫'
  };
  var VALORANT_ROLE_META = {
    '决斗': { label: '决斗', hint: '突破/输出', color: 'var(--tone-coral)' },
    '先锋': { label: '先锋', hint: '信息/开路', color: 'var(--info-blue)' },
    '控场': { label: '控场', hint: '烟位/地形', color: 'var(--tone-gold)' },
    '哨卫': { label: '哨卫', hint: '防守/信息', color: 'var(--success-green)' }
  };

  function getAgentRole(agent) {
    if (!agent) return '';
    var s = String(agent).trim();
    if (VALORANT_AGENT_ROLES[s]) return VALORANT_AGENT_ROLES[s];
    var low = s.toLowerCase();
    for (var k in VALORANT_AGENT_ROLES) {
      if (Object.prototype.hasOwnProperty.call(VALORANT_AGENT_ROLES, k) && k.toLowerCase() === low) {
        return VALORANT_AGENT_ROLES[k];
      }
    }
    return '';
  }

  /** 将报名位置/自由文本/英雄名归一化为标准四大定位数组（去重） */
  function normalizePositions(input) {
    var out = [];
    function add(r) { if (r && out.indexOf(r) === -1) out.push(r); }
    var rawList = Array.isArray(input) ? input : String(input || '').split(/[\/、,，;；|\s+]+/);
    rawList.forEach(function (tok) {
      var s = String(tok || '').trim();
      if (!s) return;
      var byAgent = getAgentRole(s);
      if (byAgent) { add(byAgent); return; }
      var low = s.toLowerCase();
      if (/决斗|一突|二突|突破|duelist/.test(low)) add('决斗');
      if (/先锋|信息|闪光|initiator/.test(low)) add('先锋');
      if (/控场|烟位|烟|controller|smoke/.test(low)) add('控场');
      if (/哨卫|哨位|守卫|sentinel/.test(low)) add('哨卫');
      if (/补位|全能|自由人|flex/.test(low)) {
        add('决斗'); add('先锋'); add('控场'); add('哨卫');
      }
    });
    return out;
  }

  /** 评估单支队伍位置覆盖情况与缺口提示（供分队/阵容展示复用） */
  function analyzeTeamRoles(members) {
    var counts = { '决斗': 0, '先锋': 0, '控场': 0, '哨卫': 0 };
    var primary = { '决斗': 0, '先锋': 0, '控场': 0, '哨卫': 0 };
    var tagged = 0;
    (members || []).forEach(function (m) {
      var src = m && (m.positions || m.player_role || m.agents || m.ch || '');
      var roles = normalizePositions(src);
      if (roles.length) {
        tagged++;
        primary[roles[0]]++;
        roles.forEach(function (r) { counts[r]++; });
      }
    });
    var missing = VALORANT_ROLES.filter(function (r) { return counts[r] === 0; });
    var warnings = [];
    var n = (members || []).length;
    if (tagged > 0 && n >= 2) {
      if (counts['控场'] === 0) warnings.push('缺控场/烟位');
      if (counts['先锋'] === 0 && n >= 3) warnings.push('缺先锋');
      if (counts['哨卫'] === 0 && n >= 4) warnings.push('缺哨卫');
      if (counts['决斗'] === 0 && n >= 3) warnings.push('缺决斗');
      if (primary['决斗'] >= 3) warnings.push('主玩决斗偏多(' + primary['决斗'] + ')');
    }
    return {
      counts: counts,
      primary: primary,
      tagged: tagged,
      missing: missing,
      warnings: warnings,
      ok: tagged > 0 && n >= 4 && missing.length === 0 && primary['决斗'] < 3
    };
  }

  var VALORANT_RANK_TIERS = [
    { tier: 9, name: '赋能战魂', hasSub: false, aliases: ['赋能战魂', '赋能', '无畏战魂', '辐能战魂', '辐能', 'radiant'] },
    { tier: 8, name: '神话',     hasSub: true,  aliases: ['神话', '不朽', 'immortal', 'imm'] },
    { tier: 7, name: '超凡',     hasSub: true,  aliases: ['超凡入圣', '超凡', 'ascendant', 'asc'] },
    { tier: 6, name: '钻石',     hasSub: true,  aliases: ['钻石', 'diamond', 'dia'] },
    { tier: 5, name: '铂金',     hasSub: true,  aliases: ['铂金', '白金', 'platinum', 'plat'] },
    { tier: 4, name: '黄金',     hasSub: true,  aliases: ['黄金', 'gold'] },
    { tier: 3, name: '白银',     hasSub: true,  aliases: ['白银', 'silver'] },
    { tier: 2, name: '青铜',     hasSub: true,  aliases: ['青铜', '黄铜', 'bronze'] },
    { tier: 1, name: '黑铁',     hasSub: true,  aliases: ['黑铁', 'iron'] }
  ];

  var VALORANT_RANKS = (function () {
    var list = ['赋能战魂'];
    ['神话', '超凡', '钻石', '铂金', '黄金', '白银', '青铜', '黑铁'].forEach(function (n) {
      list.push(n + ' 3', n + ' 2', n + ' 1');
    });
    list.push('未定级');
    return list;
  })();

  function _parseSubTier(tail) {
    if (!tail) return { sub: null, rest: '' };
    var t = String(tail).trim();
    var m = /^([123])(?:\b|[^\d]|$)/.exec(t);
    if (m) return { sub: parseInt(m[1], 10), rest: t.slice(1).trim() };
    var map = { '一': 1, '二': 2, '三': 3, 'Ⅰ': 1, 'Ⅱ': 2, 'Ⅲ': 3 };
    if (map[t.charAt(0)]) return { sub: map[t.charAt(0)], rest: t.slice(1).trim() };
    var mr = /^(III|II|I)(?:\b|[^A-Za-z]|$)/i.exec(t);
    if (mr) return { sub: mr[1].length, rest: t.slice(mr[1].length).trim() };
    return { sub: null, rest: t };
  }

  /** 解析段位文本为结构化对象：{ tier, name, sub, rr, rest }；未定级或无法识别返回 null */
  function parseRank(str) {
    if (!str) return null;
    var raw = String(str).trim();
    if (!raw || /^(unranked|未定级|无段位|无)$/i.test(raw)) return null;
    var low = raw.toLowerCase();
    for (var i = 0; i < VALORANT_RANK_TIERS.length; i++) {
      var def = VALORANT_RANK_TIERS[i];
      for (var j = 0; j < def.aliases.length; j++) {
        var al = def.aliases[j];
        var isAscii = /^[a-z]+$/.test(al);
        var idx = -1;
        if (isAscii) {
          var re = new RegExp('(?:^|[^a-z])(' + al + ')(?:$|[^a-z])', 'i');
          var rm = re.exec(low);
          if (rm) {
            var afterStart = rm.index + rm[0].toLowerCase().indexOf(al) + al.length;
            var tailA = raw.slice(afterStart).trim();
            var spA = def.hasSub ? _parseSubTier(tailA) : { sub: null, rest: tailA };
            var rrA = /(\d+)\s*(?:rr|分|胜点)?/i.exec(spA.rest);
            return { tier: def.tier, name: def.name, sub: spA.sub, rr: rrA ? parseInt(rrA[1], 10) : null, rest: spA.rest };
          }
        } else {
          idx = raw.indexOf(al);
          if (idx !== -1) {
            var tail = raw.slice(idx + al.length).trim();
            var sp = def.hasSub ? _parseSubTier(tail) : { sub: null, rest: tail };
            var rrM = /(\d+)\s*(?:rr|分|胜点)?/i.exec(sp.rest);
            return { tier: def.tier, name: def.name, sub: sp.sub, rr: rrM ? parseInt(rrM[1], 10) : null, rest: sp.rest };
          }
        }
      }
    }
    /* 单字简称兜底（如「钻2」「铁1」「铜3」「银2」「金1」） */
    var shortMap = { '钻': [6, '钻石'], '金': [4, '黄金'], '银': [3, '白银'], '铜': [2, '青铜'], '铁': [1, '黑铁'] };
    var ch = raw.charAt(0);
    if (shortMap[ch]) {
      var spS = _parseSubTier(raw.slice(1));
      return { tier: shortMap[ch][0], name: shortMap[ch][1], sub: spS.sub, rr: null, rest: spS.rest };
    }
    return null;
  }

  /** 将历史/外服/英文/中文数字段位规范为国服官方描述（无法识别则原样返回） */
  function normalizeRankCN(str) {
    if (str == null) return '';
    var raw = String(str).trim();
    if (!raw) return '';
    if (/^(unranked|未定级)$/i.test(raw)) return '未定级';
    var p = parseRank(raw);
    if (!p) return raw;
    var out = p.name + (p.sub != null ? ' ' + p.sub : '');
    if (p.rest) out += ' ' + p.rest;
    return out;
  }

  /** 判断历史最高段位是否低于当前段位（任一缺子段位时不误报） */
  function isRankInverted(curStr, histStr) {
    var cur = parseRank(curStr);
    var hist = parseRank(histStr);
    if (!cur || !hist) return false;
    if (hist.tier !== cur.tier) return hist.tier < cur.tier;
    if (hist.sub != null && cur.sub != null && hist.sub !== cur.sub) return hist.sub < cur.sub;
    if (hist.sub === cur.sub && hist.rr != null && cur.rr != null) return hist.rr < cur.rr;
    return false;
  }

  /** 统一解析选手单图数据字符串：
   *  兼容 4 段 'ACS/K/D/A'、5 段 'ACS/K/D/A/FB' 及扩展 6–9 段 'ACS/K/D/A/FB/FD/ADR/KAST/HS' */
  function parsePlayerData(raw) {
    if (raw == null || raw === '') return null;
    var segs = String(raw).split('/');
    if (segs.length < 4) return null;
    var head = segs.slice(0, 4).map(function (s) { return s.trim() === '' ? NaN : Number(s); });
    if (head.some(isNaN)) return null;
    function optNum(idx) {
      if (segs.length <= idx) return { has: false, val: 0 };
      var t = segs[idx].trim().replace(/%$/, '');
      if (t === '' || isNaN(Number(t))) return { has: false, val: 0 };
      return { has: true, val: Number(t) };
    }
    var fb = optNum(4), fd = optNum(5), adr = optNum(6), kast = optNum(7), hs = optNum(8);
    return {
      acs: head[0], k: head[1], d: head[2], a: head[3],
      fb: fb.val, hasFb: fb.has,
      fd: fd.val, hasFd: fd.has,
      adr: adr.has ? adr.val : null,
      kast: kast.has ? kast.val : null,
      hs: hs.has ? hs.val : null,
      hasExt: fd.has || adr.has || kast.has || hs.has
    };
  }

  /** 单图 MVP/SVP 综合评分（用于单场评选与赛季 MVP 榜） */
  function computeMvpScore(st) {
    if (!st) return 0;
    return (st.acs || 0) + ((st.k || 0) - (st.d || 0)) * 4 + (st.a || 0) * 1.5 + (st.fb || 0) * 8 - (st.hasFd ? (st.fd || 0) * 4 : 0);
  }

  /** 统一 CSV 下载：列定义一处维护（cols=[{key,label}]，rows 为对象数组） */
  function downloadCsv(filename, cols, rows) {
    var lines = [(cols || []).map(function (c) { return csvCell(c.label, false); }).join(',')];
    (rows || []).forEach(function (r) {
      lines.push((cols || []).map(function (c) { return csvCell(r[c.key], false); }).join(','));
    });
    var blob = new Blob(['\ufeff' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
    var url = URL.createObjectURL(blob);
    var a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    setTimeout(function () { URL.revokeObjectURL(url); if (a.parentNode) a.parentNode.removeChild(a); }, 100);
  }

  /**
   * 时钟总线：状态是时间的函数，时间在走，界面就得跟着走。
   * 页面只需注册「到点该重算什么」，无需各自 setInterval。
   *
   *   HWLayout.clock(fn)   每 30 秒 + 回到前台/获得焦点时调用 fn()
   *
   * 约定：fn 必须只更新会过期的那几处（原地改文本/类），
   * 不要整体重排列表——重排会闪、会丢焦点、打断用户手上的事。
   */
  var _clockFns = [];
  var _clockTimer = null;
  function clock(fn) {
    if (typeof fn === 'function') fn = { tick: fn };
    if (!fn || (!fn.tick && !fn.sync)) return;
    _clockFns.push(fn);
    var fire = function (f, phase) {
      try {
        if (phase === 'sync') { if (f.sync) f.sync(); else if (f.tick) f.tick(); }
        else if (f.tick) f.tick();
      } catch (e) { /* 单个页面出错不影响其它页面 */ }
    };
    /* 每个注册者都立刻对齐一次自己（页面通常在 load 之后才注册，等 load 会永远等不到）。
       落库有 10 分钟节流，重复对齐不会变成打数据库。 */
    setTimeout(function () { fire(fn, 'sync'); }, 0);
    if (_clockTimer) return;
    /**
     * phase='tick' 每 30 秒 / 回前台：只刷新界面
     * phase='sync' 仅在于「窗口获得焦点」或初次对齐时额外跑一次：允许落库
     * 落库是低频动作，不该每 30 秒打一次数据库。
     */
    var run = function (phase) {
      for (var i = 0; i < _clockFns.length; i++) fire(_clockFns[i], phase);
    };
    var arm = function () {
      _clockTimer = setInterval(function () { if (!document.hidden) run('tick'); }, 30000);
      document.addEventListener('visibilitychange', function () { if (!document.hidden) run('sync'); });
      window.addEventListener('focus', function () { run('sync'); });
    };
    arm();
  }

  /**
   * 统一的加载占位：形状预告内容，而不是「加载中…」四个字。
   * loader(opts) → HTML 字符串
   *   opts.rows  骨架条数量（默认 3）
   *   opts.inline 单行横向（表格/小卡内用）
   *   opts.label 屏幕阅读器文字（默认「正在加载」）
   */
  function loader(opts) {
    opts = opts || {};
    var rows = opts.inline ? 1 : (opts.rows || 3);
    var bars = '';
    for (var i = 0; i < rows; i++) bars += '<div class="sk"></div>';
    return '<div class="sk-loader' + (opts.inline ? ' inline' : '') + '" role="status" aria-live="polite">' +
           bars + '<span class="sr-only">' + esc(opts.label || '正在加载') + '</span></div>';
  }

  /** 统一状态块：empty 暂无数据 / error 加载失败 / forbidden 无权限 */
  function stateHtml(kind, opts) {
    opts = opts || {};
    if (kind === 'error') {
      return '<div class="empty-state"><strong>加载失败</strong><p>' + esc(opts.message || '网络或数据库异常，请稍后重试。') + '</p>' +
        (opts.retryId ? '<button class="btn btn-ghost" type="button" id="' + opts.retryId + '">重试</button>' : '') + '</div>';
    }
    if (kind === 'forbidden') {
      return '<div class="empty-state"><strong>无权限查看</strong><p>' + esc(opts.message || '请先登录，或联系管理员开通权限。') + '</p></div>';
    }
    return '<div class="empty-state"><strong>' + esc(opts.title || '暂无数据') + '</strong><p>' + esc(opts.message || '') + '</p></div>';
  }

  /* 北京时间（Asia/Shanghai）展示/输入换算 */
  function fmtBJ(iso) {
    if (!iso) return '—';
    try {
      var parts = new Intl.DateTimeFormat('zh-CN', { timeZone: 'Asia/Shanghai', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).formatToParts(new Date(iso));
      var o = {}; parts.forEach(function (x) { o[x.type] = x.value; });
      return o.year + '-' + o.month + '-' + o.day + ' ' + o.hour + ':' + o.minute;
    } catch (e) { return String(iso).slice(0, 16).replace('T', ' '); }
  }
  function toBJInputValue(iso) {
    if (!iso) return '';
    try {
      var parts = new Intl.DateTimeFormat('zh-CN', { timeZone: 'Asia/Shanghai', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).formatToParts(new Date(iso));
      var o = {}; parts.forEach(function (x) { o[x.type] = x.value; });
      return o.year + '-' + o.month + '-' + o.day + 'T' + o.hour + ':' + o.minute;
    } catch (e) { return ''; }
  }
  function fromBJInputValue(v) {
    if (!v) return null;
    var d = new Date(v + ':00+08:00');
    return isNaN(d.getTime()) ? null : d.toISOString();
  }

  function ensureAccountModals() {
    if (modalsInjected && document.getElementById('hw-av-modal')) return;
    modalsInjected = true;
    var hostEl = document.createElement('div');
    hostEl.innerHTML =
      /* 头像 */
      '<div class="modal-backdrop" id="hw-av-modal">' +
      '  <div class="modal-panel" style="max-width:430px;">' +
      '    <button class="modal-close" id="hw-av-close" type="button" aria-label="关闭">&times;</button>' +
      '    <span class="eyebrow">Avatar</span>' +
      '    <h3 class="modal-title" style="margin-top:8px;">头像</h3>' +
      '    <div style="display:flex; gap:16px; align-items:center; margin-top:18px;">' +
      '      <span id="hw-av-preview" style="width:64px;height:64px;border-radius:50%;background:var(--ember-hush);color:var(--coral-pulse);display:flex;align-items:center;justify-content:center;font-size:26px;font-weight:600;flex-shrink:0;overflow:hidden;"></span>' +
      '      <div style="flex:1; min-width:0;">' +
      '        <label class="form-label" for="hw-av-file">选择图片（≤5MB，PNG/JPG/WebP）</label>' +
      '        <input class="input" id="hw-av-file" type="file" accept="image/png,image/jpeg,image/webp" style="padding:8px 10px;">' +
      '      </div>' +
      '    </div>' +
      '    <div class="modal-actions">' +
      '      <button class="btn btn-ghost" id="hw-av-clear" type="button">清除</button>' +
      '      <button class="btn btn-primary" id="hw-av-save" type="button">上传头像</button>' +
      '    </div>' +
      '  </div>' +
      '</div>' +
      /* 账号 */
      '<div class="modal-backdrop" id="hw-acct-modal">' +
      '  <div class="modal-panel" style="max-width:430px;">' +
      '    <button class="modal-close" id="hw-acct-close" type="button" aria-label="关闭">&times;</button>' +
      '    <span class="eyebrow">Account</span>' +
      '    <h3 class="modal-title" style="margin-top:8px;">账号</h3>' +
      '    <div id="hw-acct-rows" style="margin-top:16px;"></div>' +
      '    <div class="modal-actions"><button class="btn btn-ghost" id="hw-acct-close-btn" type="button">关闭</button></div>' +
      '  </div>' +
      '</div>' +
      /* 编辑资料 */
      '<div class="modal-backdrop" id="hw-prof-modal">' +
      '  <div class="modal-panel" style="max-width:430px;">' +
      '    <button class="modal-close" id="hw-prof-close" type="button" aria-label="关闭">&times;</button>' +
      '    <span class="eyebrow">Profile</span>' +
      '    <h3 class="modal-title" style="margin-top:8px;">编辑资料</h3>' +
      '    <form id="hw-prof-form" style="margin-top:14px;">' +
      '      <label class="form-label" for="hw-prof-nickname">昵称</label>' +
      '      <input class="input" id="hw-prof-nickname" maxlength="20" placeholder="展示用昵称">' +
      '      <label class="form-label">无畏契约游戏 ID</label>' +
      '      <div style="display:flex; gap:8px; align-items:center; margin-bottom:10px;">' +
      '        <input class="input" id="hw-prof-gameid" maxlength="30" readonly style="flex:1;" placeholder="未填写">' +
      '        <button class="btn btn-ghost btn-sm" type="button" id="hw-prof-gameid-change">更换</button>' +
      '      </div>' +
      '      <p class="smoke" style="font-size:12px; margin:-4px 0 10px;">游戏 ID 是选手页地址，改名走「更换」流程（历史数据自动跟随，旧地址跳转）。</p>' +
      '      <label class="form-label" for="hw-prof-bio">个人简介</label>' +
      '      <textarea class="textarea" id="hw-prof-bio" rows="3" maxlength="120" placeholder="常玩位置 / 段位 / 想组队的队友…"></textarea>' +
      '      <div class="modal-actions">' +
      '        <button class="btn btn-ghost" type="button" id="hw-prof-cancel">取消</button>' +
      '        <button class="btn btn-primary" type="submit">保存</button>' +
      '      </div>' +
      '    </form>' +
      '  </div>' +
      '</div>' +
      /* 重置密码 */
      '<div class="modal-backdrop" id="hw-pwd-modal">' +
      '  <div class="modal-panel" style="max-width:430px;">' +
      '    <button class="modal-close" id="hw-pwd-close" type="button" aria-label="关闭">&times;</button>' +
      '    <span class="eyebrow">Security</span>' +
      '    <h3 class="modal-title" style="margin-top:8px;">重置密码</h3>' +
      '    <form id="hw-pwd-form" style="margin-top:14px;">' +
      '      <label class="form-label" for="hw-pwd-old">原密码</label>' +
      '      <input class="input" id="hw-pwd-old" type="password" placeholder="原密码">' +
      '      <label class="form-label" for="hw-pwd-new">新密码</label>' +
      '      <input class="input" id="hw-pwd-new" type="password" placeholder="至少 6 位">' +
      '      <div class="modal-actions">' +
      '        <button class="btn btn-ghost" type="button" id="hw-pwd-cancel">取消</button>' +
      '        <button class="btn btn-primary" type="submit">确认修改</button>' +
      '      </div>' +
      '    </form>' +
      '  </div>' +
      '</div>' +
      /* 更换游戏 ID */
      '<div class="modal-backdrop" id="hw-gameid-modal">' +
      '  <div class="modal-panel" style="max-width:430px;">' +
      '    <button class="modal-close" id="hw-gameid-close" type="button" aria-label="关闭">&times;</button>' +
      '    <span class="eyebrow">Game ID</span>' +
      '    <h3 class="modal-title" style="margin-top:8px;">更换游戏 ID</h3>' +
      '    <p class="smoke" style="font-size:13px; line-height:1.6;">当前 ID：<strong id="hw-gameid-old" style="color:var(--mist);">—</strong><br>改名后选手页、评论与队长权限会自动跟随，旧地址会跳转到新地址；历史比赛记录保留当时 ID。</p>' +
      '    <form id="hw-gameid-form" style="margin-top:12px;">' +
      '      <label class="form-label" for="hw-gameid-new">新游戏 ID</label>' +
      '      <input class="input" id="hw-gameid-new" maxlength="30" placeholder="例如 Player#CN1">' +
      '      <div class="modal-note" id="hw-gameid-msg" style="text-align:left; min-height:16px;"></div>' +
      '      <div class="modal-actions">' +
      '        <button class="btn btn-ghost" type="button" id="hw-gameid-cancel">取消</button>' +
      '        <button class="btn btn-primary" type="submit" id="hw-gameid-save">确认更换</button>' +
      '      </div>' +
      '    </form>' +
      '  </div>' +
      '</div>';
    while (hostEl.firstChild) document.body.appendChild(hostEl.firstChild);

    /* 关闭：仅手动 ×/取消（Phase 11） */
    [['hw-av-close', 'hw-av-modal'], ['hw-acct-close', 'hw-acct-modal'], ['hw-acct-close-btn', 'hw-acct-modal'],
     ['hw-prof-close', 'hw-prof-modal'], ['hw-prof-cancel', 'hw-prof-modal'],
     ['hw-pwd-close', 'hw-pwd-modal'], ['hw-pwd-cancel', 'hw-pwd-modal'],
     ['hw-gameid-close', 'hw-gameid-modal'], ['hw-gameid-cancel', 'hw-gameid-modal']].forEach(function (pair) {
      var el = document.getElementById(pair[0]);
      if (el) el.addEventListener('click', function () { closeModalById(pair[1]); });
    });
    document.getElementById('hw-av-file').addEventListener('change', function (e) {
      var f = e.target.files && e.target.files[0];
      if (!f) return;
      try { updateAvPreview(URL.createObjectURL(f)); } catch (err) { /* ignore */ }
    });
    document.getElementById('hw-av-save').addEventListener('click', function () {
      var u = HWAuth.getSession();
      if (!u) { toast('请先登录', 'err'); return; }
      var fi = document.getElementById('hw-av-file');
      var f = fi && fi.files && fi.files[0];
      if (!f) { toast('请先选择图片', 'err'); return; }
      if (f.size > 5 * 1024 * 1024) { toast('图片不能超过 5MB', 'err'); return; }
      var sb = typeof HWAuth !== 'undefined' && HWAuth.getClient ? HWAuth.getClient() : null;
      if (!sb || !sb.storage) { toast('存储不可用', 'err'); return; }
      var ext = (String(f.name).match(/\\.[a-z0-9]+$/i) || ['.png'])[0].toLowerCase();
      var path = 'avatar-' + u.id + '-' + Date.now() + ext;
      sb.storage.from('avatars').upload(path, f, { upsert: true, contentType: f.type || 'image/png' })
        .then(function (res) {
          if (res && res.error) throw new Error(res.error.message || '上传失败');
          var pub = sb.storage.from('avatars').getPublicUrl(path);
          var url = pub && pub.data && pub.data.publicUrl ? pub.data.publicUrl : '';
          if (!url) throw new Error('无法获取图片地址');
          return HWAuth.updateProfile({ avatar: url }).then(function () {
            renderAuth(); toast('头像已更新'); closeModalById('hw-av-modal');
          });
        })
        .catch(function (err) { toast('上传失败：' + ((err && err.message) || '未知错误'), 'err'); });
    });
    document.getElementById('hw-av-clear').addEventListener('click', function () {
      HWAuth.updateProfile({ avatar: '' }).then(function () {
        renderAuth(); toast('头像已清除'); closeModalById('hw-av-modal');
      }).catch(function (err) { toast((err && err.message) || '保存失败', 'err'); });
    });
    document.getElementById('hw-prof-form').addEventListener('submit', function (e) {
      e.preventDefault();
      HWAuth.updateProfile({
        nickname: document.getElementById('hw-prof-nickname').value.trim(),
        bio: document.getElementById('hw-prof-bio').value.trim()
      }).then(function () {
        renderAuth(); toast('资料已保存'); closeModalById('hw-prof-modal');
        try { document.dispatchEvent(new CustomEvent('hw:profile')); } catch (err) { /* ignore */ }
      }).catch(function (err) { toast((err && err.message) || '保存失败', 'err'); });
    });
    var changeBtn = document.getElementById('hw-prof-gameid-change');
    if (changeBtn) changeBtn.addEventListener('click', function () {
      var u = HWAuth.getSession();
      document.getElementById('hw-gameid-old').textContent = (u && u.game_id) || '（未填写）';
      document.getElementById('hw-gameid-new').value = '';
      document.getElementById('hw-gameid-msg').textContent = '';
      closeModalById('hw-prof-modal');
      openModalById('hw-gameid-modal');
    });
    var gameForm = document.getElementById('hw-gameid-form');
    if (gameForm) gameForm.addEventListener('submit', function (e) {
      e.preventDefault();
      var u = HWAuth.getSession();
      if (!u) { toast('请先登录', 'err'); return; }
      var newId = document.getElementById('hw-gameid-new').value.trim();
      var msg = document.getElementById('hw-gameid-msg');
      var saveBtn = document.getElementById('hw-gameid-save');
      if (!newId) { msg.textContent = '请输入新游戏 ID'; return; }
      if (newId === (u.game_id || '')) { msg.textContent = '与当前 ID 相同，无需更换'; return; }
      /* 频率限制：非管理员 30 天一次 */
      try {
        var last = +(localStorage.getItem('hw_gameid_changed_at') || 0);
        if (!isAdminNow() && last && Date.now() - last < 30 * 864e5) {
          msg.textContent = '自助改名 30 天内只能更换一次，如需再次更换请联系管理员';
          return;
        }
      } catch (err) { /* ignore */ }
      saveBtn.disabled = true; msg.textContent = '校验中…';
      changeGameId(u, newId).then(function (res) {
        saveBtn.disabled = false;
        renderAuth();
        document.getElementById('hw-prof-gameid').value = newId;
        msg.textContent = '';
        try { localStorage.setItem('hw_gameid_changed_at', String(Date.now())); } catch (err) { /* ignore */ }
        toast(res && res.warning ? res.warning : '游戏 ID 已更换，选手页已同步');
        closeModalById('hw-gameid-modal');
        openModalById('hw-prof-modal');
        try { document.dispatchEvent(new CustomEvent('hw:profile')); } catch (err) { /* ignore */ }
      }).catch(function (err) {
        saveBtn.disabled = false;
        msg.textContent = (err && err.message) || '更换失败，请重试';
      });
    });
    document.getElementById('hw-pwd-form').addEventListener('submit', function (e) {
      e.preventDefault();
      HWAuth.changePassword(
        document.getElementById('hw-pwd-old').value,
        document.getElementById('hw-pwd-new').value
      ).then(function () {
        toast('密码修改成功');
        document.getElementById('hw-pwd-old').value = '';
        document.getElementById('hw-pwd-new').value = '';
        closeModalById('hw-pwd-modal');
      }).catch(function (err) { toast((err && err.message) || '修改失败', 'err'); });
    });
  }

  /* ---------------- 统一确认弹窗（替代原生 confirm） ----------------
   * 原生 confirm 会冻结页面、样式与站点割裂；这里用同一套弹窗语言，
   * 默认聚焦「取消」，危险操作用红色主按钮。Promise 化，调用方 .then(ok => ...)。
   */
  function confirmDialog(opts) {
    opts = opts || {};
    return new Promise(function (resolve) {
      var existing = document.getElementById('hw-confirm');
      if (existing && existing.parentNode) existing.parentNode.removeChild(existing);

      var bd = document.createElement('div');
      bd.className = 'modal-backdrop';
      bd.id = 'hw-confirm';
      bd.innerHTML =
        '<div class="modal-panel" role="dialog" aria-modal="true" aria-labelledby="hw-confirm-title" style="max-width:420px;">' +
        '  <button class="modal-close" id="hw-confirm-x" type="button" aria-label="关闭">&times;</button>' +
        '  <span class="eyebrow">Confirm</span>' +
        '  <h3 id="hw-confirm-title" class="modal-title" style="margin:8px 0 10px;font-size:18px;">' +
              esc(opts.title || '确认操作') + '</h3>' +
        '  <p style="margin:0 0 20px;color:var(--ash);font-size:14px;line-height:1.7;">' +
              esc(opts.message || '') + '</p>' +
        '  <div style="display:flex;gap:10px;justify-content:flex-end;">' +
        '    <button class="btn btn-ghost" id="hw-confirm-no" type="button">' +
              esc(opts.cancelText || '取消') + '</button>' +
        '    <button class="btn ' + (opts.danger ? 'btn-danger' : 'btn-primary') + '" id="hw-confirm-yes" type="button">' +
              esc(opts.okText || '确认') + '</button>' +
        '  </div>' +
        '</div>';
      document.body.appendChild(bd);

      var settled = false;
      function finish(ok) {
        if (settled) return;
        settled = true;
        bd.classList.remove('visible');
        setTimeout(function () {
          if (bd.parentNode) bd.parentNode.removeChild(bd);
        }, 320);
        resolve(ok);
      }
      document.getElementById('hw-confirm-yes').addEventListener('click', function () { finish(true); });
      document.getElementById('hw-confirm-no').addEventListener('click', function () { finish(false); });
      document.getElementById('hw-confirm-x').addEventListener('click', function () { finish(false); });

      /* 下一帧再加 visible，保证进场动画一定播得出来 */
      requestAnimationFrame(function () {
        requestAnimationFrame(function () {
          bd.classList.add('visible');
          var no = document.getElementById('hw-confirm-no');
          if (no) no.focus();
        });
      });
    });
  }

  /* ---------------- Global modal behaviour ----------------
   * 所有页面共用：打开弹窗时锁定背景滚动、Esc 关闭、Tab 焦点圈在弹窗内。
   * 关闭仍然只认 × / 取消按钮，不恢复「点空白关闭」。
   */
  function topModal() {
    /* .hw-auth-backdrop 是 js/auth.js 注入的登录框，同样纳入滚动锁 / Esc / 焦点圈 */
    var all = document.querySelectorAll('.modal-backdrop.visible, .hw-auth-backdrop.visible');
    return all.length ? all[all.length - 1] : null;
  }
  function modalFocusables(root) {
    if (!root) return [];
    var sel = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), ' +
      'textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';
    return Array.prototype.slice.call(root.querySelectorAll(sel)).filter(function (el) {
      return !el.hidden && el.getClientRects().length > 0;
    });
  }
  function syncModalState() {
    var open = topModal();
    var hasLock = document.body.classList.contains('modal-open');
    if (!!open !== hasLock) document.body.classList.toggle('modal-open', !!open);
    if (open && !open.contains(document.activeElement)) {
      var f = modalFocusables(open);
      if (f.length) {
        setTimeout(function () {
          if (topModal() === open && !open.contains(document.activeElement)) f[0].focus();
        }, 30);
      }
    }
  }
  function initModalBehaviour() {
    if (typeof MutationObserver === 'undefined') return;
    var obs = new MutationObserver(syncModalState);
    obs.observe(document.body, { attributes: true, subtree: true, attributeFilter: ['class'] });
    syncModalState();
    document.addEventListener('keydown', function (e) {
      var m = topModal();
      if (!m) return;
      if (e.key === 'Escape') {
        e.preventDefault();
        /* 优先触发弹窗自带的关闭按钮，保留页面各自的清理逻辑（表单重置、revokeObjectURL 等） */
        var closer = m.querySelector('.modal-close, [data-ov-close], .gm-close, .hw-auth-close');
        if (closer) closer.click();
        else m.classList.remove('visible');
        syncModalState();
        return;
      }
      if (e.key !== 'Tab') return;
      var f = modalFocusables(m);
      if (!f.length) return;
      var first = f[0], last = f[f.length - 1];
      var inside = m.contains(document.activeElement);
      if (e.shiftKey && (!inside || document.activeElement === first)) {
        e.preventDefault(); last.focus();
      } else if (!e.shiftKey && (!inside || document.activeElement === last)) {
        e.preventDefault(); first.focus();
      }
    });
  }

  /* ---------------- boot ---------------- */
  var layoutInited = false;
  function init() {
    if (layoutInited) return;
    layoutInited = true;
    if (typeof HWAuth !== 'undefined' && !HWAuth.getSession()) {
      try { HWAuth.init(); } catch (e) { /* offline */ }
      if (HWAuth.sessionExpired && HWAuth.sessionExpired()) {
        /* 会话过期（7 天未活动 / 满 30 天）：原地提示重登，不丢当前页面 */
        setTimeout(function () {
          toast('登录已过期，请重新登录（登录后仍在本页）', 'info');
          if (HWAuth.openModal) HWAuth.openModal({ stay: true }).catch(function () {});
        }, 600);
      }
    }
    buildNav();
    buildFooter();
    renderAuth();
    initModalBehaviour();
    if (typeof HWAuth !== 'undefined' && HWAuth.on) {
      HWAuth.on(function (evt) {
        if (evt === 'login' || evt === 'logout') renderAuth();
      });
    }
    document.addEventListener('hw:admin', function () { renderAuth(); });
    /* 全站：⌘K / Ctrl+K 快速搜索选手、队伍、活动与页面 */
    document.addEventListener('keydown', function (e) {
      if ((e.metaKey || e.ctrlKey) && String(e.key || '').toLowerCase() === 'k') {
        e.preventDefault();
        openQuickSearch();
      }
    });
    /* PWA 离线外壳注册（仅 https / localhost，测试环境静默跳过） */
    try {
      if (typeof navigator !== 'undefined' && navigator.serviceWorker &&
          (location.protocol === 'https:' || location.hostname === 'localhost' || location.hostname === '127.0.0.1') &&
          !/example\.test$/i.test(location.hostname)) {
        window.addEventListener('load', function () {
          navigator.serviceWorker.register('./sw.js').catch(function () {});
        });
      }
    } catch (e) {}
    /* 全站：窗口聚焦 / 回前台时让数据库里的活动状态追上时间（10 分钟节流，失败静默） */
    autoSyncStatuses();
  }

  var _qsCache = null;
  var _qsStatic = [
    { kind: '页面', title: '主页', sub: '赛事总览', href: 'index.html' },
    { kind: '页面', title: '活动中心', sub: '全部赛季与赛事活动', href: 'events.html' },
    { kind: '页面', title: '在线地图 BP（Veto）', sub: 'BO1 / BO3 / BO5 禁选与选边', href: 'veto.html' },
    { kind: '页面', title: '赛程与积分榜', sub: '小组赛 / 淘汰赛对阵', href: 'schedule.html' },
    { kind: '页面', title: '比赛记录', sub: '单图战绩、半场比分与 MVP', href: 'matches.html' },
    { kind: '页面', title: '数据中心 · 选手', sub: '历届选手档案与对比', href: 'players.html' },
    { kind: '页面', title: '赛季数据汇总', sub: '榜单、对比与赛季荣誉', href: 'summary.html' },
    { kind: '页面', title: '积分竞猜', sub: '胜负预测、趣味盘口与连胜榜', href: 'betting.html' },
    { kind: '页面', title: '在线分队抽签', sub: '队长选人与位置平衡提示', href: 'draft.html' },
    { kind: '页面', title: '赛果录入数据台', sub: '队长 / 管理员录入战绩', href: 'manage.html' },
    { kind: '页面', title: '积分商店', sub: '兑换周边与虚拟权益', href: 'shop.html' },
    { kind: '页面', title: '管理后台', sub: '审批、账号与赛季维护', href: 'admin.html' }
  ];

  function loadQuickSearchIndex_() {
    if (_qsCache) return Promise.resolve(_qsCache);
    var client = supa();
    if (!client) return Promise.resolve(_qsStatic.slice());
    return Promise.all([
      client.from('events').select('id, title, code, season, status').order('id', { ascending: false }).limit(30).then(function (r) { return (r && r.data) || []; }, function () { return []; }),
      client.from('s6_player_ids').select('name, team, "group"').limit(300).then(function (r) { return (r && r.data) || []; }, function () { return []; }),
      client.from('reg_profiles').select('real_name, game_id').limit(300).then(function (r) { return (r && r.data) || []; }, function () { return []; })
    ]).then(function (arr) {
      var items = _qsStatic.slice();
      var seenTeam = {}, seenPlayer = {};
      arr[0].forEach(function (ev) {
        items.push({ kind: '活动', title: ev.title || ev.code || ('活动 #' + ev.id), sub: (ev.season || '').toUpperCase(), href: 'events.html?open=' + ev.id });
      });
      arr[1].forEach(function (p) {
        if (p.team && !seenTeam[p.team]) {
          seenTeam[p.team] = 1;
          items.push({ kind: '队伍', title: p.team, sub: (p.group ? p.group + ' · ' : '') + 'S6 战队', href: 'team.html?season=s6&name=' + encodeURIComponent(p.team) });
        }
        if (p.name && !seenPlayer[p.name.toLowerCase()]) {
          seenPlayer[p.name.toLowerCase()] = 1;
          items.push({ kind: '选手', title: p.name, sub: (p.team || '自由人') + (p.group ? ' · ' + p.group : ''), href: 'player.html?name=' + encodeURIComponent(p.name) });
        }
      });
      arr[2].forEach(function (rp) {
        var key = String(rp.game_id || rp.real_name || '').trim();
        if (!key || seenPlayer[key.toLowerCase()]) return;
        seenPlayer[key.toLowerCase()] = 1;
        items.push({ kind: '选手', title: rp.game_id || rp.real_name, sub: rp.real_name && rp.game_id && rp.real_name !== rp.game_id ? rp.real_name : '注册选手', href: 'player.html?name=' + encodeURIComponent(key) });
      });
      _qsCache = items;
      return items;
    }, function () { return _qsStatic.slice(); });
  }

  function openQuickSearch() {
    var existing = document.getElementById('hw-quick-search');
    if (existing) { existing.remove(); return; }
    var ov = document.createElement('div');
    ov.id = 'hw-quick-search';
    ov.className = 'modal-backdrop visible';
    ov.setAttribute('role', 'dialog');
    ov.setAttribute('aria-modal', 'true');
    ov.setAttribute('aria-label', '全站快速搜索');
    ov.innerHTML =
      '<div class="modal-panel" style="max-width:540px;padding:18px;">' +
      '  <div style="display:flex;align-items:center;gap:8px;">' +
      '    <input id="hw-qs-input" class="input" type="search" aria-label="搜索选手、队伍、活动或页面" placeholder="输入选手 ID、队名、活动名或页面…（↑↓ 选择，Enter 跳转，Esc 关闭）" style="flex:1;height:40px;font-size:14px;">' +
      '    <button type="button" class="btn btn-ghost btn-sm" id="hw-qs-close" aria-label="关闭搜索">Esc</button>' +
      '  </div>' +
      '  <div class="hw-qs-list" id="hw-qs-list"></div>' +
      '</div>';
    document.body.appendChild(ov);
    var inp = document.getElementById('hw-qs-input');
    var listEl = document.getElementById('hw-qs-list');
    var close = function () { if (ov.parentNode) ov.parentNode.removeChild(ov); };
    document.getElementById('hw-qs-close').addEventListener('click', close);
    ov.addEventListener('click', function (e) { if (e.target === ov) close(); });

    var activeIdx = 0;
    var curItems = _qsStatic.slice(0, 8);
    var allItems = _qsStatic.slice();

    function render(q) {
      var kw = String(q || '').trim().toLowerCase();
      curItems = kw
        ? allItems.filter(function (x) {
            return (x.title + ' ' + x.sub + ' ' + x.kind).toLowerCase().indexOf(kw) >= 0;
          }).slice(0, 14)
        : allItems.slice(0, 10);
      if (activeIdx >= curItems.length) activeIdx = 0;
      listEl.innerHTML = curItems.length
        ? curItems.map(function (x, i) {
            return '<a class="hw-qs-item' + (i === activeIdx ? ' active' : '') + '" href="' + esc(x.href) + '">' +
              '<span><strong>' + esc(x.title) + '</strong> <span class="smoke" style="font-size:12px;margin-left:6px;">' + esc(x.sub || '') + '</span></span>' +
              '<span class="hw-qs-kind">' + esc(x.kind) + '</span></a>';
          }).join('')
        : '<div class="smoke" style="text-align:center;padding:24px 0;font-size:13px;">未找到匹配「' + esc(q) + '」的结果</div>';
    }
    render('');
    inp.focus();
    loadQuickSearchIndex_().then(function (idx) { allItems = idx; render(inp.value); });
    inp.addEventListener('input', function () { activeIdx = 0; render(inp.value); });
    inp.addEventListener('keydown', function (e) {
      if (e.key === 'Escape') { e.preventDefault(); close(); return; }
      if (e.key === 'ArrowDown') { e.preventDefault(); if (curItems.length) { activeIdx = (activeIdx + 1) % curItems.length; render(inp.value); } return; }
      if (e.key === 'ArrowUp') { e.preventDefault(); if (curItems.length) { activeIdx = (activeIdx - 1 + curItems.length) % curItems.length; render(inp.value); } return; }
      if (e.key === 'Enter' && curItems[activeIdx]) { e.preventDefault(); window.location.href = curItems[activeIdx].href; }
    });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }

  window.HWLayout = {
    SUPABASE_URL: SUPABASE_URL,
    SUPABASE_KEY: SUPABASE_KEY,
    supa: supa,
    redeemAdminCode: redeemAdminCode,
    writeAudit: writeAudit,
    ACTION_ZH: ACTION_ZH,
    getSeasons: getSeasons,
    clearSeasonsCache: clearSeasonsCache,
    VALORANT_MAPS: VALORANT_MAPS,
    VALORANT_AGENTS: VALORANT_AGENTS,
    VALORANT_ROLES: VALORANT_ROLES,
    VALORANT_AGENT_ROLES: VALORANT_AGENT_ROLES,
    VALORANT_ROLE_META: VALORANT_ROLE_META,
    getAgentRole: getAgentRole,
    normalizePositions: normalizePositions,
    analyzeTeamRoles: analyzeTeamRoles,
    VALORANT_RANKS: VALORANT_RANKS,
    parseRank: parseRank,
    normalizeRankCN: normalizeRankCN,
    isRankInverted: isRankInverted,
    parsePlayerData: parsePlayerData,
    computeMvpScore: computeMvpScore,
    escHtml: esc,
    downloadCsv: downloadCsv,
    stateHtml: stateHtml,
    fmtBJ: fmtBJ,
    toBJInputValue: toBJInputValue,
    fromBJInputValue: fromBJInputValue,
    adminRemainingMs: adminRemainingMs,
    renderAuth: renderAuth,
    evState: evState,
    evBadge: evBadge,
    evStatusTarget: evStatusTarget,
    resultStateOf: resultStateOf,
    resultBadge: resultBadge,
    RS_ZH: RS_ZH,
    syncEventStatuses: syncEventStatuses,
    bump: bump,
    clock: clock,
    autoSyncStatuses: autoSyncStatuses,
    loader: loader,
    reveal: reveal,
    stagger: stagger,
    viewSwap: viewSwap,
    setNum: setNum,
    confirmDialog: confirmDialog,
    openQuickSearch: openQuickSearch,
    skeletonRows: skeletonRows,
    skeletonCards: skeletonCards,
    NAV: NAV,
    FOOTER_LINKS: FOOTER_LINKS,
    getTheme: getTheme,
    setTheme: setTheme,
    access: access,
    isAdminNow: isAdminNow,
    can: can,
    markAdmin: markAdmin,
    promoteRole: promoteRole,
    changeGameId: changeGameId,
    resolveEvent: resolveEvent,
    seasonKey: seasonKey,
    validSeasonKey: validSeasonKey,
    seasonTable: seasonTable,
    getSeasonKeys: getSeasonKeys,
    eventBar: eventBar,
    toast: toast,
    ico: ico,
    getRole: currentRole,
    roleRank: roleRank,
    atLeast: atLeast,
    isSuperAdminNow: isSuperAdminNow,
    recalcBalance: recalcBalance,
    recalcBalanceClient: recalcBalanceClient,
    recalcAfterScoreChange: recalcAfterScoreChange,
    exportCsv: exportCsv,
    exportIcs: exportIcs,
    isBannedUser: isBannedUser,
    bannedBadgeHtml: bannedBadgeHtml,
    fetchEventBan: fetchEventBan,
    myBanState: myBanState,
    promoteWaitlist: promoteWaitlist,
    broadcastNotifications: broadcastNotifications,
    notifyUser: notifyUser,
    notifyAdmins: notifyAdmins,
    notifyMatchDue: notifyMatchDue,
    roleBadgeClass: roleBadgeClass,
    ROLE_ZH: ROLE_ZH,
    refreshBell: refreshBell
  };
})();
