'use strict'

const $ = selector => document.querySelector(selector)
function consumePairingCode() {
  if (!location.hash) return
  const code = new URLSearchParams(location.hash.slice(1)).get('pair')
  history.replaceState(null, '', location.pathname)
  if (window.isSecureContext && /^\d{12}$/.test(code)) $('#code').value = code
}

consumePairingCode()
window.addEventListener('hashchange', consumePairingCode)

const taskIcons = { 理智作战: 'fight', 公开招募: 'recruit', 基建: 'base', 信用与购物: 'shop', 领取奖励: 'award' }
const phases = {
  preparing: '正在准备', updating: '更新识别数据', launching: '启动客户端', switchingAccount: '切换账号',
  runningTask: '执行任务', closing: '关闭客户端', attention: '需要处理', cancelled: '正在停止',
  completed: '正在收尾', failed: '正在清理'
}
const outcomes = { completed: '已完成', partial: '部分完成', failed: '失败', stopped: '已停止', interrupted: '未记录结束' }
const actions = { start: '立即运行', resume: '继续上次', stop: '安全停止' }
const dialog = $('dialog')
let page = 'overview'
let snapshot, lastSync, timer, noticeTimer, awaitingRun, report
let readRequest, readingPlan
let submitting = false
let warning = ''

function el(tag, css, ...items) {
  const node = document.createElement(tag)
  node.className = css
  node.append(...items.filter(item => item != null))
  return node
}

function icon(name) {
  const ns = 'http://www.w3.org/2000/svg'
  const svg = document.createElementNS(ns, 'svg')
  const use = document.createElementNS(ns, 'use')
  use.setAttribute('href', '#' + name)
  svg.setAttribute('aria-hidden', 'true')
  svg.append(use)
  return svg
}

function button(title, key, onClick, css = 'link') {
  const control = el('button', css, title)
  control.dataset.key = key
  control.onclick = onClick
  return control
}

const planTitle = number => number ? '方案 ' + number : '已移除的方案'
const pad = n => String(n).padStart(2, '0')
function clock(value, seconds = false) {
  const d = new Date(value)
  return pad(d.getHours()) + ':' + pad(d.getMinutes()) + (seconds ? ':' + pad(d.getSeconds()) : '')
}
function stamp(value) {
  const d = new Date(value)
  return calendarDate(d) + ' ' + clock(d)
}

function calendarDate(date) {
  const year = date.getFullYear()
  const prefix = year === new Date(snapshot.status.generatedAt).getFullYear() ? '' : year + '年'
  return prefix + (date.getMonth() + 1) + '月' + date.getDate() + '日'
}

function day(value) {
  const date = new Date(value)
  const today = new Date(snapshot.status.generatedAt)
  const diff = Math.round((date.setHours(0, 0, 0, 0) - today.setHours(0, 0, 0, 0)) / 86400000)
  return ({ '-1': '昨天', 0: '今天', 1: '明天' })[diff] || calendarDate(date)
}

function recovery(fullAt, endedAt) {
  const reference = endedAt ?? snapshot.status.generatedAt
  if (Date.parse(fullAt) <= Date.parse(reference)) return '已满'
  const sameDay = new Date(fullAt).toDateString() === new Date(reference).toDateString()
  if (sameDay) return clock(fullAt) + ' 回满'
  return (endedAt ? stamp(fullAt) : day(fullAt) + ' ' + clock(fullAt)) + ' 回满'
}

function taskPath(tasks, active) {
  const list = el('ol', 'sequence')
  list.setAttribute('aria-label', '任务顺序')
  for (const title of tasks) {
    const item = el('li', '', el('span', '', icon(taskIcons[title] || 'plans')), title)
    if (title === active) item.setAttribute('aria-current', 'step')
    list.append(item)
  }
  return list
}

function progressBar(value, max, label) {
  const progress = el('progress', '')
  progress.max = max
  progress.value = value
  progress.setAttribute('aria-label', label)
  return progress
}

