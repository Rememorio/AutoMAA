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
let readRequest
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
  return d.getMonth() + 1 + '月' + d.getDate() + '日 ' + clock(d)
}

function recovery(fullAt, reference) {
  if (Date.parse(fullAt) <= Date.parse(reference)) return '已满'
  const sameDay = new Date(fullAt).toDateString() === new Date(reference).toDateString()
  return (sameDay ? clock(fullAt) : stamp(fullAt)) + ' 回满'
}

function taskPath(tasks, active) {
  const list = el('ol', 'sequence')
  list.setAttribute('aria-label', '任务顺序')
  for (const title of tasks) {
    const item = el('li', '', icon(taskIcons[title] || 'plans'), title)
    if (title === active) item.setAttribute('aria-current', 'step')
    list.append(item)
  }
  return list
}

function readings(plan) {
  if (!plan?.sanity.length) return null
  return el('section', 'readings', el('h3', '', '预计理智'),
    ...plan.sanity.map(row => el('div', 'reading',
      el('div', 'row', '账号 ' + row.accountNumber,
        el('strong', '', (row.estimatedCurrent ?? row.current) + ' / ' + row.maximum),
        row.fullAt && el('span', 'muted', recovery(row.fullAt, snapshot.status.generatedAt))),
      el('small', '', stamp(row.observedAt) + ' 实测 ' + row.current))))
}

function accountView(account, endedAt) {
  const { alerts, tasks, battles, drops, sanity } = account
  const name = '账号 ' + account.number + ' · ' + account.server
  return el('li', 'account',
    el('div', 'row', el('h3', '', name),
      alerts.length ? el('small', 'attention', account.resolved + '/' + account.total + ' 已处理')
        : !battles.length && !tasks.length ? el('small', 'completed', '完成') : null),
    ...alerts.map(text => el('p', 'attention', text)),
    ...battles.map(text => el('p', 'battle', icon('fight'), text)),
    drops.length ? el('p', 'facts', '已识别掉落', ...drops.map(drop => el('span', '', drop.name + ' × ' + drop.quantity))) : null,
    sanity && el('p', 'facts', '结束时预计理智 ' + sanity.current + '/' + sanity.maximum,
      el('span', '', recovery(sanity.fullAt, endedAt))),
    tasks.length ? el('p', '', '已完成　' + tasks.join('、')) : null)
}

