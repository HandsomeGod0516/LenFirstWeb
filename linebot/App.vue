<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'

type TargetType = 'user' | 'group' | 'room'
type ScheduleKind = 'once' | 'daily' | 'weekly'

interface AllowlistEntry {
  id: string
  label: string
  type: TargetType
  addedAt: number
}

interface KnownTarget {
  id: string
  label: string
  type: TargetType
  lastSeen: number
}

interface ScheduleItem {
  id: string
  targetId: string
  targetType: TargetType
  targetLabel: string
  kind: ScheduleKind
  time: string
  date?: string
  weekdays?: number[]
  maxRuns?: number
  runCount?: number
  message: string
  enabled: boolean
  createdBy: string
  createdAt: number
  lastFiredMinute?: string
}

interface PushQuotaStatus {
  month: string
  used: number
  limit: number
}

interface BotSettings {
  schedulesEnabled: boolean
}

interface UsageActorStat {
  id: string
  label: string
  count: number
  lastUsedAt: number
}

interface UsageSummary {
  month: string
  totalInteractions: number
  todayDate: string
  todayInteractions: number
  todayActiveUsers: number
  monthActiveUsers: number
  monthActiveChats: number
  topUsers: UsageActorStat[]
  topChats: UsageActorStat[]
}

interface OverviewResponse {
  allowlist: AllowlistEntry[]
  knownTargets: KnownTarget[]
  schedules: ScheduleItem[]
  pushQuota: PushQuotaStatus
  settings?: BotSettings
  usage?: UsageSummary
  ownerUserId: string | null
}

const WEEKDAYS = [
  { value: 1, label: '一' },
  { value: 2, label: '二' },
  { value: 3, label: '三' },
  { value: 4, label: '四' },
  { value: 5, label: '五' },
  { value: 6, label: '六' },
  { value: 0, label: '日' },
]

const tab = ref<'schedules' | 'allowlist' | 'usage'>('schedules')
const loading = ref(false)
const saving = ref(false)
const errorMsg = ref('')
const okMsg = ref('')

const allowlist = ref<AllowlistEntry[]>([])
const knownTargets = ref<KnownTarget[]>([])
const schedules = ref<ScheduleItem[]>([])
const pushQuota = ref<PushQuotaStatus>({ month: '', used: 0, limit: 180 })
const settings = ref<BotSettings>({ schedulesEnabled: true })
const usage = ref<UsageSummary>({
  month: '',
  totalInteractions: 0,
  todayDate: '',
  todayInteractions: 0,
  todayActiveUsers: 0,
  monthActiveUsers: 0,
  monthActiveChats: 0,
  topUsers: [],
  topChats: [],
})
const ownerUserId = ref<string | null>(null)

function todayTaipei(): string {
  const tpe = new Date(Date.now() + 8 * 60 * 60 * 1000)
  return tpe.toISOString().slice(0, 10)
}

const schedTargetId = ref('')
const schedCustomTargetId = ref('')
const schedKind = ref<ScheduleKind>('daily')
const schedDate = ref(todayTaipei())
const schedTime = ref('19:30')
const schedWeekdays = ref<number[]>([1, 3, 5])
const schedMaxRuns = ref<string>('')
const schedMessage = ref('')

const newAllowId = ref('')
const newAllowLabel = ref('')

function showOk(msg: string) {
  okMsg.value = msg
  errorMsg.value = ''
  setTimeout(() => {
    if (okMsg.value === msg) okMsg.value = ''
  }, 3500)
}

async function apiFetch<T = any>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, {
    credentials: 'include',
    headers: { 'Content-Type': 'application/json', ...(init?.headers || {}) },
    ...init,
  })
  const text = await res.text()
  let data: any = null
  try {
    data = text ? JSON.parse(text) : null
  } catch {
    data = { message: text }
  }
  if (!res.ok) {
    throw new Error(data?.statusMessage || data?.error || data?.message || `HTTP ${res.status}`)
  }
  return data as T
}