function readings(plan) {
  if (!plan.sanity.length) return null
  return el('section', 'readings',
    ...plan.sanity.map(row => {
      const value = row.estimatedCurrent ?? row.current
      return el('div', 'reading',
        el('div', 'row', el('strong', '', '账号 ' + row.accountNumber),
          el('span', 'value', value + ' / ' + row.maximum),
          el('span', '', recovery(row.fullAt))),
        progressBar(value, row.maximum, '账号 ' + row.accountNumber + ' 预计理智 ' + value + ' / ' + row.maximum),
        el('small', '', stamp(row.observedAt) + ' 实测 ' + row.current))
    }))
}

function accountView(account, endedAt) {
  const { alerts, tasks, battles, drops, sanity } = account
  const fact = (symbol, label, ...items) => el('div', 'fact',
    el('dt', '', icon(symbol), label), el('dd', '', ...items))
  return el('li', 'account',
    el('div', 'account-head',
      el('h3', '', el('span', 'number', el('span', 'visually-hidden', '账号 '), String(account.number)), account.server),
      alerts.length ? el('small', 'attention', account.resolved + '/' + account.total + ' 已处理')
        : el('small', 'completed', icon('completed'), '已处理')),
    alerts.length ? el('p', 'alert', icon('interrupted'), alerts.join(' · ')) : null,
    el('dl', '',
      battles.length ? fact('fight', '作战', ...battles.map(text => el('strong', '', text))) : null,
      drops.length ? fact('drop', '掉落', ...drops.map(drop => el('span', '', drop.name, el('b', '', ' × ' + drop.quantity)))) : null,
      sanity && fact('sanity', '理智', el('span', '', sanity.current + ' / ' + sanity.maximum),
        el('span', 'muted', recovery(sanity.fullAt, endedAt))),
      tasks.length ? fact('completed', '完成', tasks.join('、')) : null))
}

function reportView(run) {
  if (report.error) return el('p', 'attention report-message', report.error)
  if (!report.data) return el('p', 'muted report-message', '正在读取战报…')
  const { accounts, commonTasks, carried } = report.data
  return el('div', 'report',
    carried ? el('p', 'muted', carried + ' 个账号此前已处理') : null,
    commonTasks.length ? el('p', 'common', icon('completed'), '均已完成', el('span', '', commonTasks.join('、'))) : null,
    el('ol', '', ...accounts.map(account => accountView(account, run.updatedAt))),
    accounts.some(account => account.sanity) ? el('small', 'note', '理智为运行结束时的估算值') : null)
}

async function toggleReport(id) {
  if (report?.id === id) {
    report = null
    render()
    return
  }
  const current = { id }
  report = current
  render()
  const row = $('.disclosure[aria-expanded=true]')
  if (row) {
    const bounds = row.getBoundingClientRect()
    const bottom = innerWidth < 760 ? $('nav').getBoundingClientRect().top : innerHeight
    if (bounds.top < $('header').getBoundingClientRect().bottom || bounds.bottom + 120 > bottom) {
      row.scrollIntoView({ block: 'start' })
    }
  }
  try {
    const data = await request('reports/' + encodeURIComponent(id))
    if (report !== current) return
    if (!Array.isArray(data.accounts) || !Array.isArray(data.commonTasks)) throw Error()
    current.data = data
  } catch (error) {
    if (report !== current) return
    if (error.status === 401) return pairScreen()
    current.error = error.status === 404 ? '战报已不可用，请刷新记录。' : '战报读取失败，请重新展开。'
  }
  render()
}

function record(run, all) {
  const open = run.hasReport && report?.id === run.id
  const count = run.stepSummary ?? (run.completedSteps ? '完成 ' + run.completedSteps + ' 项' : '')
  const reason = open && report.data?.accounts.some(account => account.alerts.includes(run.reason)) ? null : run.reason
  const start = clock(run.startedAt)
  const sameDay = new Date(run.startedAt).toDateString() === new Date(run.updatedAt).toDateString()
  const end = sameDay ? clock(run.updatedAt) : stamp(run.updatedAt)
  let time = (all ? '' : day(run.startedAt) + ' ') + start
  if (run.outcome === 'interrupted') time += ' · 最后更新 ' + end
  else if (start !== end) time += ' – ' + end
  const row = run.hasReport
    ? button('', 'report-' + run.id, () => toggleReport(run.id), 'record-row disclosure')
    : el('div', 'record-row')
  const label = el('span', 'outcome ' + run.outcome, icon(run.outcome), outcomes[run.outcome])
  row.append(el('span', 'record-summary',
    el('span', 'row', el('strong', '', planTitle(run.planNumber)), el('small', '', time)),
    el('span', 'result', label, count || reason),
    count && reason && el('span', 'reason', reason)))
  if (run.hasReport) {
    row.setAttribute('aria-expanded', String(open))
    row.append(el('span', 'visually-hidden', open ? '收起战报' : '查看战报'), icon('next'))
  }
  return el('li', 'record', row, open ? reportView(run) : null)
}

