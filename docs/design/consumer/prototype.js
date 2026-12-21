// Synthetic scenarios only. State lives in memory for this page, resetting on each scene jump.
const scenes = [
  ['home', '日常使用', '主窗口'],
  ['welcome', '首次使用', '开始'],
  ['offline', '还没连接 VPN'],
  ['empty', '第一条规则'],
  ['connections', '切换连接', '连接'],
  ['file', '导入 WireGuard'],
  ['preview', '核对配置'],
  ['invalid', '配置不兼容'],
  ['wg', '办公网络'],
  ['reselect', '补充原始文件'],
  ['add', '添加网站', '规则'],
  ['batch', '批量添加'],
  ['profiles', '方案管理'],
  ['transfer', '导入规则'],
  ['apps', '已保存的应用'],
  ['pick', '选择应用'],
  ['unsupported', '规则未支持'],
  ['permit', '允许辅助服务', '开启与停止'],
  ['denied', '权限未允许'],
  ['review', '确认本次分流'],
  ['running', '分流已开启'],
  ['stop', '停止分流'],
  ['stopped', '已停止分流'],
  ['conflict', '请先断开其他 VPN'],
  ['extension', '允许 VPN 扩展'],
  ['wgreview', '确认连接'],
  ['pending', '等待连接确认'],
  ['wgactive', '仅部分地址走 VPN'],
  ['general', '通用', '设置'],
  ['networks', 'VPN 连接'],
  ['rules', '分流规则'],
  ['security', '网络与安全'],
  ['about', '关于'],
  ['failure', '连接失败', '异常与恢复'],
  ['recovery', '网络需要检查'],
  ['compare', '核对更改'],
  ['restored', '检查通过'],
  ['diagnostics', '诊断摘要'],
  ['menubar', '菜单栏', '窗口与外观'],
  ['quit', '退出确认'],
  ['dark', '深色外观'],
]
const $ = (selector) => document.querySelector(selector)
const esc = (t) =>
  String(t).replace(
    /[&<>"']/g,
    (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c],
  )
const button = (act, text, cls = '', title = '', extra = '') =>
  `<button type="button" data-act="${act}" class="${cls}" ${title ? 'aria-label="' + esc(title) + '" title="' + esc(title) + '"' : ''} ${extra}>${text}</button>`
const btn = (act, text, svg = '', cls = '', extra = '') =>
  button(act, (svg ? icon(svg, 17, 2) : '') + text, 'btn ' + cls, '', extra)
const ib = (act, svg, title, cls = '') => button(act, icon(svg, 19), 'iconbtn ' + cls, title)
const tile = (svg, cls = '') =>
  `<span class="tile ${cls}">${icon(svg, cls.includes('big') ? 27 : 21, 1.9)}</span>`
const pill = (act, checked, title, lock = false) =>
  button(act, '', 'switch', title, `role="switch" aria-checked="${checked}" ${lock ? 'disabled' : ''}`)
const note = (svg, text, color = '', action = '') =>
  `<div class="note ${color}">${icon(svg, 17)}<div class="fill">${text}</div>${action}</div>`
const traffic = () =>
  `<div class="traffic">${button('closewindow', icon('close', 10, 2.3), '', '关闭窗口')}${button('closewindow', icon('minus', 10, 2.3), '', '最小化')}${button('zoom', icon('plus', 10, 2.3), '', '切换窗口大小')}</div>`
const brand = `<div class="brand">${owl}VPN Splitter</div>`
const inventory = [
  ['轻听音乐', 'music', 'coral'],
  ['云朵网盘', 'cloud', 'blue'],
  ['纸间笔记', 'doc', ''],
  ['小岛聊天', 'chat', 'mint'],
  ['山海地图', 'map', 'cyan'],
  ['影厅视频', 'play', ''],
]
const presets = [
  ['music.example.com', 'music', 'coral', true],
  ['drive.example.com', 'cloud', 'blue', true],
  ['192.0.2.18', 'server', 'cyan', true],
  ['docs.example.com', 'doc', '', false],
  ['198.51.100.0/24', 'network', 'mint', false],
]
const wgRules = [
  ['10.20.1.7', 'server', 'cyan', true],
  ['10.20.2.0/24', 'network', 'mint', true],
  ['10.20.1.25', 'server', 'cyan', false],
]
const settingsTabs = [
  ['general', 'gear', '通用'],
  ['networks', 'vpn', 'VPN 连接'],
  ['rules', 'rule', '分流规则'],
  ['security', 'shield', '网络与安全'],
  ['about', 'info', '关于'],
]
let scene = 0,
  s,
  timer,
  toastTimer,
  theme = 'light',
  size = 'standard'
function bundle(name, rules = [], apps = []) {
  return { name, rules: structuredClone(rules), apps: [...apps] }
}
function initial() {
  return {
    mode: 'ext',
    tab: 'sites',
    modal: '',
    menu: '',
    first: false,
    active: false,
    problem: false,
    online: true,
    wgReady: true,
    approved: true,
    extension: false,
    raw: false,
    auto: true,
    menubar: true,
    remind: true,
    search: false,
    query: '',
    busy: '',
    lists: {
      ext: [bundle('日常使用', presets, [0, 1, 2]), bundle('居家办公', presets.slice(2, 4), [2])],
      wg: [bundle('办公专用', wgRules, [1])],
    },
    selection: { ext: 0, wg: 0 },
    chosen: [],
    network: '办公网络',
    blocked: false,
    page: '',
    editing: -1,
  }
}
const wg = () => s.mode === 'wg'
const plans = () => s.lists[s.mode]
const plan = () => plans()[s.selection[s.mode]]
const selected = () => plan().rules.filter((r) => r[3])
const appView = () => s.tab === 'apps'
const locked = () => s.active || s.problem || !!s.busy
const kind = (host) => (host.includes('/') ? 'IP 网段' : /^[0-9.]+$/.test(host) ? 'IP 地址' : '网站')
const direction = () => (wg() ? '走 VPN' : '直接连接')
const titleText = () =>
  s.busy ||
  (s.problem
    ? '检查网络'
    : s.active
      ? wg()
        ? '断开连接'
        : '关闭分流'
      : !wg() && !s.online
        ? '检查连接'
        : !selected().length
          ? plan().rules.length
            ? '选择规则'
            : '添加规则'
          : wg()
            ? '连接 VPN'
            : '开启分流')
function go(id) {
  clearTimeout(timer)
  scene = Math.max(
    0,
    scenes.findIndex((r) => r[0] === id),
  )
  s = initial()
  if (id === 'dark') theme = 'dark'
  if (
    ['wg', 'conflict', 'extension', 'reselect', 'wgreview', 'pending', 'wgactive', 'failure'].includes(
      id,
    )
  ) {
    s.mode = 'wg'
    s.online = id === 'conflict'
  }
  if (['running', 'stop', 'menubar', 'quit', 'wgactive', 'pending'].includes(id)) s.active = true
  if (['recovery', 'compare'].includes(id)) s.problem = true
  if (['apps', 'pick', 'unsupported'].includes(id)) s.tab = 'apps'
  if (['permit', 'denied'].includes(id)) s.approved = false
  if (['empty', 'offline', 'welcome'].includes(id)) {
    s.lists.ext = [bundle('日常使用')]
    s.approved = false
    s.wgReady = false
    s.first = id === 'welcome'
    s.online = id === 'empty'
  }
  if (['file', 'preview', 'invalid'].includes(id)) s.wgReady = false
  if (id === 'pick') {
    plan().apps = [0]
    s.chosen = [1, 3]
  }
  if (id === 'unsupported') plan().blocked = true
  if (['extension', 'wgreview', 'pending', 'wgactive'].includes(id)) s.raw = true
  if (['wgreview', 'pending', 'wgactive'].includes(id)) s.extension = true
  if (['welcome', 'menubar'].includes(id)) s.page = id
  else if (settingsTabs.some((t) => t[0] === id)) {
    s.page = 'settings'
    s.setting = id
  } else if (
    !['home', 'empty', 'apps', 'running', 'wg', 'dark', 'wgactive', 'recovery', 'pending'].includes(id)
  ) {
    s.modal = id === 'wgreview' ? 'review' : id
  }
  s.pending = id === 'pending'
  render()
}
function reviewBar() {
  let list = ''
  scenes.forEach(([id, name, group], i) => {
    if (group) list += (i ? '</optgroup>' : '') + '<optgroup label="' + group + '">'
    list +=
      '<option value="' +
      id +
      '" ' +
      (scene === i ? 'selected' : '') +
      '>' +
      String(i + 1).padStart(2, '0') +
      '　' +
      name +
      '</option>'
  })
  $('#review').innerHTML = `<span class="reviewmark">交互设计稿 · 离线模拟</span><div class="controls">
    ${ib('prev', 'back', '上一张 ←')}<label><span class="labelno">${String(scene + 1).padStart(2, '0')} / ${scenes.length}</span>${scenes[scene][1]}${icon('down', 14)}
    <select aria-label="跳转到设计场景" id="scenes">${list}</optgroup></select></label>${ib('next', 'next', '下一张 →')}
    <span class="divider"></span>${ib('theme', theme === 'dark' ? 'sun' : 'moon', '切换浅色与深色')}${ib('reset', 'refresh', '重置此场景')}</div>`
}
function sidebar() {
  const issue = s.problem || s.pending
  const message = s.problem
    ? '上次更改尚未核对'
    : s.pending
      ? '仍在等待对方响应'
      : s.busy
        ? '请稍候'
        : s.active
          ? wg()
            ? '已连接 · 仅指定地址'
            : '分流已开启'
          : !s.online && !wg()
            ? '请先在原客户端连接 VPN'
            : wg()
              ? 'VPN 未连接'
              : '分流未开启'
  const desc = wg() ? 'WireGuard' : s.online ? '已检测到 VPN' : '未检测到 VPN'
  return `<aside class="sidebar">
    <div class="hero">${landscape(theme === 'dark')}${brand}</div>
    ${button('power', icon(s.problem ? 'warn' : 'power', 50, 1.9), 'power ' + (issue ? 'wait' : s.busy ? 'spin' : s.active ? 'live' : ''), titleText(), s.busy ? 'disabled' : '')}
    <div class="statusblock">${button('power', titleText(), 'stateTitle', '', s.busy ? 'disabled' : '')}
    <div class="status"><i class="dot ${issue ? 'alert' : s.active ? 'on' : ''}"></i>${message}</div></div>
    <div class="sidebottom">
      ${button('connections', tile(wg() ? 'shield' : 'vpn') + `<div class="fill"><b class="truncate">${wg() ? esc(s.network) : '已有 VPN'}</b><small>${desc}</small></div>${icon('updown', 18)}`, 'connection', '切换连接方式')}
      <div class="sidefoot">${button('settings', icon('gear') + '设置')}${button('help', icon('help') + '帮助与恢复')}</div>
    </div></aside>`
}
function listRows() {
  const isApp = appView(),
    query = s.query.trim().toLowerCase()
  const items = isApp ? plan().apps.map((i) => inventory[i]) : plan().rules
  const html = items
    .map(([name, svg, color, on], i) => {
      if (!name.toLowerCase().includes(query)) return ''
      const blocked = isApp && plan().blocked && i === 0
      const label = isApp
        ? blocked
          ? '需要停用'
          : '仅保存'
        : on
          ? direction()
          : wg()
            ? '直接连接'
            : '跟随原 VPN'
      return `<div class="cell hasicon rule">${tile(svg, color + (isApp ? ' appicon' : ''))}
      <div class="fill"><div class="title truncate" title="${esc(name)}">${esc(name)}</div>
      ${isApp ? '' : '<div class="kind">' + kind(name) + '</div>'}</div>
      <span class="mode ${blocked ? 'amber' : on ? 'accent' : 'soft'}">${label}</span>
      ${isApp ? '' : pill('toggle:' + i, on, '选择 ' + name, locked())}
      ${ib('row:' + i, 'more', name + ' 的更多选项')}</div>`
    })
    .join('')
  if (!html)
    return `<div class="placeholder">${owl}<h3>${query ? '没有找到匹配项' : isApp ? '还没有保存应用' : '还没有分流规则'}</h3>
    <p class="sub">${query ? '换个关键词试试。' : isApp ? '先保存常用应用，暂时不会改变它们的连接方式。' : wg() ? '添加需要通过办公网络访问的 IP 地址。' : '添加你想绕过 VPN 直接访问的网站或 IP。'}</p>
    ${btn(query ? 'clear' : 'add', query ? '清除搜索' : isApp ? '选择应用' : '添加第一条规则', query ? '' : 'plus', 'secondary')}</div>`
  return '<div class="card scroll" id="rows">' + html + '</div>'
}
function rulesView() {
  const n = selected().length
  const desc = wg()
    ? '选中的 IP <b>走 VPN</b>，其他地址直接连接。'
    : '选中的网站和 IP <b>直接连接</b>，其他流量继续走原 VPN。'
  const hint = s.problem
    ? note(
        'warn',
        '请先检查上次分流留下的更改。',
        'amber rulesNote',
        button('power', '检查网络', 'link'),
      )
    : plan().blocked
      ? note(
          'warn',
          '有 1 条应用规则无法执行，整套方案都不能开启。',
          'amber rulesNote',
          button('unsupported', '查看', 'link'),
        )
      : appView()
        ? note('info', '可以先保存常用应用。按应用分流暂未开放。', 'rulesNote')
        : s.active
          ? note(
              s.pending ? 'clock' : 'lock',
              s.pending ? '系统已连接，仍在等待对方响应。' : '正在使用此方案，停止后才能修改。',
              'rulesNote',
              button('details', '查看详情', 'link'),
            )
          : ''
  return `<section class="content">
    <div class="bar pageHead"><h1>分流规则</h1><div class="row">
      ${btn('profiles', '<span class="truncate">' + esc(plan().name) + '</span>' + icon('down', 15), 'layers', 'white profile')}
      ${ib('more', 'more', '方案选项', 'white')}</div></div>
    <p class="summary">${s.active ? '' : '开启后，'}${desc}</p>
    <div class="toolbar">
      <div class="tabs">${button('sites', icon('globe', 16) + (wg() ? 'IP 地址' : '网站与 IP'), 'tab ' + (!appView() ? 'active' : ''))}${button('apps', icon('apps', 15) + '应用', 'tab ' + (appView() ? 'active' : ''))}</div>
      <div class="row">${ib('search', 'search', '搜索列表')}${btn('add', appView() ? '选择应用' : '添加规则', 'plus', 'primary', locked() ? 'disabled' : '')}</div>
    </div>
    ${s.search ? '<div class="inputbar">' + icon('search', 16) + '<input id="query" placeholder="搜索当前列表" aria-label="搜索当前列表" value="' + esc(s.query) + '">' + ib('clear', 'close', '关闭搜索') + '</div>' : ''}
    ${hint}<div id="list">${listRows()}</div>
    <div class="bar rulefoot"><div class="row">${icon(appView() ? 'apps' : 'rule', 16)}
      <span>${appView() ? '已保存 ' + plan().apps.length + ' 个应用' : '已选 <b>' + n + '</b> / ' + plan().rules.length + ' 条规则'}</span></div>
      ${button('scope', '仅 IPv4' + icon('info', 15), 'soft')}</div>
    ${s.menu ? popup() : ''}
    </section>`
}
function render() {
  document.documentElement.classList.toggle('dark', theme === 'dark')
  $('#window').className = size
  const view =
    s.page === 'welcome'
      ? welcome()
      : s.page === 'settings'
        ? settingsView()
        : s.page === 'menubar'
          ? menuView()
          : sidebar() + rulesView()
  $('#window').innerHTML = `${s.page !== 'menubar' ? traffic() : ''}${view}${s.modal ? dialog() : ''}`
  reviewBar()
  updateChoiceButton()
  const sheet = $('.sheet')
  if (sheet) {
    sheet.focus({ preventScroll: true })
    $('#window')
      .querySelectorAll(':scope > :not(.veil)')
      .forEach((el) => (el.inert = true))
    const field = $('#entry')
    if (field) field.focus({ preventScroll: true })
  }
}

function choice(action, svg, name, description, color = '', checked = false) {
  return button(
    action,
    tile(svg, color) +
      `<div class="fill"><b>${esc(name)}</b><small>${description}</small></div>` +
      icon(checked ? 'done' : 'next', 18),
    'selection ' + (checked ? 'chosen accent' : ''),
  )
}
function welcome() {
  return `<section class="intro"><div class="poster">${landscape(theme === 'dark', true)}
    <div class="owlwrap"><div class="badge">${owl}</div><h2>VPN Splitter</h2></div></div>
    <div class="stack welcomeBody"><h1>你平时怎么连接 VPN？</h1><p>选一种方式开始。稍后可以随时切换。</p>
    ${choice('useext', 'vpn', '我在用其他 VPN 应用', '继续用原来的应用连接，在这里选择哪些网站直接访问。', 'big product')}
    ${choice('file', 'doc', '我有 WireGuard 配置文件', '导入 .conf 文件，选择需要通过 VPN 访问的 IP 地址。', 'big')}
    ${button('guide', icon('help', 16) + '不确定怎么选？', 'link')}</div>
  </section>`
}
const card = (html) => '<div class="card">' + html + '</div>'
function fact(name, value, style = '') {
  return `<div class="cell compact bar"><span class="soft">${name}</span><span class="detail ${style}">${value}</span></div>`
}
function settingRow(title, desc, right, svg = '', color = '') {
  return `<div class="cell ${svg ? 'hasicon' : ''}">${svg ? tile(svg, color) : ''}<div class="fill"><b>${esc(title)}</b>${desc ? '<small>' + desc + '</small>' : ''}</div>${right}</div>`
}
function group(title, body) {
  return '<section><div class="subhead">' + title + '</div>' + card(body) + '</section>'
}
function settingsView() {
  let html = ''
  const subBtn = (act, title) => btn(act, title, '', 'tiny secondary')
  const checkedTheme = s.system ? 'system' : theme
  if (s.setting === 'general') {
    html = `<section><div class="subhead">外观</div><div class="swatches">
      ${[
        ['light', '浅色', 'day'],
        ['dark', '深色', 'night'],
        ['system', '跟随系统', 'auto'],
      ]
        .map(([k, label, c]) =>
          button(
            'style:' + k,
            '<span class="' + c + '"></span>' + label,
            'swatch ' + (k === checkedTheme ? 'current' : ''),
          ),
        )
        .join('')}
    </div></section>`
    html += group(
      '窗口',
      settingRow(
        '在菜单栏显示',
        '关闭窗口后，仍可从菜单栏查看状态。',
        pill('pref:menubar', s.menubar, '在菜单栏显示'),
        'monitor',
      ) +
        settingRow(
          '退出时提醒我',
          '退出会结束本应用的分流，原 VPN 由原应用控制。',
          pill('pref:remind', s.remind, '退出时提醒我'),
          'info',
          'blue',
        ),
    )
    html += group(
      '连接检测',
      settingRow(
        '自动检查已有 VPN',
        '在打开窗口或网络变化时检查，不会自动开启分流。',
        pill('pref:auto', s.auto, '自动检查已有 VPN'),
        'refresh',
        'mint',
      ),
    )
  } else if (s.setting === 'networks') {
    html = group(
      '连接方式',
      settingRow(
        '已有 VPN',
        s.online ? '已检测到 VPN · 由原应用连接' : '请先在原应用连接',
        wg() ? subBtn('useext', '切换') : '<span class="ok">当前选择</span>',
        'vpn',
      ) +
        (s.wgReady
          ? settingRow(
              s.network,
              'WireGuard · 仅指定 IP 走 VPN',
              wg() ? '<span class="ok">当前选择</span>' : subBtn('usewg', '切换'),
              'shield',
              'mint',
            )
          : ''),
    )
    html += group(
      '配置文件',
      settingRow(
        '添加 WireGuard 连接',
        '通过 .conf 文件添加，导入后不会自动连接。',
        subBtn('file', '选择文件'),
        'doc',
        'blue',
      ) +
        (s.wgReady
          ? settingRow(
              '已保存的配置',
              '保留原始配置文件，首次连接时可能需要再次选择。',
              subBtn('managewg', '查看'),
              'lock',
            )
          : ''),
    )
    html += note('info', '一次只能使用一种连接方式。切换前，请先停止当前分流。')
  } else if (s.setting === 'rules') {
    html = group(
      '当前方案',
      settingRow(
        plan().name,
        wg() ? '指定 IP 走 VPN，其他地址直接连接。' : '指定网站和 IP 直接连接，其他流量跟随原 VPN。',
        subBtn('profiles', '管理'),
        'layers',
      ),
    )
    html += group(
      '规则文件',
      settingRow(
        '导入规则',
        '支持 TXT 和 JSON。导入会创建单独的方案。',
        subBtn('transfer', '导入'),
        'download',
        'mint',
      ) +
        settingRow(
          '导出当前方案',
          '包含网站、IP 和应用标识，请谨慎分享。',
          subBtn('export', '导出'),
          'upload',
          'blue',
        ),
    )
    html += group(
      '使用范围',
      settingRow(
        '应用规则',
        '当前只能保存应用，暂时无法按应用分流。',
        subBtn('showapps', '查看'),
        'apps',
      ),
    )
  } else if (s.setting === 'security') {
    html = group(
      '系统权限',
      settingRow(
        '系统辅助服务',
        '用于开启和撤销已有 VPN 的分流。',
        subBtn('permit', s.approved ? '已允许' : '去设置'),
        'shield',
        'mint',
      ) +
        settingRow(
          'VPN 扩展',
          '仅在使用 WireGuard 时需要。',
          subBtn('extension', s.extension ? '已允许' : '查看'),
          'lock',
        ),
    )
    html += group(
      '网络',
      settingRow(
        '域名解析（DNS）',
        '保留当前设置，不更换 DNS 服务器。',
        subBtn('scope', '了解范围'),
        'globe',
        'blue',
      ) +
        settingRow(
          '检查与恢复',
          '检查上次分流是否还留有更改。',
          subBtn('check', '检查'),
          'refresh',
          'mint',
        ),
    )
    html += group(
      '隐私',
      settingRow(
        '诊断摘要',
        '仅在本机查看，经你确认后才能导出。',
        subBtn('diagnostics', '查看'),
        'chart',
      ),
    )
  } else {
    html =
      `<div class="about">${owl}<h1>VPN Splitter</h1><p>为你的 Mac 选择更合适的连接方式。</p></div>` +
      group(
        '支持',
        settingRow('使用帮助', '了解连接、规则和权限。', subBtn('help', '查看'), 'help') +
          settingRow(
            '隐私说明',
            '了解配置、密钥和诊断信息的保存方式。',
            subBtn('privacy', '查看'),
            'lock',
            'mint',
          ),
      ) +
      '<p class="middle sub">macOS · 界面设计预览</p>'
  }
  return `<aside class="stack setnav"><h2>设置</h2>${settingsTabs.map(([id, svg, title]) => button('set:' + id, icon(svg) + title, id === s.setting ? 'selected' : '')).join('')}
    ${button('backhome', icon('back', 15) + '返回主窗口', 'bottom')}</aside>
    <section class="stack settings scroll"><div class="bar"><h1>${settingsTabs.find((t) => t[0] === s.setting)[2]}</h1>${ib('backhome', 'close', '关闭设置')}</div>${html}</section>`
}
function menuView() {
  const heading = s.problem
    ? '网络需要检查'
    : s.pending
      ? '等待对方响应'
      : s.active
        ? wg()
          ? 'VPN 已连接'
          : '分流已开启'
        : '分流未开启'
  return `<div class="menuScene">${landscape(theme === 'dark', true).replace('0 0 330 430', '0 201 330 222')}
    <div class="menuBar row">${s.menubar ? button('showmenu', icon('split', 18), '', 'VPN Splitter') : ''}${icon('search', 16)} 周一　09:41</div>
    <div class="menuWindow"><header class="row">${tile('split')}<div><b>${heading}</b><p class="sub">${wg() ? 'WireGuard' : '已有 VPN'} · 仅指定 IPv4</p></div></header><hr>
    ${button('backhome', icon('monitor', 16) + '打开 VPN Splitter')}${button('power', icon('power', 16) + titleText())}
    ${button('settings', icon('gear', 16) + '设置…')}<hr>${button('quit', icon('close', 16) + '退出 VPN Splitter')}</div></div>`
}
function popup() {
  let entries = [
    ['batch', 'rule', '批量添加'],
    ['transfer', 'download', '导入规则…'],
    ['export', 'upload', '导出方案…'],
    ['profiles', 'layers', '管理方案…'],
  ]
  if (s.menu === 'row')
    entries = appView()
      ? [['remove', 'trash', '移除应用']]
      : [
          ['edit', 'pencil', '编辑规则'],
          ['earlier', 'arrowup', '上移一位'],
          ['remove', 'trash', '移除规则'],
        ]
  if (s.menu === 'plan')
    entries = [
      ['new', 'plus', '新建方案'],
      ['rename', 'pencil', '重命名'],
      ['duplicate', 'copy', '复制方案'],
      ['delete', 'trash', '删除方案'],
    ]
  return (
    '<div class="popup" ' +
    (s.menu === 'row' ? 'style="top:' + s.popupY + 'px"' : '') +
    '>' +
    entries
      .map(([act, svg, t]) =>
        button(
          act,
          icon(svg, 16) + t,
          svg === 'trash' ? 'bad' : '',
          '',
          locked() && act !== 'export' ? 'disabled' : '',
        ),
      )
      .join('') +
    '</div>'
  )
}
function dialog() {
  let title,
    svg,
    body,
    primary,
    action,
    cancel = '取消',
    color = '',
    wide = false,
    footer = '',
    cancelAct = 'dismiss'
  const set = (symbol, heading, txt, ok = '', act = 'dismiss', tone = '') => {
    svg = symbol
    title = heading
    body = txt
    primary = ok
    action = act
    color = tone
  }
  const para = (t) => '<p>' + t + '</p>'
  const field = (t, v, placeholder = '') =>
    `<label class="field">${t}<input id="entry" value="${esc(v)}" placeholder="${esc(placeholder)}" autocomplete="off" maxlength="200" spellcheck="false"></label><div class="errortext" role="alert"></div>`
  const fileInfo = card(
    settingRow('Office.conf', 'WireGuard · 示例文件', '<span class="tag">格式可用</span>', 'doc'),
  )
  const items = selected()
  const host = wg() ? '10.20.1.8' : 'news.example.com'
  switch (s.modal) {
    case 'guide':
      set(
        'help',
        '从哪里开始？',
        para('如果你平时会打开一个应用来连接 VPN，请继续使用它。连接后，再回到这里添加直连规则。') +
          para('如果公司或服务商发给你一个以 .conf 结尾的 WireGuard 文件，可以选择导入。') +
          note('info', 'VPN Splitter 不提供 VPN 账号或服务器。'),
        '知道了',
      )
      break
    case 'connections':
      set(
        'vpn',
        '切换连接方式',
        para('每种连接都有自己的分流规则。') +
          choice('useext', 'vpn', '已有 VPN', '指定网站和 IP 直接连接。', '', !wg()) +
          (s.wgReady
            ? choice('usewg', 'shield', s.network, 'WireGuard · 仅选中的 IP 走 VPN。', 'mint', wg())
            : '') +
          (locked()
            ? note('lock', '停止分流并确认网络恢复后，才能切换。', 'amber')
            : button('file', icon('plus', 16) + '添加 WireGuard 连接', 'link')),
      )
      break
    case 'conflict':
      set(
        'warn',
        '请先断开其他 VPN',
        para('检测到另一个 VPN 正在连接。请回到原应用断开它，然后在这里重新检查。') +
          note('info', 'VPN Splitter 不会替你断开其他应用的连接。'),
        '重新检查',
        'externaloff',
        'amber',
      )
      break
    case 'offline':
      set(
        'vpn',
        '先连接你常用的 VPN',
        para('打开原来的 VPN 应用，连接成功后回到这里。我们会检查连接，再帮你设置分流。') +
          note('info', '现在也可以先添加规则。连接 VPN 前，规则不会生效。'),
        '重新检查',
        'detect',
      )
      cancel = '先添加规则'
      cancelAct = 'backhome'
      break
    case 'file':
      set(
        'doc',
        '添加 WireGuard 连接',
        para('使用公司或服务商提供的配置文件。') +
          '<div class="stack filezone">' +
          tile('download', 'big') +
          '<b>选择 .conf 文件</b><small>仅在这台 Mac 上检查</small>' +
          btn('preview', '选择示例文件', '', 'primary') +
          '</div>' +
          note('lock', '先检查文件，确认之后才会保存配置。请保留原始文件。'),
      )
      break
    case 'preview':
      set(
        'doc',
        '确认添加连接',
        fileInfo +
          field('连接名称', '办公网络') +
          card(
            fact('可以添加的地址', '10.20.0.0/16') +
              fact('连接方式', '仅选中的 IP 走 VPN') +
              fact('其他设置', '没有忽略项或冲突', 'ok'),
          ) +
          note('lock', '这里只保存连接信息，不保存原始文件和密钥。首次连接时需要再次选择文件。'),
        '保存连接',
        'savewg',
      )
      cancel = '重新选择'
      cancelAct = 'file'
      break
    case 'invalid':
      set(
        'warn',
        '这个文件暂时不能用',
        para(
          '文件要求更换 DNS 服务器，目前只能沿用 Mac 原来的设置。请向提供方索取不带 DNS 设置的配置文件。',
        ) + card(fact('已识别', 'WireGuard 配置') + fact('未保存', '整份文件', 'amber')),
        '选择其他文件',
        'file',
        'amber',
      )
      break
    case 'reselect':
      set(
        'lock',
        '需要原始配置文件',
        para(
          '“' +
            esc(s.network) +
            '”只保存了连接信息。请选择原来的 .conf 文件，以便核对并安全保存连接所需的密钥。',
        ) + note('info', '请确认文件来源。名称相同的文件也可能使用不同的密钥。'),
        '选择示例文件',
        'authorizefile',
      )
      break
    case 'authorizefile':
      set(
        'lock',
        '允许保存连接凭据？',
        fileInfo +
          para('文件与已保存的网络信息相符。请确认这是你要使用的原始配置文件。') +
          note('lock', '确认后，连接密钥将保存在本机钥匙串中。这里只保存，不会立即连接。'),
        '允许并保存',
        'store',
      )
      break
    case 'managewg':
      set(
        'shield',
        esc(s.network),
        card(
          fact('类型', 'WireGuard') +
            fact('分流范围', '10.20.0.0/16') +
            fact('连接凭据', s.raw ? '已保存' : '尚未保存'),
        ) + note('info', '原始文件由你保管。移除此处的连接不会删除原始文件。'),
        '移除此连接',
        'forget',
        'mint',
      )
      break
    case 'add':
    case 'edit':
    case 'batch': {
      const batch = s.modal === 'batch',
        edit = s.modal === 'edit'
      set(
        batch ? 'rule' : wg() ? 'server' : 'globe',
        batch ? '批量添加' : edit ? '编辑规则' : '添加规则',
        (batch
          ? `<label class="field">每行一个${wg() ? 'IP 地址或网段' : '网站、IP 地址或网段'}<textarea rows="4" id="entry" spellcheck="false">${wg() ? '10.20.1.16\n10.20.3.0/24' : 'news.example.com\n192.0.2.36'}</textarea></label><div class="errortext" role="alert"></div>`
          : field(
              wg() ? 'IP 地址或网段' : '网站、IP 地址或网段',
              edit ? plan().rules[s.editing][0] : scenes[scene][0] === 'add' ? host : '',
              '例如 ' + host,
            )) +
          card(fact('连接方式', direction(), 'accent') + fact('保存到', esc(plan().name))) +
          note(
            'info',
            wg()
              ? '仅支持 10.20.0.0/16 范围内的 IPv4 地址。'
              : '网站只匹配填写的域名。使用同一个 IP 的其他网站也可能直接连接。',
          ),
        edit ? '保存' : '添加',
        'saverule',
      )
      if (!edit) footer = button(batch ? 'add' : 'batch', batch ? '单条添加' : '批量添加', 'link')
      break
    }
    case 'profiles':
      set(
        'layers',
        '分流方案',
        para('方案只在当前连接方式下使用。') +
          card(
            plans()
              .map((p, i) =>
                button(
                  'plan:' + i,
                  tile('layers') +
                    '<div class="fill"><b class="truncate">' +
                    esc(p.name) +
                    '</b><small>' +
                    p.rules.length +
                    ' 条规则 · ' +
                    p.apps.length +
                    ' 个应用</small></div>' +
                    (plan() === p ? icon('done', 19) : ''),
                  'cell hasicon ' + (plan() === p ? 'accent' : ''),
                ),
              )
              .join(''),
          ) +
          (locked()
            ? note('lock', '停止后才能更换和编辑方案。')
            : '<div class="bar">' +
              button('new', icon('plus', 16) + '新建方案', 'link') +
              button('planmenu', '管理当前方案' + icon('more'), 'link') +
              '</div>'),
      )
      break
    case 'new':
    case 'rename':
    case 'duplicate':
      set(
        'layers',
        { new: '新建方案', rename: '重命名方案', duplicate: '复制方案' }[s.modal],
        field(
          '方案名称',
          s.modal === 'new' ? '' : plan().name + (s.modal === 'duplicate' ? ' 副本' : ''),
        ),
        '保存',
        'saveplan',
      )
      break
    case 'transfer':
      set(
        'download',
        '导入规则',
        para('请核对示例文件中的规则。会创建新方案，原有方案保持不变。') +
          card(
            fact('文件', '旅行.json') +
              fact('将添加', wg() ? '2 个 IP 地址' : '1 个网站、1 个 IP 地址') +
              fact('未添加或冲突', '无', 'ok'),
          ) +
          note(
            'info',
            wg() ? '仅接收指定 IP 走 VPN 的规则。' : '只接收直接连接的规则，不会自动开启分流。',
          ),
        '导入新方案',
        'import',
      )
      break
    case 'export':
      set(
        'upload',
        '导出当前方案？',
        para('文件会包含规则顺序、开关状态、网站、IP 和应用标识。只与信任的人分享。') +
          card(fact('文件名', esc(plan().name) + '.json') + fact('不包含', '连接密钥和原始配置')),
        '预览导出',
        'simulateexport',
      )
      break
    case 'pick':
      set(
        'apps',
        '选择应用',
        '<div class="inputbar">' +
          icon('search', 16) +
          '<input id="appquery" autocomplete="off" placeholder="搜索应用名称" aria-label="搜索应用名称"></div><div class="card scroll appshelf" id="picker">' +
          appRows() +
          '</div>' +
          note('info', '保存后可在“应用”中查看。目前还不能按应用分流。'),
        '保存选择',
        'saveapps',
      )
      break
    case 'unsupported':
      set(
        'warn',
        '这套方案暂时不能开启',
        para('“轻听音乐”启用了尚未支持的应用规则。请先停用这条规则，再开启整套方案。') +
          note('info', '停用后，应用仍会保留在列表中。'),
        '停用这条规则',
        'disable',
        'amber',
      )
      break

    case 'permit':
    case 'extension':
    case 'denied': {
      const ext = s.modal === 'extension' || (s.modal === 'denied' && wg()),
        denied = s.modal === 'denied'
      const label = ext ? 'VPN 扩展' : '系统辅助服务',
        approved = ext ? s.extension : s.approved
      set(
        denied ? 'warn' : 'shield',
        denied ? '还没有获得允许' : label + (approved ? '已允许' : '需要你的允许'),
        para(
          ext
            ? 'VPN 扩展负责建立和断开 WireGuard 连接，只在使用这种连接时需要。'
            : '系统辅助服务负责让选中的地址绕过 VPN，并在停止分流时撤销这些更改。',
        ) +
          (approved
            ? note('done', '你可以在系统设置中管理这项权限。', 'mint')
            : card(
                fact('1　打开系统设置', '找到 VPN Splitter') + fact('2　允许' + label, '返回这里继续'),
              ) +
              note(
                'info',
                denied
                  ? '无需重复尝试。你也可以稍后在“设置”里继续。'
                  : '允许后仍需确认本次操作，分流不会自动开启。',
              )),
        approved ? '完成' : '模拟允许并返回',
        approved ? 'dismiss' : ext ? 'allowext' : 'allow',
        denied ? 'amber' : '',
      )
      if (!approved) {
        cancel = '稍后再说'
        if (!denied) footer = button('denied', '未能允许？', 'link')
      }
      break
    }
    case 'review':
    case 'details': {
      const before = s.modal === 'review'
      const summary = wg()
        ? '仅下列地址走 VPN，其他地址直接连接。'
        : '下列地址会绕过 VPN，其他流量继续走原 VPN。'
      const rows = items
        .map(
          ([name, svg, color], i) =>
            `<div class="cell">${tile(svg, color)}<b class="truncate">${esc(name)}</b><span class="push soft">${kind(name) === '网站' ? '203.0.113.' + (11 + i) : direction()}</span></div>`,
        )
        .join('')
      set(
        'split',
        before ? (wg() ? '确认连接 VPN？' : '确认开启分流？') : '本次连接详情',
        para(summary) +
          card('<div class="routeList">' + rows + '</div>') +
          card(
            fact('域名解析（DNS）', '保持原样') +
              fact(wg() ? 'VPN 服务器' : '原 VPN 连接', wg() ? '始终直接连接' : '由原应用管理'),
          ) +
          note(
            'info',
            (wg()
              ? '仅覆盖指定 IPv4，断线后不会阻止其他连接。'
              : '仅覆盖 IPv4。共用同一 IP 的网站也可能直接连接。') +
              (plan().apps.length ? '保存的应用不参与分流。' : ''),
          ) +
          (before
            ? ''
            : note(
                'info',
                s.pending ? '系统已连接，仍在等待对方响应。' : '已应用规则，尚未核实实际出口。',
                'amber',
              )),
        before ? (wg() ? '确认连接' : '确认开启') : '完成',
        before ? 'start' : 'dismiss',
      )
      wide = true
      break
    }
    case 'stop':
    case 'quit': {
      const quit = s.modal === 'quit'
      set(
        'power',
        quit ? '退出 VPN Splitter？' : wg() ? '断开 VPN？' : '关闭分流？',
        para(
          (quit ? '退出会结束当前会话。' : '') +
            (wg()
              ? '断开后，办公地址将不再通过 WireGuard 访问。'
              : '关闭后，原来的 VPN 会保持连接。直连规则将停止生效。'),
        ) + note('info', '我们会检查上次更改是否已撤销。保存的规则不会丢失。'),
        quit ? '结束并退出' : wg() ? '断开连接' : '关闭分流',
        quit ? 'exit' : 'stopnow',
      )
      break
    }
    case 'stopped':
      set(
        'done',
        wg() ? 'VPN 已断开' : '分流已关闭',
        para(wg() ? '已断开本次 WireGuard 连接。' : '已撤销本次直连更改，原 VPN 仍由原应用管理。') +
          note('done', '已核对本次 IPv4 和 DNS 设置。', 'mint'),
        '完成',
        'dismiss',
        'mint',
      )
      break
    case 'failure':
      set(
        'warn',
        '未能连接 VPN',
        para('没有收到 VPN 服务器的响应。请检查网络连接，或向配置提供方确认服务器是否可用。') +
          note('info', '已停止本次尝试，未发现待处理的网络更改。'),
        '重新检查',
        'retry',
        'amber',
      )
      footer = button('diagnostics', '查看详情', 'link')
      break
    case 'compare':
      set(
        'warn',
        '网络设置有变化',
        para('上次分流结束后，网络设置与开启前不同。你可能切换过网络，我们还不能确认原因。') +
          card(
            fact('本次分流', '已停止') +
              fact('IPv4 路径', '需要核对', 'amber') +
              fact('域名解析（DNS）', '与之前一致', 'ok'),
          ) +
          note('info', '请连接回原来的网络再检查。确认前无法开始新的分流，也不会删除其他网络的设置。'),
        '重新检查',
        'recheck',
        'amber',
      )
      footer = button('diagnostics', '查看详情', 'link')
      break
    case 'restored':
      set(
        'done',
        '没有待处理的更改',
        para('已检查本应用上次调整的网络设置，可以重新开启分流。') +
          card(fact('IPv4 路径', '与之前一致', 'ok') + fact('域名解析（DNS）', '与之前一致', 'ok')),
        '返回主窗口',
        'backhome',
        'mint',
      )
      break
    case 'diagnostics':
      set(
        'chart',
        '诊断摘要',
        card(
          fact('连接方式', wg() ? 'WireGuard' : '已有 VPN') +
            fact('当前会话', s.active ? '运行中' : '已停止') +
            fact('待检查的更改', s.problem ? '有' : '未发现') +
            fact('实际出口', '未核实') +
            fact('分流范围', '仅指定 IPv4'),
        ) + note('lock', '摘要不包含密钥、原始配置或具体访问地址。请确认内容后再导出。'),
        '预览导出',
        'simulateexport',
      )
      break
    case 'scope':
      set(
        'globe',
        '哪些连接会受影响？',
        para(
          wg()
            ? '只有选中的 IPv4 地址或网段走 VPN。网站域名和应用暂时不能用于分流。'
            : '指定网站按解析到的 IPv4 地址直接连接，可能同时影响共用该地址的网站。不会自动包含所有子域名。',
        ) +
          para('保留当前域名解析设置。IPv6 不在此次分流范围内，断线后不会自动阻止网络访问。') +
          note('info', '开启分流只说明已应用本次规则，实际出口需要另行验证。'),
        '知道了',
      )
      break
    case 'help':
      set(
        'help',
        '帮助与恢复',
        choice('scope', 'globe', '了解分流范围', '哪些连接会走 VPN？') +
          choice('check', 'refresh', '检查网络', '检查上次分流留下的更改。', 'mint') +
          choice('diagnostics', 'chart', '诊断摘要', '查看和导出不含密钥的摘要。', 'blue'),
      )
      break
    case 'privacy':
      set(
        'lock',
        '隐私说明',
        para('连接信息和规则保存在本机。正式连接前会单独询问是否把所需密钥存入钥匙串。') +
          para('导出的规则文件可能含有应用和访问地址。诊断摘要不会自动上传。'),
        '知道了',
      )
      break
    case 'remove':
    case 'delete':
    case 'forget': {
      const subject =
        s.modal === 'delete'
          ? plan().name
          : s.modal === 'forget'
            ? s.network
            : appView()
              ? inventory[plan().apps[s.editing]][0]
              : plan().rules[s.editing][0]
      set(
        'trash',
        '确认移除？',
        para(
          '将移除“' +
            esc(subject) +
            '”。' +
            (s.modal === 'delete'
              ? '其中的规则和应用也会一并移除。'
              : s.modal === 'forget'
                ? '原始文件会保留。'
                : '其他规则保持不变。'),
        ),
        '移除',
        'confirmremove',
        'red',
      )
      break
    }
  }
  return `<div class="veil"><section class="sheet ${wide ? 'wide' : ''}" role="dialog" aria-modal="true" aria-labelledby="sheetTitle" tabindex="-1">
    <div class="sheethead">${tile(svg, color)}<h2 id="sheetTitle">${title}</h2>${ib('dismiss', 'close', '关闭')}</div>
    <div class="sheetbody scroll">${body}</div>
    ${
      primary
        ? '<div class="sheetfoot">' +
          (footer ? '<div class="grow">' + footer + '</div>' : '') +
          (action !== 'dismiss' && action !== 'backhome' ? btn(cancelAct, cancel) : '') +
          btn(action, primary, '', action === 'confirmremove' ? 'danger' : 'primary') +
          '</div>'
        : ''
    }
  </section></div>`
}
function appRows(query = '') {
  return (
    inventory
      .map(([name, svg, color], i) => {
        const exists = plan().apps.includes(i),
          checked = s.chosen.includes(i)
        return name.includes(query.trim())
          ? button(
              'choose:' + i,
              tile(svg, color + ' appicon') +
                '<span class="fill">' +
                name +
                '</span>' +
                (exists
                  ? '<small>已保存</small>'
                  : '<span class="selectbox ' +
                    (checked ? 'on' : '') +
                    '">' +
                    (checked ? icon('check', 15, 2.5) : '') +
                    '</span>'),
              'cell choice',
              name,
              exists ? 'disabled' : 'aria-pressed="' + checked + '"',
            )
          : ''
      })
      .join('') || '<p class="cell sub">找不到这个应用，试试更短的名称。</p>'
  )
}

function feedback(message) {
  clearTimeout(toastTimer)
  $('.toast')?.remove()
  const t = document.createElement('div')
  t.className = 'toast'
  t.role = 'status'
  t.textContent = message
  $('#window').append(t)
  toastTimer = setTimeout(() => t.remove(), 2600)
}
function show(name = '', message = '') {
  s.modal = name
  s.menu = ''
  render()
  if (message) feedback(message)
}
function home(message = '') {
  s.page = ''
  s.search = false
  s.query = ''
  show('', message)
}
function switchTo(mode) {
  if (locked()) return feedback('请先停止分流并完成网络检查。')
  s.mode = mode
  s.tab = 'sites'
  s.pending = false
  s.search = false
  s.query = ''
  if (mode === 'ext' && (s.first || !s.online)) {
    s.first = false
    s.online = false
    s.page = ''
    return show('offline')
  }
  home()
}
function begin() {
  if (s.busy) return
  s.page = ''
  if (s.problem) return show('compare')
  if (s.active) return show('stop')
  if (plan().blocked && !wg()) return show('unsupported')
  if (!wg() && !s.online) return show('offline')
  if (!selected().length) {
    s.tab = 'sites'
    return plan().rules.length ? home('先打开至少一条规则的开关。') : show('add')
  }
  if (wg() && s.online) return show('conflict')
  if (!wg() && !s.approved) return show('permit')
  if (wg() && !s.raw) return show('reselect')
  if (wg() && !s.extension) return show('extension')
  if (!wg() && selected().length > 8) return home('这次最多使用 8 个直连目标，请减少选择。')
  show('review')
}
function progress(message, done) {
  s.busy = message
  s.page = ''
  show()
  const at = s
  timer = setTimeout(() => {
    if (at === s) {
      s.busy = ''
      done()
    }
  }, 880)
}
function error(message) {
  const field = $('.errortext')
  if (field) {
    field.textContent = message
    $('#entry').focus()
  } else feedback(message)
}
// This only demonstrates inline validation. The app's compiler remains authoritative.
function saveRule() {
  const editing = s.modal === 'edit',
    p = plan()
  let input = $('#entry')
    .value.split(/\n/)
    .map((t) => t.trim().toLowerCase())
    .filter(Boolean)
  if (!input.length) return error(wg() ? '请输入 IP 地址或网段。' : '请输入网站或 IP 地址。')
  let created = []
  const others = p.rules.filter((_, i) => !editing || i !== s.editing).map((r) => r[0])
  for (const host of input) {
    const parts = host.split('/'),
      ip = parts[0].split('.')
    const asIP = ip.length === 4 && ip.every((x) => /^(0|[1-9]\d{0,2})$/.test(x) && Number(x) < 256)
    const asDomain = /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(host)
    if (!asIP && !asDomain) return error('请填写完整的域名或 IPv4 地址，不带 https:// 和路径。')
    if (wg() && (!asIP || !host.startsWith('10.20.')))
      return error('这个地址不在办公网络范围内。请填写以 10.20. 开头的 IP 地址。')
    if (parts.length > 1) {
      const bits = Number(parts[1])
      if (parts.length !== 2 || !/^\d+$/.test(parts[1]) || bits > 32 || bits < (wg() ? 16 : 24))
        return error('网段不在可用范围内，请检查斜杠后的数字。')
      if ((Number(ip[2]) * 256 + Number(ip[3])) % 2 ** (32 - bits) !== 0)
        return error('请填写网段的起始地址。')
    }
    if (others.includes(host)) return error('这条规则已经存在，请检查后再添加。')
    others.push(host)
    created.push([
      host,
      asDomain ? 'globe' : parts.length === 2 ? 'network' : 'server',
      asDomain ? '' : parts.length === 2 ? 'mint' : 'cyan',
      editing ? p.rules[s.editing][3] : true,
    ])
  }
  if (others.length > 64) return error('每套方案最多保存 64 条规则。')
  if (editing) p.rules.splice(s.editing, 1, ...created)
  else p.rules.push(...created)
  s.tab = 'sites'
  home(editing ? '已保存更改' : '已添加 ' + created.length + ' 条规则')
  if (!editing && $('#rows')) $('#rows').scrollTop = $('#rows').scrollHeight
}
function savePlan() {
  const name = $('#entry').value.trim()
  if (!name || name.length > 24) return error('请输入 1 到 24 个字的方案名称。')
  if (plans().some((p) => p.name === name)) return error('已有同名方案，请换个名称。')
  if (s.modal === 'rename') plan().name = name
  else {
    if (s.modal === 'duplicate' && plan().blocked) return error('请先停用不支持的应用规则。')
    if (plans().length >= 16) return error('最多可保存 16 套方案。')
    plans().push(s.modal === 'new' ? bundle(name) : bundle(name, plan().rules, plan().apps))
    s.selection[s.mode] = plans().length - 1
  }
  s.tab = 'sites'
  home('方案已保存')
}
function chooseApp(i) {
  if (s.chosen.includes(i)) s.chosen = s.chosen.filter((n) => n !== i)
  else s.chosen.push(i)
  const pos = $('#picker').scrollTop
  $('#picker').innerHTML = appRows($('#appquery').value)
  $('#picker').scrollTop = pos
  updateChoiceButton()
}
function updateChoiceButton() {
  const b = $('[data-act=saveapps]')
  if (b) {
    b.disabled = !s.chosen.length
    b.textContent = '保存选择' + (s.chosen.length ? '（' + s.chosen.length + '）' : '')
  }
}
function handle(raw, el) {
  const [act, arg] = raw.split(':'),
    i = Number(arg)
  switch (act) {
    case 'prev':
    case 'next':
      return go(scenes[(scenes.length + scene + (act === 'prev' ? -1 : 1)) % scenes.length][0])
    case 'reset':
      return go(scenes[scene][0])
    case 'theme':
      theme = theme === 'dark' ? 'light' : 'dark'
      s.system = false
      return render()
    case 'zoom':
      size = size === 'standard' ? 'small' : 'standard'
      return render()
  }
  if (s.busy) return
  if (
    locked() &&
    [
      'add',
      'edit',
      'batch',
      'saverule',
      'toggle',
      'remove',
      'delete',
      'planmenu',
      'plan',
      'file',
      'savewg',
      'forget',
      'confirmremove',
      'transfer',
      'import',
      'new',
      'disable',
      'saveapps',
    ].includes(act)
  ) {
    return feedback('请先停止分流并检查网络，之后再编辑。')
  }
  switch (act) {
    case 'backhome':
      return home()
    case 'closewindow':
      if (s.page === 'settings') return home()
      if (!s.menubar || s.page === 'welcome') return feedback('已模拟收起窗口，可继续浏览设计稿。')
      s.page = 'menubar'
      return show()
    case 'showmenu':
      return home()
    case 'dismiss':
      return show()
    case 'settings':
      s.page = 'settings'
      s.setting = 'general'
      return show()
    case 'set':
      s.setting = arg
      return show()
    case 'style':
      s.system = arg === 'system'
      theme = s.system ? (matchMedia('(prefers-color-scheme:dark)').matches ? 'dark' : 'light') : arg
      return render()
    case 'pref':
      s[arg] = !s[arg]
      return render()
    case 'useext':
      return switchTo('ext')
    case 'usewg':
      return switchTo('wg')
    case 'detect':
      s.online = true
      s.first = false
      return home('已检测到 VPN，可以设置分流。')
    case 'savewg': {
      const name = $('#entry').value.trim()
      if (!name || name.length > 24) return error('请输入 1 到 24 个字的连接名称。')
      if (s.wgReady) return feedback('示例文件已添加。请在“设置”中查看已保存的连接。')
      s.network = name
      s.wgReady = true
      s.first = false
      s.raw = false
      s.lists.wg = [bundle('办公专用')]
      s.selection.wg = 0
      switchTo('wg')
      return feedback('连接已保存，请添加要走 VPN 的 IP。')
    }
    case 'sites':
    case 'apps':
    case 'showapps':
      s.tab = act === 'sites' ? 'sites' : 'apps'
      return home()
    case 'search':
      s.search = !s.search
      s.query = ''
      show()
      return $('#query')?.focus()
    case 'clear':
      s.search = false
      s.query = ''
      return show()
    case 'toggle':
      plan().rules[i][3] = !plan().rules[i][3]
      return refreshRows()
    case 'add':
      if (appView()) {
        s.chosen = []
        return show('pick')
      }
      return show('add')
    case 'choose':
      return chooseApp(i)
    case 'saveapps':
      plan().apps.push(...s.chosen)
      s.chosen = []
      return home('已保存应用，暂不参与分流。')
    case 'disable':
      plan().blocked = false
      return home('规则已停用，应用仍然保留。')
    case 'saverule':
      return saveRule()
    case 'saveplan':
      return savePlan()
    case 'plan':
      s.selection[s.mode] = i
      s.tab = 'sites'
      return home()
    case 'planmenu':
      s.page = ''
      s.modal = ''
      s.menu = 'plan'
      return render()
    case 'more':
      s.menu = s.menu ? '' : 'more'
      return render()
    case 'row': {
      const rowY = el.getBoundingClientRect().bottom - $('#window').getBoundingClientRect().top
      s.editing = i
      s.menu = 'row'
      s.popupY = Math.min(rowY, $('#window').offsetHeight - 142)
      return refreshRows()
    }
    case 'earlier': {
      const rules = plan().rules
      if (s.editing > 0) rules.splice(s.editing - 1, 0, ...rules.splice(s.editing, 1))
      return show()
    }
    case 'confirmremove': {
      if (s.modal === 'forget') {
        s.wgReady = false
        s.raw = false
        s.mode = 'ext'
        s.tab = 'sites'
      } else if (s.modal === 'delete') {
        plans().splice(s.selection[s.mode], 1)
        if (!plans().length) plans().push(bundle('日常使用'))
        s.selection[s.mode] = 0
      } else if (appView()) {
        plan().apps.splice(s.editing, 1)
        if (!s.editing) plan().blocked = false
      } else plan().rules.splice(s.editing, 1)
      return show('', '已移除')
    }
    case 'import': {
      if (plans().length >= 16) return feedback('最多保存 16 套方案。')
      if (plans().some((p) => p.name === '旅行')) return feedback('已导入这个示例方案。')
      plans().push(bundle('旅行', wg() ? wgRules.slice(0, 2) : presets.slice(1, 3)))
      s.selection[s.mode] = plans().length - 1
      s.tab = 'sites'
      return home('已导入新方案，尚未开启分流。')
    }
    case 'simulateexport':
      return show('', '仅模拟导出，没有写入文件。')
    case 'retry':
    case 'power':
      return begin()
    case 'externaloff':
      s.online = false
      return begin()
    case 'store':
      s.raw = true
      return begin()
    case 'allow':
    case 'allowext':
      if (act === 'allow') s.approved = true
      else s.extension = true
      return s.page === 'settings' ? show('', '已模拟允许。') : begin()
    case 'start':
      if (plan().blocked || locked()) return
      return progress(wg() ? '正在连接…' : '正在开启…', () => {
        s.active = true
        home()
      })
    case 'quit':
      if (!s.active || !s.remind) return handle('exit')
      return show('quit')
    case 'exit':
    case 'stopnow':
      if (s.problem) return show('compare')
      s.active = false
      s.pending = false
      return progress('正在检查网络…', () =>
        act === 'exit' ? home('已模拟退出，返回主窗口预览。') : show('stopped'),
      )
    case 'check':
      return show(s.problem ? 'compare' : 'restored')
    case 'recheck':
      return progress('正在核对…', () => {
        s.problem = false
        show('restored')
      })
    default:
      return show(act)
  }
}
function refreshRows() {
  const pos = $('#rows')?.scrollTop || 0,
    old = document.activeElement?.dataset.act
  render()
  if ($('#rows')) $('#rows').scrollTop = pos
  if (old && !s.menu) document.querySelector('[data-act="' + old + '"]')?.focus({ preventScroll: true })
}
document.addEventListener('click', (event) => {
  const el = event.target.closest('button[data-act]')
  if (s.menu && !event.target.closest('.popup') && !event.target.closest('#review')) {
    s.menu = ''
    render()
    return
  }
  if (el && !el.disabled) handle(el.dataset.act, el)
})
document.addEventListener('input', (event) => {
  const { id, value } = event.target
  if (id === 'query') {
    s.query = value
    $('#list').innerHTML = listRows()
  }
  if (id === 'appquery') $('#picker').innerHTML = appRows(value)
})
document.addEventListener('change', (e) => {
  if (e.target.id === 'scenes') go(e.target.value)
})
document.addEventListener('keydown', (e) => {
  if (e.isComposing || e.metaKey || e.ctrlKey || e.altKey || e.target.matches('select')) return
  if (e.key === 'Escape') {
    if (s.modal || s.menu) show()
    else if (s.search) handle('clear')
    else if (s.page === 'settings') home()
    return
  }
  if (e.target.matches('input,textarea')) {
    if (e.key === 'Enter' && e.target.matches('input#entry')) $('.sheetfoot .primary')?.click()
    return
  }
  if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') handle(e.key === 'ArrowLeft' ? 'prev' : 'next')
})
go(location.hash.slice(1) || 'home')