async function loadOverview() {
  loading.value = true
  errorMsg.value = ''
  try {
    const data = await apiFetch<OverviewResponse>('/api/admin/linebot/overview')
    allowlist.value = data.allowlist || []
    knownTargets.value = data.knownTargets || []
    schedules.value = data.schedules || []
    pushQuota.value = data.pushQuota || { month: '', used: 0, limit: 180 }
    settings.value = data.settings || { schedulesEnabled: true }
    if (data.usage) usage.value = data.usage
    ownerUserId.value = data.ownerUserId || null

    if (!schedTargetId.value && targetOptions.value.length > 0) {
      schedTargetId.value = targetOptions.value[0].id
    }
  } catch (e: any) {
    errorMsg.value = e?.message || '載入小Len管理資料失敗'
  } finally {
    loading.value = false
  }
}

onMounted(loadOverview)

const quotaPercent = computed(() => {
  if (!pushQuota.value.limit) return 0
  return Math.min(100, Math.round((pushQuota.value.used / pushQuota.value.limit) * 100))
})

const targetOptions = computed(() => {
  const map = new Map<string, { id: string; label: string; type: TargetType }>()
  for (const a of allowlist.value) {
    map.set(a.id, { id: a.id, label: a.label, type: a.type })
  }
  for (const k of knownTargets.value) {
    if (!map.has(k.id)) {
      map.set(k.id, { id: k.id, label: k.label, type: k.type })
    }
  }
  return Array.from(map.values())
})

const unallowedKnownTargets = computed(() => {
  const allowedIds = new Set(allowlist.value.map(a => a.id))
  return knownTargets.value.filter(k => !allowedIds.has(k.id))
})

function typeLabel(t: TargetType): string {
  if (t === 'group') return '群組'
  if (t === 'room') return '多人'
  return '用戶'
}

function formatRule(item: ScheduleItem): string {
  const base =
    item.kind === 'once'
      ? `單次 ${item.date || ''} ${item.time}`
      : item.kind === 'daily'
        ? `每天 ${item.time}`
        : `每週${(item.weekdays || []).map(d => ['日', '一', '二', '三', '四', '五', '六'][d] || '').filter(Boolean).join('、')} ${item.time}`

  const runs = item.runCount ?? 0
  if (item.kind === 'once') {
    return `${base}（${runs}/1次）`
  }
  if (typeof item.maxRuns === 'number' && item.maxRuns > 0) {
    return `${base}（${runs}/${item.maxRuns}次）`
  }
  return runs > 0 ? `${base}（已推 ${runs} 次）` : `${base}（不限次）`
}

function toggleWeekday(day: number) {
  if (schedWeekdays.value.includes(day)) {
    schedWeekdays.value = schedWeekdays.value.filter(d => d !== day)
  } else {
    schedWeekdays.value = [...schedWeekdays.value, day].sort((a, b) => a - b)
  }
}

async function handleToggleGlobalSchedules() {
  const nextVal = !settings.value.schedulesEnabled
  saving.value = true
  errorMsg.value = ''
  try {
    const res = await apiFetch<{ settings: BotSettings }>('/api/admin/linebot/settings', {
      method: 'PUT',
      body: JSON.stringify({ schedulesEnabled: nextVal }),
    })
    settings.value = res.settings
    showOk(nextVal ? '🟢 已開啟排程總開關，所有啟用中的排程將準時推播' : '⏸️ 已關閉排程總開關，所有定時推播已全面暫停')
  } catch (e: any) {
    errorMsg.value = e?.message || '切換排程總開關失敗'
  } finally {
    saving.value = false
  }
}

async function handleCreateSchedule() {
  const targetId = (schedTargetId.value === '__CUSTOM__' ? schedCustomTargetId.value : schedTargetId.value).trim()
  if (!targetId) {
    errorMsg.value = '請選擇或輸入要推播的群組／用戶 ID'
    return
  }
  if (!schedMessage.value.trim()) {
    errorMsg.value = '請輸入提醒內容'
    return
  }
  if (schedKind.value === 'weekly' && schedWeekdays.value.length === 0) {
    errorMsg.value = '每週排程至少需選擇一天'
    return
  }

  let parsedMaxRuns: number | undefined
  if (schedKind.value !== 'once' && schedMaxRuns.value.trim()) {
    const n = Number.parseInt(schedMaxRuns.value.trim(), 10)
    if (Number.isNaN(n) || n < 1) {
      errorMsg.value = '提醒次數上限請輸入正整數（或留空代表不限次數）'
      return
    }
    parsedMaxRuns = n
  }

  const matched = targetOptions.value.find(t => t.id === targetId)
  saving.value = true
  errorMsg.value = ''
  try {
    await apiFetch('/api/admin/linebot/schedules', {
      method: 'POST',
      body: JSON.stringify({
        targetId,
        targetLabel: matched?.label || targetId.slice(0, 8),
        kind: schedKind.value,
        time: schedTime.value,
        date: schedKind.value === 'once' ? schedDate.value : undefined,
        weekdays: schedKind.value === 'weekly' ? schedWeekdays.value : undefined,
        maxRuns: parsedMaxRuns,
        message: schedMessage.value.trim(),
      }),
    })
    schedMessage.value = ''
    schedMaxRuns.value = ''
    showOk('已新增排程提醒！')
    await loadOverview()
  } catch (e: any) {
    errorMsg.value = e?.message || '新增排程失敗'
  } finally {
    saving.value = false
  }
}