function historyView(all) {
  const history = snapshot.status.history
  const section = el('section', 'records')
  if (!all) {
    const more = button('全部记录', 'history', () => navigate('history'))
    more.append(icon('next'))
    section.append(el('div', 'row section-head', el('h2', '', '最近运行'), more))
  }
  if (!history.length) section.append(el('p', 'empty', icon('history'), '还没有运行记录'))
  let list, previous
  for (const run of all ? history : history.slice(0, 3)) {
    const date = day(run.startedAt)
    if (!list || (all && previous !== date)) {
      if (all) section.append(el('h2', 'day', date))
      list = el('ol', 'panel')
      section.append(list)
      previous = date
    }
    list.append(record(run, all))
  }
  return section
}

function headline(state, title, detail) {
  return el('div', 'hero', el('div', 'headline', el('span', 'phase', state), el('h2', '', title), el('p', '', detail)))
}

function idleView(plan) {
  const panel = el('article', 'panel status idle')
  if (snapshot.status.busy) panel.append(headline('同步中', 'Mac 正忙', '正在等待进度更新'))
  else if (!plan) panel.append(headline('当前空闲', '尚无方案', '请先在 Mac 上添加方案'))
  else {
    panel.append(headline('当前空闲', planTitle(plan.number), plan.accountCount + ' 个账号 · ' + plan.tasks.length + ' 项任务'))
    if (snapshot.status.plans.length === 1) appendPlanActions(panel, plan)
    else panel.append(el('div', 'actions', button('查看方案', 'choose', () => navigate('plans'), 'secondary')))
  }
  return panel
}

function liveView(run, plan) {
  const title = run.stopping ? '正在停止…' : run.task || phases[run.phase] || '正在运行'
  const detail = [planTitle(run.planNumber),
    run.accountNumber && '账号 ' + run.accountNumber + ' / ' + run.accountCount].filter(Boolean).join(' · ')
  const started = day(run.startedAt) === '今天' ? clock(run.startedAt) : stamp(run.startedAt)
  return el('article', 'panel status live',
    headline(run.stopping ? '清理中' : '运行中', title, detail),
    el('div', 'row progress', progressBar(run.progress, 1, '整轮进度'),
      el('strong', '', Math.floor(run.progress * 100) + '%')),
    plan?.tasks.length ? taskPath(plan.tasks, run.task) : null,
    el('div', 'row timing',
      el('small', '', started + ' 开始 · ' + clock(run.updatedAt, true) + ' 更新'),
      snapshot.device.canControl && !run.stopping ? commandButton('stop', run) : null),
    run.stale ? el('p', 'attention', '进度未及时更新，显示的是上次记录。') : null)
}

function runBar(run) {
  const row = el('div', 'row mini-run',
    button(planTitle(run.planNumber) + (run.stopping ? ' · 正在停止…' : ' · 查看进度'), 'mini-run', () => navigate('overview')))
  if (snapshot.device.canControl && !run.stopping) row.append(commandButton('stop', run))
  return row
}