function reportView(run) {
  if (report.error) return el('p', 'attention', report.error)
  if (!report.data) return el('p', '', '正在读取战报…')
  const { accounts, commonTasks, carried } = report.data
  return el('div', 'report',
    carried ? el('p', '', carried + ' 个账号此前已处理') : null,
    commonTasks.length ? el('p', '', '均已完成　' + commonTasks.join('、')) : null,
    el('ol', '', ...accounts.map(account => accountView(account, run.updatedAt))))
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

function record(run) {
  const label = el('span', 'outcome ' + run.outcome, icon(run.outcome), outcomes[run.outcome])
  const count = run.stepSummary ?? '完成 ' + run.completedSteps + ' 项'
  const end = run.outcome === 'interrupted' ? ' · 最后更新 ' : ' – '
  const sameDay = new Date(run.startedAt).toDateString() === new Date(run.updatedAt).toDateString()
  const open = run.hasReport && report?.id === run.id
  const time = el('small', '', stamp(run.startedAt) + end, el('span', '', sameDay ? clock(run.updatedAt) : stamp(run.updatedAt)))
  const footer = el('div', 'row record-footer', time)
  if (run.hasReport) {
    const show = button(open ? '收起' : '战报', 'report-' + run.id, () => toggleReport(run.id), 'link disclosure')
    show.setAttribute('aria-expanded', String(open))
    show.setAttribute('aria-label', (open ? '收起' : '查看') + planTitle(run.planNumber) + ' ' + stamp(run.startedAt) + ' 的战报')
    show.append(icon('next'))
    footer.append(show)
  }
  return el('li', 'record', el('div', 'row', el('strong', '', planTitle(run.planNumber)), label),
    el('p', '', count),
    run.reason && el('p', 'attention', run.reason),
    footer, open ? reportView(run) : null)
}

function historyView(all) {
  const history = snapshot.status.history
  return el('section', 'records',
    !all ? el('div', 'row', el('h2', '', '最近运行'), button('全部记录', 'history', () => navigate('history'))) : null,
    history.length ? el('ol', 'panel', ...(all ? history : history.slice(0, 3)).map(record))
      : el('p', 'muted', '还没有运行记录。方案结束后可在这里查看结果。'))
}

function liveView(run, plan) {
  const progress = el('progress', '')
  progress.max = 1
  progress.value = run.progress
  progress.setAttribute('aria-label', '整轮进度')
  const account = run.accountNumber ? '账号 ' + run.accountNumber + ' / ' + run.accountCount : ''
  const title = run.stopping ? '正在停止…' : run.task || phases[run.phase] || '正在运行'
  const detail = el('article', 'panel live',
    el('div', 'row', el('span', 'eyebrow', planTitle(run.planNumber)), el('span', 'muted', account)),
    el('div', 'row', el('h2', '', title), el('strong', 'percent', Math.floor(run.progress * 100) + '%')),
    progress, plan && taskPath(plan.tasks, run.task),
    el('small', '', stamp(run.startedAt) + ' 开始 · ' + clock(run.updatedAt, true) + ' 更新'))
  if (run.stale) detail.append(el('p', 'attention', '进度未及时更新，显示的是上次记录。'))
  if (snapshot.device.canControl && !run.stopping) detail.append(commandButton('stop', run))
  return detail
}

function runBar(run) {
  const row = el('div', 'row mini-run',
    button(planTitle(run.planNumber) + (run.stopping ? ' · 正在停止…' : ' · 查看进度'), 'mini-run', () => navigate('overview')))
  if (snapshot.device.canControl && !run.stopping) row.append(commandButton('stop', run))
  return row
}

function overview() {
  const { active, plans, busy } = snapshot.status
  const next = plans.filter(plan => plan.nextRunAt).sort((a, b) => a.nextRunAt.localeCompare(b.nextRunAt))[0]
  const current = plans.find(plan => plan.id === active?.planID)
  const nextTitle = next ? planTitle(next.number) + ' · ' + stamp(next.nextRunAt) : '未安排定时'
  const section = el('section', 'summary')
  if (active) section.append(liveView(active, current))
  else section.append(el('div', 'panel idle', icon(busy ? 'clock' : 'completed'),
    el('h2', '', busy ? 'Mac 正忙' : '当前空闲'),
    el('p', 'muted', busy ? '正在等待运行状态更新。' : plans.length ? '没有正在执行的方案。' : '请先在 Mac 上添加方案。')))
  section.append(el('div', 'row schedule', el('div', '', el('h3', '', '下次计划'), nextTitle),
    button('查看方案', 'plans', () => navigate('plans'))))
  const selected = current || next || plans[0]
  const sanity = readings(selected)
  if (sanity) {
    if (!current) sanity.querySelector('h3').prepend(planTitle(selected.number) + ' · ')
    section.append(sanity)
  }
  return el('div', 'overview', section, historyView(false))
}

function planView(plan) {
  const active = snapshot.status.active?.planID === plan.id
  const panel = el('article', 'panel plan',
    el('div', 'row', el('h2', '', planTitle(plan.number)), el('span', 'muted', plan.accountCount + ' 个账号')),
    el('p', 'muted', plan.nextRunAt ? '下次计划 ' + stamp(plan.nextRunAt) : '未安排定时'),
    plan.tasks.length ? taskPath(plan.tasks) : null, readings(plan))
  if (active) panel.append(el('p', 'eyebrow', snapshot.status.active.stopping ? '正在停止…' : '运行中'))
  else {
    if (!plan.ready) panel.append(el('p', 'attention', '请在 Mac 上检查方案配置。'))
    else if (plan.needsReview) panel.append(el('p', 'attention', '上次作战需要在 Mac 上确认。'))
    if (snapshot.device.canControl && plan.ready) {
      const controls = el('div', 'actions')
      if (plan.resumeRoundID) controls.append(commandButton('resume', plan))
      if (plan.canStart) controls.append(commandButton('start', plan))
      if (controls.childElementCount) panel.append(controls)
    }
  }
  return panel
}

function plansView() {
  const { plans, active, busy } = snapshot.status
  if (!plans.length) return el('p', 'muted', '请先在 Mac 上添加方案。')
  return el('section', 'plans', !active && busy ? el('p', 'muted', 'Mac 正忙，请稍后再试。') : null,
    ...plans.map(planView))
}

function navigate(target) {
  if (target !== page) report = null
  page = target
  document.querySelectorAll('nav button').forEach(tab => {
    if (tab.dataset.page === page) {
      tab.setAttribute('aria-current', 'page')
      $('#page-title').textContent = tab.textContent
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
  $('#refresh span').textContent = clock(snapshot.status.generatedAt, true) + ' 更新'
  $('#refresh').setAttribute('aria-label', $('#refresh span').textContent + '，刷新状态')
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
  snapshot = awaitingRun = report = readRequest = null
  $('#refresh').disabled = $('#reconnect').disabled = false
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
  welcome('连接 AutoMAA', '在 Mac 上打开「设置 → 通用 → 远程访问 → 管理… → 配对设备」，输入显示的配对码。', 'pair')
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
  $('#refresh').disabled = $('#reconnect').disabled = true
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
      $('#refresh').disabled = $('#reconnect').disabled = false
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
      awaitingRun = { ...command, time: Date.now(), previous }
      notify('请求已受理，请查看运行进度。', true)
      navigate('overview')
    } catch (error) {
      if (error.status === 401) pairScreen()
      else if (error.status && error.status < 500) notify(error.message || '操作未执行，请刷新后重试。', true)
      else {
        awaitingRun = { ...command, time: Date.now(), previous }
        notify(error.status && error.message || '无法确认操作结果，请先检查进度和记录。', true)
      }
    } finally {
      submitting = false
      await refresh()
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
  confirmDialog('连接与权限', name + ' · ' + grant + '\n退出后，需要重新配对才能访问这台 Mac。', '退出配对', async () => {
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