async function handleToggleSchedule(item: ScheduleItem) {
  saving.value = true
  errorMsg.value = ''
  try {
    const res = await apiFetch<{ schedule: ScheduleItem }>(
      `/api/admin/linebot/schedules/${encodeURIComponent(item.id)}`,
      {
        method: 'PATCH',
        body: JSON.stringify({ enabled: !item.enabled }),
      },
    )
    Object.assign(item, res.schedule)
    showOk(item.enabled ? '已啟用排程' : '已暫停排程')
  } catch (e: any) {
    errorMsg.value = e?.message || '更新失敗'
  } finally {
    saving.value = false
  }
}

async function handleDeleteSchedule(item: ScheduleItem) {
  if (!window.confirm(`確定刪除排程「${item.message}」？`)) return
  saving.value = true
  errorMsg.value = ''
  try {
    await apiFetch(`/api/admin/linebot/schedules/${encodeURIComponent(item.id)}`, {
      method: 'DELETE',
    })
    schedules.value = schedules.value.filter(s => s.id !== item.id)
    showOk('已刪除排程')
  } catch (e: any) {
    errorMsg.value = e?.message || '刪除失敗'
  } finally {
    saving.value = false
  }
}

async function persistAllowlist(nextList: AllowlistEntry[], successMsg = '白名單已更新並即時生效！') {
  saving.value = true
  errorMsg.value = ''
  try {
    const res = await apiFetch<{ allowlist: AllowlistEntry[] }>('/api/admin/linebot/allowlist', {
      method: 'PUT',
      body: JSON.stringify({ entries: nextList }),
    })
    allowlist.value = res.allowlist
    showOk(successMsg)
  } catch (e: any) {
    errorMsg.value = e?.message || '更新白名單失敗'
  } finally {
    saving.value = false
  }
}

async function handleAddAllowManual() {
  const id = newAllowId.value.trim()
  if (!id) {
    errorMsg.value = '請輸入 LINE ID（U 開頭或 C 開頭）'
    return
  }
  if (allowlist.value.some(a => a.id === id)) {
    errorMsg.value = '這個 ID 已經在白名單裡囉'
    return
  }
  const type: TargetType = id.startsWith('C') ? 'group' : id.startsWith('R') ? 'room' : 'user'
  const next = [
    ...allowlist.value,
    {
      id,
      label: newAllowLabel.value.trim() || `${typeLabel(type)} ${id.slice(0, 8)}`,
      type,
      addedAt: Date.now(),
    },
  ]
  await persistAllowlist(next, `已將 ${newAllowLabel.value.trim() || id} 加入白名單！`)
  newAllowId.value = ''
  newAllowLabel.value = ''
}

async function handleQuickAddKnown(target: KnownTarget) {
  const next = [
    ...allowlist.value,
    { id: target.id, label: target.label, type: target.type, addedAt: Date.now() },
  ]
  await persistAllowlist(next, `已將「${target.label}」加入白名單！`)
}

async function handleRemoveAllow(entry: AllowlistEntry) {
  if (ownerUserId.value && entry.id === ownerUserId.value) return
  if (!window.confirm(`確定從白名單移除「${entry.label}」？`)) return
  const next = allowlist.value.filter(a => a.id !== entry.id)
  await persistAllowlist(next, `已移除「${entry.label}」`)
}

function fmtRelativeTime(ts: number): string {
  const diffMin = Math.max(0, Math.floor((Date.now() - ts) / 60000))
  if (diffMin < 1) return '剛剛'
  if (diffMin < 60) return `${diffMin} 分鐘前`
  const diffHr = Math.floor(diffMin / 60)
  if (diffHr < 24) return `${diffHr} 小時前`
  return `${Math.floor(diffHr / 24)} 天前`
}
</script>