function sanityTile(plan) {
  const first = plan?.sanity.reduce((earliest, row) => !earliest || row.fullAt < earliest.fullAt ? row : earliest, null)
  if (!first) return el('div', 'panel tile',
    el('span', 'tile-title', icon('sanity'), '预计理智'), el('strong', '', '暂无读数'), el('small', '', '等待作战识别'))
  const tile = button('', 'sanity-' + plan.id, () => {
    readingPlan = readingPlan === plan.id ? null : plan.id
    render()
  }, 'panel tile')
  tile.setAttribute('aria-expanded', String(readingPlan === plan.id))
  tile.append(el('span', 'tile-title', icon('sanity'), '预计理智', icon('next')),
    el('strong', '', (first.estimatedCurrent ?? first.current) + ' / ' + first.maximum),
    el('small', '', '账号 ' + first.accountNumber + ' · ', el('span', '', recovery(first.fullAt))))
  return tile
}

function scheduleTile(next) {
  const tile = button('', 'plans', () => navigate('plans'), 'panel tile schedule')
  tile.append(el('span', 'tile-title', icon('calendar'), '下次定时', icon('next')),
    el('strong', '', next ? day(next.nextRunAt) + ' ' + clock(next.nextRunAt) : '未设置'),
    el('small', '', next ? planTitle(next.number) : '查看方案'))
  return tile
}

function overview() {
  const { active, plans } = snapshot.status
  const next = plans.filter(plan => plan.nextRunAt).sort((a, b) => a.nextRunAt.localeCompare(b.nextRunAt))[0]
  const plan = active ? plans.find(plan => plan.id === active.planID) : next || plans[0]
  const summary = el('section', 'summary', active ? liveView(active, plan) : idleView(plan))
  if (plans.length) summary.append(el('div', 'tiles', sanityTile(plan), scheduleTile(next)))
  if (plan?.sanity.length && readingPlan === plan.id) {
    summary.append(el('div', 'panel breakdown',
      el('h3', '', planTitle(plan.number) + ' · ' + plan.sanity.length + '/' + plan.accountCount + ' 个账号有读数'), readings(plan)))
  }
  return el('div', 'overview', summary, historyView(false))
}

function appendPlanActions(panel, plan) {
  if (!plan.ready) panel.append(el('p', 'attention', '请在 Mac 上检查方案配置。'))
  else if (plan.needsReview) panel.append(el('p', 'attention', '上次作战需要在 Mac 上确认。'))
  if (!snapshot.device.canControl || !plan.ready) return
  const controls = el('div', 'actions')
  if (plan.resumeRoundID) controls.append(commandButton('resume', plan))
  if (plan.canStart) controls.append(commandButton('start', plan))
  if (controls.childElementCount) panel.append(controls)
}

function planView(plan) {
  const active = snapshot.status.active?.planID === plan.id
  const panel = el('article', 'panel plan',
    el('div', 'row', el('h2', '', icon('plans'), planTitle(plan.number)), el('span', 'muted', plan.accountCount + ' 个账号')),
    el('p', 'muted', plan.nextRunAt ? '下次定时 · ' + day(plan.nextRunAt) + ' ' + clock(plan.nextRunAt) : '未安排定时'),
    plan.tasks.length ? taskPath(plan.tasks, active && snapshot.status.active.task) : null)
  if (active) panel.append(el('p', 'phase', snapshot.status.active.stopping ? '正在停止…' : '运行中'))
  else appendPlanActions(panel, plan)
  if (plan.sanity.length) panel.append(el('h3', '', '预计理智'), readings(plan))
  return panel
}

function plansView() {
  const { plans, active, busy } = snapshot.status
  if (!plans.length) return el('p', 'muted', '请先在 Mac 上添加方案。')
  return el('section', 'plans', !active && busy ? el('p', 'muted', 'Mac 正忙，请稍后再试。') : null,
    ...plans.map(planView))
}

function navigate(target) {
  if (target !== page) report = readingPlan = null
  page = target
  document.querySelectorAll('nav button').forEach(tab => {
    if (tab.dataset.page === page) {
      tab.setAttribute('aria-current', 'page')
      $('#page-title').textContent = { overview: '总览', plans: '自动化方案', history: '运行记录' }[page]
      $('#page-title').classList.toggle('visually-hidden', page === 'overview')
    } else tab.removeAttribute('aria-current')
  })
  render()
  window.scrollTo(0, 0)
  $('#page-title').focus({ preventScroll: true })
}