<template>
  <div class="lb">
    <header class="lb-head">
      <div>
        <p class="kicker">LINE BOT CONSOLE</p>
        <h1 class="title">小Len 管理後台</h1>
      </div>
      <div class="head-actions">
        <button class="btn-ghost" :disabled="loading" @click="loadOverview">
          {{ loading ? '同步中…' : '↻ 重新整理' }}
        </button>
      </div>
    </header>

    <!-- 關鍵狀態總覽列：一眼掌握排程總開關、活躍人數、推播額度 -->
    <section class="metrics">
      <div class="metric-card">
        <span class="m-lbl">今日活躍人數</span>
        <strong class="m-val">{{ usage.todayActiveUsers }} <small>人</small></strong>
        <span class="m-sub">今日互動 {{ usage.todayInteractions }} 次</span>
      </div>
      <div class="metric-card">
        <span class="m-lbl">本月活躍人數（{{ usage.month || '當月' }}）</span>
        <strong class="m-val">{{ usage.monthActiveUsers }} <small>人</small></strong>
        <span class="m-sub">{{ usage.monthActiveChats }} 個聊天室 · 共 {{ usage.totalInteractions }} 次</span>
      </div>
      <div class="metric-card" :class="{ warn: quotaPercent >= 80 }">
        <div class="quota-top">
          <span class="m-lbl">本月免費 Push 額度</span>
          <strong class="quota-num">{{ pushQuota.used }} / {{ pushQuota.limit }}</strong>
        </div>
        <div class="quota-bar">
          <div class="quota-fill" :style="{ width: `${quotaPercent}%` }" />
        </div>
        <span class="m-sub">上限鎖死 180 則（LINE 免費送 200 則）</span>
      </div>
      <div class="metric-card master-card" :class="{ paused: !settings.schedulesEnabled }">
        <div class="master-top">
          <div>
            <span class="m-lbl">排程推播總開關</span>
            <strong class="m-val-sm">
              {{ settings.schedulesEnabled ? '🟢 運作中' : '⏸️ 已全面暫停' }}
            </strong>
          </div>
          <button
            type="button"
            :class="['switch', { on: settings.schedulesEnabled }]"
            :disabled="saving"
            :aria-pressed="settings.schedulesEnabled"
            @click="handleToggleGlobalSchedules"
          >
            <span class="knob" />
          </button>
        </div>
        <span class="m-sub">
          {{ settings.schedulesEnabled ? '關閉可瞬間暫停全部定時推播' : '目前不會發送任何排程 Push' }}
        </span>
      </div>
    </section>

    <nav class="tabs">
      <button :class="['tab', { active: tab === 'schedules' }]" @click="tab = 'schedules'">
        ⏰ 排程提醒（{{ schedules.length }}）
      </button>
      <button :class="['tab', { active: tab === 'allowlist' }]" @click="tab = 'allowlist'">
        🛡️ 白名單管理（{{ allowlist.length }}）
      </button>
      <button :class="['tab', { active: tab === 'usage' }]" @click="tab = 'usage'">
        📊 使用人數統計（{{ usage.monthActiveUsers }}人）
      </button>
    </nav>

    <div v-if="errorMsg" class="toast err" @click="errorMsg = ''">
      <span>{{ errorMsg }}</span>
      <span>×</span>
    </div>
    <div v-if="okMsg" class="toast ok" @click="okMsg = ''">
      <span>{{ okMsg }}</span>
      <span>×</span>
    </div>

    <!-- ==================== TAB 1: 排程提醒 ==================== -->
    <section v-if="tab === 'schedules'" class="stack">
      <div v-if="!settings.schedulesEnabled" class="banner-paused">
        ⏸️ 目前「排程推播總開關」已關閉，下方所有排程都不會觸發。需要恢復時請點擊右上角總開關開啟。
      </div>

      <div class="card">
        <h2 class="card-title">＋ 新增排程提醒</h2>
        <p class="card-sub">
          除了在這裡建立，也能直接在 LINE 口語說「@小Len 5 分鐘後跟我打個招呼」或「每天晚上 8 點提醒健身，提醒 5 次」。
        </p>

        <div class="form-grid">
          <label class="field">
            <span class="lbl">發送目標（群組／用戶）</span>
            <select v-model="schedTargetId" class="input">
              <option v-for="t in targetOptions" :key="t.id" :value="t.id">
                [{{ typeLabel(t.type) }}] {{ t.label }}（{{ t.id.slice(0, 8) }}…）
              </option>
              <option value="__CUSTOM__">手動輸入 LINE ID…</option>
            </select>
          </label>

          <label v-if="schedTargetId === '__CUSTOM__'" class="field">
            <span class="lbl">手動輸入目標 ID（C... 或 U...）</span>
            <input v-model="schedCustomTargetId" class="input" placeholder="例如 C41dfb9b8d7..." />
          </label>

          <div class="field">
            <span class="lbl">重複頻率</span>
            <div class="pill-row">
              <button
                type="button"
                :class="['pill', { active: schedKind === 'once' }]"
                @click="schedKind = 'once'"
              >單次（1次）</button>
              <button
                type="button"
                :class="['pill', { active: schedKind === 'daily' }]"
                @click="schedKind = 'daily'"
              >每天</button>
              <button
                type="button"
                :class="['pill', { active: schedKind === 'weekly' }]"
                @click="schedKind = 'weekly'"
              >每週</button>
            </div>
          </div>

          <label v-if="schedKind === 'once'" class="field">
            <span class="lbl">日期（台灣時間）</span>
            <input v-model="schedDate" type="date" class="input" />
          </label>

          <label class="field">
            <span class="lbl">時間（24 小時制台灣時間）</span>
            <input v-model="schedTime" type="time" class="input" />
          </label>

          <label v-if="schedKind !== 'once'" class="field">
            <span class="lbl">提醒次數上限（留空 = 不限次數）</span>
            <input
              v-model="schedMaxRuns"
              type="number"
              min="1"
              max="365"
              class="input"
              placeholder="例如 5（達次數自動停用）"
            />
          </label>

          <div v-if="schedKind === 'weekly'" class="field field-wide">
            <span class="lbl">星期幾觸發</span>
            <div class="pill-row">
              <button
                v-for="w in WEEKDAYS"
                :key="w.value"
                type="button"
                :class="['pill', { active: schedWeekdays.includes(w.value) }]"
                @click="toggleWeekday(w.value)"
              >週{{ w.label }}</button>
            </div>
          </div>

          <label class="field field-wide">
            <span class="lbl">提醒內容</span>
            <textarea
              v-model="schedMessage"
              rows="2"
              class="input"
              placeholder="例如：各位該去健身打卡了，不准偷懶！"
            />
          </label>
        </div>

        <div class="card-foot">
          <button class="btn-primary" :disabled="saving" @click="handleCreateSchedule">
            {{ saving ? '儲存中…' : '新增排程' }}
          </button>
        </div>
      </div>

      <div class="card">
        <h2 class="card-title">排程清單（{{ schedules.length }}）</h2>
        <p v-if="!schedules.length" class="empty">目前沒有任何排程提醒。</p>

        <ul v-else class="list">
          <li v-for="s in schedules" :key="s.id" :class="['row', { off: !s.enabled }]">
            <div class="row-main">
              <div class="row-top">
                <span :class="['dot', s.enabled ? 'on' : 'paused']" />
                <span class="badge">{{ typeLabel(s.targetType) }}</span>
                <strong class="row-name">{{ s.targetLabel }}</strong>
                <span class="rule">{{ formatRule(s) }}</span>
              </div>
              <p class="row-msg">{{ s.message }}</p>
              <p class="row-meta">
                建立者：{{ s.createdBy }}
                <template v-if="s.lastFiredMinute"> · 上次推播：{{ s.lastFiredMinute }}</template>
              </p>
            </div>
            <div class="row-actions">
              <button class="btn-ghost" :disabled="saving" @click="handleToggleSchedule(s)">
                {{ s.enabled ? '暫停' : '啟用' }}
              </button>
              <button class="btn-danger" :disabled="saving" @click="handleDeleteSchedule(s)">
                刪除
              </button>
            </div>
          </li>
        </ul>
      </div>
    </section>

    <!-- ==================== TAB 2: 白名單管理 ==================== -->
    <section v-else-if="tab === 'allowlist'" class="stack">
      <div class="card">
        <div class="card-head-inline">
          <div>
            <h2 class="card-title">目前允許清單（{{ allowlist.length }}）</h2>
            <p class="card-sub">
              修改備註名稱或新增／移除後即時寫入 Cloudflare KV，不用重新部署 Worker。
            </p>
          </div>
          <button class="btn-primary" :disabled="saving" @click="persistAllowlist(allowlist, '已儲存白名單備註！')">
            {{ saving ? '儲存中…' : '儲存名稱變更' }}
          </button>
        </div>

        <ul class="list">
          <li v-for="entry in allowlist" :key="entry.id" class="row">
            <div class="row-main allow-edit">
              <div class="allow-top">
                <span class="badge">{{ typeLabel(entry.type) }}</span>
                <input
                  v-model="entry.label"
                  class="input input-inline"
                  placeholder="備註名稱（如 AI 筆記、詩涵）"
                />
                <span v-if="ownerUserId && entry.id === ownerUserId" class="owner-tag">主人保護</span>
              </div>
              <code class="id-code">{{ entry.id }}</code>
            </div>
            <div class="row-actions">
              <button
                v-if="!ownerUserId || entry.id !== ownerUserId"
                class="btn-danger"
                :disabled="saving"
                @click="handleRemoveAllow(entry)"
              >
                移除
              </button>
            </div>
          </li>
        </ul>
      </div>

      <div class="card">
        <h2 class="card-title">＋ 手動新增白名單</h2>
        <div class="form-grid">
          <label class="field">
            <span class="lbl">LINE ID（U... 或 C...）</span>
            <input v-model="newAllowId" class="input" placeholder="貼上 /id 查到的 ID" />
          </label>
          <label class="field">
            <span class="lbl">備註名稱</span>
            <input v-model="newAllowLabel" class="input" placeholder="例如：詩涵、新群組" />
          </label>
        </div>
        <div class="card-foot">
          <button class="btn-primary" :disabled="saving" @click="handleAddAllowManual">
            加入白名單
          </button>
        </div>
      </div>

      <div class="card">
        <h2 class="card-title">最近互動過但未在白名單的對象（{{ unallowedKnownTargets.length }}）</h2>
        <p class="card-sub">
          只要有人密過小Len或把小Len拉進群組，系統會自動記下名稱與 ID，點一下即可放行！
        </p>

        <p v-if="!unallowedKnownTargets.length" class="empty">
          目前沒有待審核的新對象。
        </p>
        <ul v-else class="list">
          <li v-for="t in unallowedKnownTargets" :key="t.id" class="row">
            <div class="row-main">
              <div class="row-top">
                <span class="badge">{{ typeLabel(t.type) }}</span>
                <strong class="row-name">{{ t.label }}</strong>
                <span class="row-meta">{{ fmtRelativeTime(t.lastSeen) }}</span>
              </div>
              <code class="id-code">{{ t.id }}</code>
            </div>
            <div class="row-actions">
              <button class="btn-primary" :disabled="saving" @click="handleQuickAddKnown(t)">
                ＋ 加入白名單
              </button>
            </div>
          </li>
        </ul>
      </div>
    </section>

    <!-- ==================== TAB 3: 使用人數與活躍度統計 ==================== -->
    <section v-else class="stack">
      <div class="card">
        <h2 class="card-title">👥 本月活躍成員（{{ usage.topUsers.length }} 人）</h2>
        <p class="card-sub">
          僅統計實際呼叫小Len（AI 問答、投票、查健身、設排程等）的使用者，不含一般群組閒聊。
        </p>
        <p v-if="!usage.topUsers.length" class="empty">本月尚無互動統計資料（剛上線開始累計）。</p>
        <ul v-else class="list">
          <li v-for="(u, idx) in usage.topUsers" :key="u.id" class="row">
            <div class="row-main">
              <div class="row-top">
                <span class="badge">#{{ idx + 1 }}</span>
                <strong class="row-name">{{ u.label }}</strong>
                <span class="rule">{{ u.count }} 次互動</span>
              </div>
              <p class="row-meta">最後使用：{{ fmtRelativeTime(u.lastUsedAt) }} · {{ u.id.slice(0, 10) }}…</p>
            </div>
          </li>
        </ul>
      </div>

      <div class="card">
        <h2 class="card-title">💬 本月活躍聊天室／群組（{{ usage.topChats.length }} 個）</h2>
        <p v-if="!usage.topChats.length" class="empty">本月尚無聊天室互動統計資料。</p>
        <ul v-else class="list">
          <li v-for="(c, idx) in usage.topChats" :key="c.id" class="row">
            <div class="row-main">
              <div class="row-top">
                <span class="badge">#{{ idx + 1 }}</span>
                <strong class="row-name">{{ c.label }}</strong>
                <span class="rule">{{ c.count }} 次互動</span>
              </div>
              <p class="row-meta">最後互動：{{ fmtRelativeTime(c.lastUsedAt) }} · {{ c.id.slice(0, 10) }}…</p>
            </div>
          </li>
        </ul>
      </div>
    </section>
  </div>