function render() {
  $('#welcome').hidden = true
  $('#workspace').hidden = false
  $('#warning').textContent = warning
  $('#device').classList.toggle('offline', Boolean(warning))
  $('#device').textContent = (warning ? '未连接' : '已连接') + (snapshot.device.canControl ? '' : ' · 只读')
  $('#device').setAttribute('aria-label', $('#device').textContent + '，连接与权限')
  $('#refresh').title = clock(snapshot.status.generatedAt, true) + ' 更新，刷新状态'
  const body = page === 'overview' ? overview() : page === 'history' ? historyView(true) : plansView()
  const view = page !== 'overview' && snapshot.status.active ? el('div', '', runBar(snapshot.status.active), body) : body
  const content = $('#content')
  if (content.firstChild?.isEqualNode(view)) return
  const key = document.activeElement?.dataset.key
  content.replaceChildren(view)
  if (key) Array.from(content.querySelectorAll('button')).find(b => b.dataset.key === key)?.focus({ preventScroll: true })
}

const localTrial = location.protocol === 'http:' && location.hostname === '127.0.0.1'

async function request(route, body) {
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), 9000)
  try {
    const headers = { 'X-AutoMAA': '1' }
    const token = localTrial && sessionStorage.getItem('automaa')
    if (token) headers.Authorization = 'Bearer ' + token
    if (body) headers['Content-Type'] = 'application/json'
    const response = await fetch('/api/v1/' + route, {
      method: body ? 'POST' : 'GET', headers, body: JSON.stringify(body),
      credentials: 'same-origin', mode: 'same-origin', cache: 'no-store', redirect: 'error', signal: controller.signal
    })
    const data = await response.json().catch(() => ({}))
    if (token && (response.status === 401 || (response.ok && route === 'logout')) &&
        sessionStorage.getItem('automaa') === token) sessionStorage.removeItem('automaa')
    if (response.status !== (route === 'command' ? 202 : 200))
      throw Object.assign(new Error(data.error || '服务返回了异常响应，请检查 Mac 上的远程访问设置。'), { status: response.status })
    if (localTrial && route === 'pair' && data.token) sessionStorage.setItem('automaa', data.token)
    return data
  } finally {
    clearTimeout(timeout)
  }
}

function notify(message, persistent = false) {
  clearTimeout(noticeTimer)
  $('#feedback').textContent = message
  if (message && $('#feedback').getBoundingClientRect().top < 60) window.scrollTo(0, 0)
  if (!persistent) noticeTimer = setTimeout(() => $('#feedback').textContent = '', 6000)
}

function welcome(title, detail, mode) {
  if (dialog.open) dialog.close()
  $('#explanation').textContent = ''
  clearTimeout(timer)
  snapshot = awaitingRun = report = readRequest = readingPlan = null
  $('#reconnect').disabled = false
  $('#workspace').hidden = true
  $('#content').replaceChildren()
  $('#welcome').hidden = false
  $('#welcome-title').textContent = title
  $('#intro').textContent = detail
  $('#pair').hidden = mode !== 'pair'
  $('#reconnect').hidden = mode !== 'retry'
  $('#pair-error').textContent = ''
  notify('')
}

function pairScreen() {
  welcome('连接 AutoMAA', '在 Mac 的「设置 → 通用 → 远程访问」中打开「管理」，选择「配对设备」。', 'pair')
}

function offline(message) {
  if (!snapshot) {
    welcome('无法连接 Mac', message, 'retry')
    return
  }
  warning = message + ' 当前显示上次读取的状态。'
  if (dialog.open) dialog.close()
  render()
}

function checkCommand() {
  if (!awaitingRun) return
  const { active, history } = snapshot.status
  const { action, runID, planID, previous, time } = awaitingRun
  const progressed = action === 'stop'
    ? active?.id !== runID || active.stopping
    : active?.planID === planID || history.some(record => record.planID === planID && !previous.includes(record.id))
  if (progressed) {
    awaitingRun = null
    notify('')
  } else if (Date.now() - time > 10000) {
    awaitingRun = null
    notify('尚未确认操作结果。请检查进度和记录，避免重复操作。', true)
  }
}