</template>

<style scoped>
.lb {
  display: flex;
  flex-direction: column;
  gap: 16px;
  max-width: 980px;
  margin: 0 auto;
}
.lb-head {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 14px;
}
.kicker {
  margin: 0;
  font-size: 11px;
  letter-spacing: .24em;
  color: var(--tx-3);
}
.title {
  margin: 4px 0 0;
  font-size: 22px;
  font-weight: 600;
  color: var(--tx-1);
}
.head-actions { display: flex; align-items: center; gap: 10px; }

.metrics {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(210px, 1fr));
  gap: 10px;
}
.metric-card {
  background: var(--bg-tile);
  border: 1px solid var(--line-2);
  border-radius: var(--r-md);
  padding: 14px 16px;
  display: flex;
  flex-direction: column;
  gap: 6px;
}
.metric-card.warn { border-color: rgba(255, 77, 79, .45); }
.metric-card.paused { border-color: rgba(255, 255, 255, .22); }
.m-lbl { font-size: 11.5px; color: var(--tx-3); }
.m-val { font-size: 24px; font-weight: 700; color: var(--tx-1); line-height: 1.15; }
.m-val small { font-size: 12px; font-weight: 400; color: var(--tx-2); }
.m-val-sm { display: block; margin-top: 4px; font-size: 15px; font-weight: 600; color: var(--tx-1); }
.m-sub { font-size: 11.5px; color: var(--tx-3); }