function schedule() {
  clearTimeout(timer)
  if (snapshot && !document.hidden) timer = setTimeout(refresh, awaitingRun ? 1500 : 5000)
}

async function refresh() {
  if (readRequest || submitting) return
  const currentRead = request('status')
  readRequest = currentRead
  $('#reconnect').disabled = true
  try {
    const data = await currentRead
    if (currentRead !== readRequest) return
    if (data.status?.schemaVersion !== 1 || !data.device || !data.revision ||
        !Array.isArray(data.status.plans) || !Array.isArray(data.status.history) ||
        typeof data.status.busy !== 'boolean' || !Number.isFinite(Date.parse(data.status.generatedAt)) ||
        data.status.active && data.status.active.outcome !== 'running') {
      welcome('暂时无法显示状态', '请检查 Mac 上的 AutoMAA 版本并重新加载页面。', 'retry')
      return
    }
    snapshot = data
    if (report && !data.status.history.some(run => run.id === report.id && run.hasReport)) report = null
    lastSync = Date.now()
    $('#code').value = ''
    warning = Math.abs(lastSync - Date.parse(snapshot.status.generatedAt)) > 120000
      ? '状态时间异常，已暂停控制。请检查两台设备的系统时间。' : ''
    checkCommand()
    if ($('#workspace').hidden) navigate('overview')
    else render()
  } catch (error) {
    if (currentRead !== readRequest) return
    if (error.status === 401) {
      const expired = Boolean(snapshot)
      pairScreen()
      if (expired) $('#pair-error').textContent = '设备授权已失效，请重新配对。'
    } else offline(error.status && error.message || '请检查网络，确认 Mac 已唤醒且远程访问已开启。')
  } finally {
    if (currentRead === readRequest) {
      readRequest = null
      $('#reconnect').disabled = false
      schedule()
    }
  }
}

function canCommand(action) {
  if (snapshot?.device.canControl !== true || warning || submitting || awaitingRun) return false
  const { active, busy } = snapshot.status
  return action === 'stop' ? active && !active.stopping : !busy && !active
}

function commandButton(action, item) {
  const title = action === 'start' && item.restartRoundID ? '开始新一轮' : actions[action]
  const control = button(title, action + item.id, () => confirmAction(action, item.id, title),
    action === 'stop' ? 'stop' : action === 'start' ? 'primary' : 'secondary')
  control.prepend(icon(action))
  control.disabled = !canCommand(action)
  return control
}

function confirmAction(action, id, title) {
  if (!canCommand(action)) return
  const { active, plans } = snapshot.status
  const plan = plans.find(item => item.id === id)
  const command = { action, revision: snapshot.revision, requestID: crypto.randomUUID() }
  let detail, label
  if (action === 'stop') {
    if (active?.id !== id) return
    command.runID = id
    command.planID = active.planID
    label = planTitle(active.planNumber)
    detail = '将终止当前任务并关闭正在运行的客户端。已完成的步骤会保留。'
  } else {
    if (!plan?.ready) return
    command.planID = plan.id
    label = planTitle(plan.number)
    if (action === 'resume') {
      if (!plan.resumeRoundID) return
      command.roundID = plan.resumeRoundID
      detail = '将继续上次未完成的任务，沿用本轮已记录的作战次数。'
    } else {
      if (!plan.canStart) return
      command.roundID = plan.restartRoundID
      detail = '将为 ' + plan.accountCount + ' 个账号执行 ' + plan.tasks.length + ' 项任务。' +
        (plan.restartRoundID ? '重新开始会重算本轮作战次数，可能再次消耗理智。' : '将按方案设置消耗游戏资源。')
    }
  }
  confirmDialog(label + ' · ' + title + '？', detail, title, async () => {
    if (!canCommand(action) || Date.now() - lastSync > 15000 || document.hidden ||
        (command.runID && snapshot.status.active?.id !== command.runID)) {
      dialog.close()
      notify('运行状态已变化，请刷新后再确认。', true)
      await refresh()
      return
    }
    const previous = snapshot.status.history.map(run => run.id)
    readRequest = null
    submitting = true
    dialog.close()
    render()
    try {
      await request('command', command)
      if (!snapshot) return
      awaitingRun = { ...command, time: Date.now(), previous }
      notify('请求已受理，请查看运行进度。', true)
      navigate('overview')
    } catch (error) {
      if (!snapshot) return
      if (error.status === 401) pairScreen()
      else if (error.status && error.status < 500) notify(error.message || '操作未执行，请刷新后重试。', true)
      else {
        awaitingRun = { ...command, time: Date.now(), previous }
        notify(error.status && error.message || '无法确认操作结果，请先检查进度和记录。', true)
      }
    } finally {
      submitting = false
      if (snapshot) await refresh()
    }
  }, action === 'stop' || Boolean(action === 'start' && command.roundID))
}