.master-top {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 10px;
}
.switch {
  width: 46px;
  height: 26px;
  border-radius: 999px;
  background: var(--line-3);
  position: relative;
  transition: background .2s;
  flex-shrink: 0;
}
.switch.on { background: var(--success); }
.switch:disabled { opacity: .5; cursor: not-allowed; }
.knob {
  position: absolute;
  top: 3px;
  left: 3px;
  width: 20px;
  height: 20px;
  border-radius: 50%;
  background: #ffffff;
  transition: transform .2s;
}
.switch.on .knob { transform: translateX(20px); }

.quota-top {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 8px;
}
.quota-num { font-size: 14px; font-weight: 600; color: var(--tx-1); }
.quota-bar {
  height: 6px;
  background: var(--line-2);
  border-radius: 99px;
  overflow: hidden;
  margin: 4px 0 2px;
}
.quota-fill {
  height: 100%;
  background: var(--success);
  transition: width .2s;
}
.metric-card.warn .quota-fill { background: var(--danger); }

.banner-paused {
  padding: 12px 14px;
  border-radius: var(--r-sm);
  background: rgba(255, 255, 255, .05);
  border: 1px dashed var(--line-3);
  color: var(--tx-2);
  font-size: 13px;
}

.tabs { display: flex; gap: 8px; flex-wrap: wrap; }
.tab {
  padding: 9px 16px;
  background: var(--bg-tile);
  color: var(--tx-2);
  border: 1px solid var(--line-2);
  border-radius: var(--r-sm);
  font-size: 13px;
  font-weight: 500;
  transition: background .15s, color .15s;
}
.tab:hover { background: var(--hover-bg); color: var(--tx-1); }
.tab.active { background: var(--tx-1); color: #000; border-color: var(--tx-1); }

.toast {
  display: flex;
  justify-content: space-between;
  align-items: center;
  padding: 10px 14px;
  border-radius: var(--r-sm);
  font-size: 13px;
  cursor: pointer;
}
.toast.ok {
  background: rgba(0, 209, 138, .12);
  border: 1px solid rgba(0, 209, 138, .35);
  color: var(--success);
}
.toast.err {
  background: rgba(255, 77, 79, .12);
  border: 1px solid rgba(255, 77, 79, .35);
  color: var(--danger);
}

.stack { display: flex; flex-direction: column; gap: 14px; }
.card {
  background: var(--bg-tile);
  border: 1px solid var(--line-2);
  border-radius: var(--r-md);
  padding: 18px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}
.card-head-inline {
  display: flex;
  justify-content: space-between;
  align-items: flex-start;
  gap: 12px;
  flex-wrap: wrap;
}
.card-title { margin: 0; font-size: 15px; font-weight: 600; color: var(--tx-1); }
.card-sub { margin: 4px 0 0; font-size: 12.5px; color: var(--tx-3); }
.card-foot { display: flex; justify-content: flex-end; }

.form-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(220px, 1fr));
  gap: 12px;
}
.field { display: flex; flex-direction: column; gap: 6px; }
.field-wide { grid-column: 1 / -1; }
.lbl { font-size: 12px; color: var(--tx-2); }
.input {
  width: 100%;
  background: var(--bg-input);
  border: 1px solid var(--line-2);
  border-radius: var(--r-sm);
  padding: 8px 10px;
  color: var(--tx-1);
  outline: none;
}
.input:focus { border-color: var(--line-3); }
.input-inline { max-width: 260px; padding: 5px 9px; font-size: 13px; }

.pill-row { display: flex; gap: 6px; flex-wrap: wrap; }
.pill {
  padding: 6px 12px;
  border-radius: 999px;
  border: 1px solid var(--line-2);
  background: var(--bg-input);
  color: var(--tx-2);
  font-size: 12.5px;
}
.pill.active { background: var(--tx-1); color: #000; border-color: var(--tx-1); font-weight: 600; }

.btn-primary {
  padding: 8px 16px;
  border-radius: var(--r-sm);
  background: var(--tx-1);
  color: #000;
  font-weight: 600;
  font-size: 13px;
}
.btn-primary:disabled { opacity: .5; cursor: not-allowed; }
.btn-ghost {
  padding: 7px 12px;
  border-radius: var(--r-sm);
  border: 1px solid var(--line-2);
  background: var(--bg-elev);
  color: var(--tx-2);
  font-size: 12.5px;
}
.btn-ghost:hover { color: var(--tx-1); border-color: var(--line-3); }
.btn-danger {
  padding: 7px 12px;
  border-radius: var(--r-sm);
  border: 1px solid rgba(255, 77, 79, .35);
  background: rgba(255, 77, 79, .1);
  color: var(--danger);
  font-size: 12.5px;
}

.list { list-style: none; padding: 0; margin: 0; display: flex; flex-direction: column; gap: 10px; }
.row {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 12px;
  padding: 12px 14px;
  background: var(--bg-elev);
  border: 1px solid var(--line-2);
  border-radius: var(--r-sm);
  flex-wrap: wrap;
}
.row.off { opacity: .6; }
.row-main { flex: 1; min-width: 220px; display: flex; flex-direction: column; gap: 4px; }
.row-top, .allow-top { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.row-name { color: var(--tx-1); font-size: 14px; }
.row-msg { margin: 2px 0 0; color: var(--tx-1); font-size: 13.5px; white-space: pre-wrap; }
.row-meta { margin: 0; font-size: 11.5px; color: var(--tx-3); }
.row-actions { display: flex; gap: 8px; flex-shrink: 0; }

.dot { width: 8px; height: 8px; border-radius: 50%; display: inline-block; }
.dot.on { background: var(--success); }
.dot.paused { background: var(--tx-3); }
.badge {
  font-size: 11px;
  padding: 2px 7px;
  border-radius: 4px;
  background: var(--bg-input);
  border: 1px solid var(--line-2);
  color: var(--tx-2);
}
.rule {
  font-size: 12px;
  color: var(--success);
  font-family: 'JetBrains Mono', ui-monospace, monospace;
}
.owner-tag {
  font-size: 11px;
  padding: 2px 8px;
  border-radius: 4px;
  background: rgba(0, 209, 138, .12);
  color: var(--success);
}
.id-code {
  font-size: 11.5px;
  color: var(--tx-3);
  font-family: 'JetBrains Mono', ui-monospace, monospace;
  word-break: break-all;
}
.empty { margin: 8px 0 0; font-size: 13px; color: var(--tx-3); }
</style>