function confirmDialog(title, text, action, onAccept, destructive) {
  $('#question').textContent = title
  $('#explanation').textContent = text
  $('#dialog-error').textContent = ''
  const accept = $('#accept')
  accept.textContent = action
  accept.className = destructive ? 'destructive' : 'primary'
  accept.onclick = onAccept
  dialog.showModal()
}

$('#cancel').onclick = () => dialog.close()
dialog.oncancel = event => { if (submitting) event.preventDefault() }
dialog.onclose = () => {
  $('#accept').onclick = null
  $('#explanation').textContent = ''
}

$('#device').onclick = () => {
  if (submitting) return
  const { name, canControl } = snapshot.device
  const grant = canControl ? '可查看和控制' : '只读'
  const info = name + ' · ' + grant + '\n上次更新 ' + stamp(snapshot.status.generatedAt)
  confirmDialog('连接与权限', info + '\n退出后，需要重新配对才能访问这台 Mac。', '退出配对', async () => {
    readRequest = null
    submitting = true
    $('#accept').disabled = $('#cancel').disabled = true
    try {
      await request('logout', {})
      pairScreen()
    } catch (error) {
      if (error.status === 401) pairScreen()
      else $('#dialog-error').textContent = '无法确认退出结果。请在 Mac 上移除此设备。'
    } finally {
      submitting = false
      $('#accept').disabled = $('#cancel').disabled = false
      if (snapshot) refresh()
    }
  }, true)
}

$('#name').value = /Android/.test(navigator.userAgent) ? 'Android' : /iPhone/.test(navigator.userAgent) ? 'iPhone' :
  /iPad|Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1 ? 'iPad' : '浏览器'

$('#pair').onsubmit = async event => {
  event.preventDefault()
  const code = $('#code').value.replace(/[\s-]/g, '')
  const name = $('#name').value.trim()
  if (submitting) return
  const error = $('#pair-error')
  if (!/^\d{12}$/.test(code) || !name) {
    error.textContent = !name ? '请输入设备名称。' : '请输入 12 位配对码。'
    return
  }
  submitting = true
  $('#pair button').disabled = true
  error.textContent = ''
  try {
    await request('pair', { code, name })
    $('#code').value = ''
    submitting = false
    await refresh()
  } catch (failure) {
    error.textContent = failure.status && failure.message || '未能确认配对结果，请检查网络并刷新页面。'
  } finally {
    submitting = false
    $('#pair button').disabled = false
  }
}

document.querySelectorAll('nav button').forEach(tab => tab.onclick = () => navigate(tab.dataset.page))
$('#refresh').onclick = $('#reconnect').onclick = refresh

if (window.isSecureContext && crypto.randomUUID) {
  if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/sw.js').catch(() => console.warn('未能启用离线页面。'))
  }
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) {
      if (snapshot) readRequest = null
      clearTimeout(timer)
      if (dialog.open) dialog.close()
    } else if (snapshot) {
      warning = '正在重新连接，请稍候。'
      render()
      refresh()
    }
  })
  window.addEventListener('offline', () => {
    if (snapshot) {
      readRequest = null
      offline('网络已断开，请检查连接。')
      schedule()
    }
  })
  window.addEventListener('online', () => {
    if (snapshot || !$('#reconnect').hidden) refresh()
  })
  refresh()
} else {
  welcome('请使用安全连接', '请在新版浏览器中打开 Mac 提供的 HTTPS 地址，再进行配对。')
}
