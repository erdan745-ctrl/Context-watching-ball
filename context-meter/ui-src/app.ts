import {
  App,
  applyDocumentTheme,
  applyHostStyleVariables,
} from '@modelcontextprotocol/ext-apps';

interface SeriesPoint {
  step: number;
  used: number;
  input: number;
  cacheRead: number;
  output: number;
  cachePct: number;
  compactedBefore: boolean;
  estimated?: boolean;
  createdAt: string;
}

interface ConversationSummary {
  conversationId: string;
  shortId: string;
  title: string;
  isSideQuestion: boolean;
  usedTokens: number;
  windowTokens: number;
  peakBudgetTokens: number;
  level: 'idle' | 'peak' | 'warm' | 'compact' | 'reset';
  levelLabel?: string;
  isEstimatedPostCompact?: boolean;
  updatedAtMs: number;
  model: string;
}

interface ActiveConversation extends ConversationSummary {
  turnsCount: number;
  modelCallsCount: number;
  compactionCount: number;
  deltaTokens: number;
  inputTokens: number;
  cacheReadTokens: number;
  outputTokens: number;
  promptTokens: number;
  cacheHitPct: number;
  windowRatio: number;
  budgetRatio: number;
  profileBucket: '1m' | '200k' | 'other';
  levelLabel: string;
  recommendation: string;
  isEstimatedPostCompact?: boolean;
  preCompactTokens?: number;
  series: SeriesPoint[];
}

interface TelemetryPayload {
  serverTimeMs: number;
  autoFollow: boolean;
  active: ActiveConversation | null;
  conversations: ConversationSummary[];
  thresholds: {
    warm_budget_ratio: number;
    compact_budget_ratio: number;
    reset_budget_ratio: number;
    warm_window_ratio: number;
    compact_window_ratio: number;
    reset_window_ratio: number;
  };
}

const APP_VERSION = '2.2';
const POLL_INTERVAL_MS = 2500;

const app = new App({ name: 'Context Meter', version: '2.2.0' }, {});

let latestData: TelemetryPayload | null = null;
let autoFollow = true;
let pinnedConvId: string | null = null;
let switchingConvId: string | null = null;
let inFlightCount = 0;
let requestSeq = 0;
let pollTimer: number | null = null;
let pickerOpen = false;
let copiedCompact = false;
let copiedTimer: number | null = null;
let settingsOpen = false;
let lastError = '';

const root = document.getElementById('app')!;

function fmtTokens(n: number): string {
  if (!Number.isFinite(n)) return '0';
  const abs = Math.abs(n);
  const sign = n < 0 ? '-' : '';
  if (abs >= 1_000_000) {
    const v = abs / 1_000_000;
    return `${sign}${v < 10 ? v.toFixed(2).replace(/\.?0+$/, '') : v.toFixed(0)}M`;
  }
  if (abs >= 1_000) {
    const v = abs / 1_000;
    return `${sign}${v < 100 ? v.toFixed(1) : v.toFixed(0)}k`;
  }
  return `${sign}${Math.round(abs)}`;
}

function fmtAgo(tsMs: number, nowMs: number): string {
  const diffSec = Math.max(0, Math.floor((nowMs - tsMs) / 1000));
  if (diffSec < 8) return '刚刚';
  if (diffSec < 60) return `${diffSec}s 前`;
  const m = Math.floor(diffSec / 60);
  if (m < 60) return `${m}m 前`;
  const h = Math.floor(m / 60);
  if (h < 24) return `${h}h 前`;
  return `${Math.floor(h / 24)}d 前`;
}

function escapeHtml(s: string): string {
  return String(s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function levelColorVar(level: string): string {
  switch (level) {
    case 'reset':
      return 'var(--cm-danger)';
    case 'compact':
      return 'var(--cm-orange)';
    case 'warm':
      return 'var(--cm-warn)';
    case 'peak':
      return 'var(--cm-success)';
    default:
      return 'var(--cm-muted)';
  }
}

function levelDot(level: string): string {
  switch (level) {
    case 'reset':
      return '🔴';
    case 'compact':
      return '🟠';
    case 'warm':
      return '🟡';
    case 'peak':
      return '🟢';
    default:
      return '⚪';
  }
}

function buildSparklineSvg(active: ActiveConversation, compactRatio: number): string {
  const series = active.series || [];
  if (series.length < 2) {
    return `<div class="spark-empty">继续对话后将自动绘制 Token 增长曲线</div>`;
  }

  const W = 320;
  const H = 76;
  const padL = 6;
  const padR = 6;
  const padT = 10;
  const padB = 14;
  const plotW = W - padL - padR;
  const plotH = H - padT - padB;

  const compactLineVal = active.peakBudgetTokens * compactRatio;
  const maxSeries = Math.max(...series.map((p) => p.used));
  const yMax = Math.max(active.peakBudgetTokens * 1.05, maxSeries * 1.12, 10_000);

  const xAt = (i: number) => padL + (i / (series.length - 1)) * plotW;
  const yAt = (v: number) => padT + plotH - Math.min(1, Math.max(0, v / yMax)) * plotH;

  const pts = series.map((p, i) => `${xAt(i).toFixed(1)},${yAt(p.used).toFixed(1)}`);
  const linePath = `M ${pts.join(' L ')}`;
  const areaPath = `${linePath} L ${xAt(series.length - 1).toFixed(1)},${(padT + plotH).toFixed(1)} L ${padL},${(padT + plotH).toFixed(1)} Z`;

  const compactY = yAt(compactLineVal);
  const peakY = yAt(active.peakBudgetTokens);
  const strokeColor = levelColorVar(active.level);

  const compactionMarkers = series
    .map((p, i) => {
      if (!p.compactedBefore) return '';
      const x = xAt(i).toFixed(1);
      return `<line x1="${x}" y1="${padT}" x2="${x}" y2="${padT + plotH}" stroke="var(--cm-info)" stroke-width="1.2" stroke-dasharray="2 2" opacity="0.85" />`;
    })
    .join('');

  const lastPt = series[series.length - 1];
  const lastX = xAt(series.length - 1).toFixed(1);
  const lastY = yAt(lastPt.used).toFixed(1);

  return `
    <svg class="spark-svg" viewBox="0 0 ${W} ${H}" preserveAspectRatio="none" aria-label="Token growth trend">
      <defs>
        <linearGradient id="cmAreaGrad" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="${strokeColor}" stop-opacity="0.24" />
          <stop offset="100%" stop-color="${strokeColor}" stop-opacity="0.01" />
        </linearGradient>
      </defs>
      <line x1="${padL}" y1="${compactY.toFixed(1)}" x2="${W - padR}" y2="${compactY.toFixed(1)}" stroke="var(--cm-orange)" stroke-width="1" stroke-dasharray="3 3" opacity="0.55" />
      <line x1="${padL}" y1="${peakY.toFixed(1)}" x2="${W - padR}" y2="${peakY.toFixed(1)}" stroke="var(--cm-danger)" stroke-width="1" stroke-dasharray="2 3" opacity="0.45" />
      ${compactionMarkers}
      <path d="${areaPath}" fill="url(#cmAreaGrad)" />
      <path d="${linePath}" fill="none" stroke="${strokeColor}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" />
      <circle cx="${lastX}" cy="${lastY}" r="3.2" fill="${strokeColor}" />
      <text x="${W - padR - 2}" y="${Math.max(10, compactY - 3).toFixed(1)}" text-anchor="end" class="spark-label" fill="var(--cm-orange)">压缩线 ${fmtTokens(compactLineVal)}</text>
      <text x="${padL + 2}" y="${H - 2}" class="spark-label" fill="var(--cm-muted)">最近 ${series.length} 个节点</text>
      <text x="${W - padR - 2}" y="${H - 2}" text-anchor="end" class="spark-label" fill="var(--cm-muted)">峰值 ${fmtTokens(maxSeries)}</text>
    </svg>
  `;
}

function renderPickerMarkup(
  conversations: ConversationSummary[],
  active: ActiveConversation,
  serverTimeMs: number,
): string {
  const displayConv =
    (switchingConvId && conversations.find((c) => c.conversationId === switchingConvId)) || active;
  const heroPrefix = displayConv.isEstimatedPostCompact ? '~' : '';
  const activeTag = displayConv.isSideQuestion ? '[btw] ' : '';

  const rows = conversations
    .map((c) => {
      const isSelected = (switchingConvId || active.conversationId) === c.conversationId;
      const prefix = c.isEstimatedPostCompact ? '~' : '';
      const badge = c.isSideQuestion ? `<span class="tag-btw">btw</span>` : '';
      const compactTag = c.isEstimatedPostCompact ? `<span class="tag-compact">已压缩</span>` : '';
      return `
        <button type="button" class="picker-item ${isSelected ? 'is-active' : ''}" data-action="pick-conv" data-conv-id="${escapeHtml(c.conversationId)}">
          <span class="picker-dot">${levelDot(c.level)}</span>
          <span class="picker-tok mono">${prefix}${fmtTokens(c.usedTokens)}</span>
          <span class="picker-title">${badge}${compactTag}${escapeHtml(c.title)}</span>
          <span class="picker-meta mono">${fmtAgo(c.updatedAtMs, serverTimeMs)}</span>
        </button>
      `;
    })
    .join('');

  return `
    <div class="picker-wrap">
      <button type="button" class="picker-trigger ${pickerOpen ? 'open' : ''}" data-action="toggle-picker" aria-expanded="${pickerOpen ? 'true' : 'false'}">
        <span class="picker-dot">${levelDot(displayConv.level)}</span>
        <span class="picker-tok mono">${heroPrefix}${fmtTokens(displayConv.usedTokens)}</span>
        <span class="picker-trigger-title">${escapeHtml(activeTag + displayConv.title)}</span>
        <span class="picker-caret">${pickerOpen ? '收起 ▴' : '切换 ▾'}</span>
      </button>
      ${
        pickerOpen
          ? `
        <div class="picker-panel" role="listbox" aria-label="选择会话">
          <div class="picker-panel-head">
            <button type="button" class="picker-item picker-auto ${autoFollow ? 'is-active' : ''}" data-action="pick-auto">
              <span class="picker-dot">↻</span>
              <span class="picker-title">自动追踪最新活跃会话</span>
              <span class="picker-meta">${autoFollow ? '当前模式' : '启用'}</span>
            </button>
          </div>
          <div class="picker-divider"></div>
          <div class="picker-scroll">${rows || '<div class="picker-empty">暂无可选会话</div>'}</div>
        </div>
      `
          : ''
      }
    </div>
  `;
}

function renderBodyMarkup(data: TelemetryPayload): string {
  const { active, serverTimeMs, thresholds } = data;
  if (!active) {
    return `<div class="card empty-state">未在本地找到活跃的对话日志，发送一条消息后自动开始监控。</div>`;
  }

  const compactRatio = thresholds?.compact_budget_ratio ?? 0.8;
  const accent = levelColorVar(active.level);
  const budgetPct = Math.min(100, Math.max(0, active.budgetRatio * 100));
  const rawBudgetPct = active.budgetRatio * 100;
  const winPct = Math.min(100, Math.max(0, active.windowRatio * 100));
  const heroPrefix = active.isEstimatedPostCompact ? '~' : '';

  const deltaStr =
    active.deltaTokens === 0
      ? ''
      : active.deltaTokens > 0
        ? `<span class="delta delta-up">+${fmtTokens(active.deltaTokens)}</span>`
        : `<span class="delta delta-down">${fmtTokens(active.deltaTokens)}</span>`;

  const cacheWarn =
    !active.isEstimatedPostCompact && active.promptTokens > 8000 && active.cacheHitPct < 60;
  const compactBtnClass =
    active.level === 'reset' || active.level === 'compact' ? 'btn-primary' : 'btn-subtle';
  const compactBtnLabel = copiedCompact
    ? '✓ 已复制 /compact，粘贴到下方输入框回车即可'
    : '复制 /compact 命令（在输入框发送生效）';

  const currentBudgetK = Math.round(active.peakBudgetTokens / 1000);
  const profileLabel = active.profileBucket === '200k' ? '200K 窗口模型' : '1M 窗口模型';

  return `
    ${lastError ? `<div class="err-banner">${escapeHtml(lastError)}</div>` : ''}

    <section class="card hero-card" style="--accent: ${accent}">
      <div class="hero-top">
        <div class="hero-num-wrap">
          <span class="hero-num">${heroPrefix}${fmtTokens(active.usedTokens)}</span>
          <span class="hero-denom">/ ${fmtTokens(active.peakBudgetTokens)} 性能上限</span>
          ${deltaStr}
        </div>
        <span class="status-badge" style="color: ${accent}; border-color: ${accent}">
          ${escapeHtml(active.levelLabel)}
        </span>
      </div>

      <div class="gauge-block">
        <div class="gauge-header">
          <span>性能水位（防降智标尺）</span>
          <span class="mono">${heroPrefix}${rawBudgetPct.toFixed(0)}%</span>
        </div>
        <div class="progress-track">
          <div class="progress-fill" style="width: ${budgetPct.toFixed(1)}%; background: ${accent}"></div>
          <div class="tick" style="left: 50%" title="注意线 (50%)"></div>
          <div class="tick tick-warn" style="left: 80%" title="最佳 /compact 压缩点 (80%)"></div>
        </div>
      </div>

      <div class="gauge-block gauge-sub">
        <div class="gauge-header">
          <span>硬窗口占比（${fmtTokens(active.windowTokens)} 上限）</span>
          <span class="mono">${heroPrefix}${(active.windowRatio * 100).toFixed(1)}%</span>
        </div>
        <div class="progress-track track-thin">
          <div class="progress-fill" style="width: ${winPct.toFixed(1)}%; background: var(--cm-info)"></div>
        </div>
      </div>

      <div class="rec-box">
        <p class="rec-text">${escapeHtml(active.recommendation)}</p>
        <button type="button" class="compact-btn ${compactBtnClass}" data-action="copy-compact">${compactBtnLabel}</button>
      </div>
    </section>

    <section class="metrics-grid">
      <div class="metric-card">
        <div class="metric-label">KV Cache 命中</div>
        <div class="metric-val mono ${cacheWarn ? 'text-warn' : ''}">${active.isEstimatedPostCompact ? '重建中' : `${active.cacheHitPct.toFixed(0)}%`}</div>
        <div class="metric-sub mono">${active.isEstimatedPostCompact ? '下轮首查重建' : `命中 ${fmtTokens(active.cacheReadTokens)}`}</div>
      </div>
      <div class="metric-card">
        <div class="metric-label">本步新输入 / 输出</div>
        <div class="metric-val mono">${fmtTokens(active.inputTokens)} <span class="slash">/</span> ${fmtTokens(active.outputTokens)}</div>
        <div class="metric-sub">总提示 ${heroPrefix}${fmtTokens(active.promptTokens)}</div>
      </div>
      <div class="metric-card">
        <div class="metric-label">对话轮次 / 压缩</div>
        <div class="metric-val mono">${active.turnsCount} <span class="slash">/</span> ${active.compactionCount}</div>
        <div class="metric-sub">${active.modelCallsCount} 次模型调用</div>
      </div>
    </section>

    <section class="card spark-card">
      <div class="section-head">
        <span>上下文增长轨迹</span>
        <span class="mono muted">${escapeHtml(active.shortId)}${active.isSideQuestion ? ' · btw' : ''}</span>
      </div>
      ${buildSparklineSvg(active, compactRatio)}
    </section>

    ${
      settingsOpen
        ? `
      <section class="card settings-card">
        <div class="section-head">
          <span>调整性能上限（${profileLabel}）</span>
          <span class="mono">${currentBudgetK}k</span>
        </div>
        <div class="preset-row">
          ${
            active.profileBucket === '200k'
              ? [80, 100, 120, 150]
                  .map(
                    (k) =>
                      `<button type="button" class="preset-btn ${currentBudgetK === k ? 'active' : ''}" data-action="set-budget" data-budget="${k * 1000}" data-profile="200k">${k}k</button>`,
                  )
                  .join('')
              : [150, 180, 200, 250, 300]
                  .map(
                    (k) =>
                      `<button type="button" class="preset-btn ${currentBudgetK === k ? 'active' : ''}" data-action="set-budget" data-budget="${k * 1000}" data-profile="1m">${k}k</button>`,
                  )
                  .join('')
          }
        </div>
        <div class="settings-hint">80% 触发橙色 /compact 建议，115% 触发红色换新窗建议。修改即时写入 settings.json。</div>
      </section>
    `
        : ''
    }

    <footer class="footer">
      <span class="model-chip" title="${escapeHtml(active.model)}">${escapeHtml(active.model)}</span>
      <span class="muted">${fmtAgo(active.updatedAtMs, serverTimeMs)} · ${pickerOpen ? '选单已锁定' : '2.5s 刷新'}</span>
    </footer>
  `;
}

function renderTopbarMarkup(accent: string): string {
  return `
    <header class="topbar">
      <div class="brand">
        <span class="pulse-dot" style="background: ${accent}"></span>
        <span class="brand-title">Context Meter</span>
        <span class="pill-zero" title="App-only 轮询，不向模型注入任何 Token">v${APP_VERSION} · 0 Tok</span>
      </div>
      <div class="topbar-actions">
        <button type="button" class="mode-btn ${autoFollow ? 'active' : ''}" data-action="toggle-follow" title="${autoFollow ? '正在自动追踪最新活跃会话' : '已锁定当前会话，点击恢复自动追踪'}">
          ${autoFollow ? '自动追踪' : '已锁定'}
        </button>
        <button type="button" class="icon-btn" data-action="toggle-settings" title="调整性能上限阈值">⚙</button>
        <button type="button" class="icon-btn" data-action="refresh" title="立即刷新">↻</button>
      </div>
    </header>
  `;
}

function ensureShell(): {
  topbarSlot: HTMLElement;
  pickerSlot: HTMLElement;
  bodySlot: HTMLElement;
} {
  let topbarSlot = document.getElementById('slot-topbar');
  let pickerSlot = document.getElementById('slot-picker');
  let bodySlot = document.getElementById('slot-body');
  if (!topbarSlot || !pickerSlot || !bodySlot) {
    root.innerHTML = `
      <div class="shell">
        <div id="slot-topbar"></div>
        <div id="slot-picker"></div>
        <div id="slot-body" class="body-stack"></div>
      </div>
    `;
    topbarSlot = document.getElementById('slot-topbar')!;
    pickerSlot = document.getElementById('slot-picker')!;
    bodySlot = document.getElementById('slot-body')!;
  }
  return { topbarSlot, pickerSlot, bodySlot };
}

function render(options: { updatePicker?: boolean } = {}): void {
  const { updatePicker = true } = options;
  const { topbarSlot, pickerSlot, bodySlot } = ensureShell();

  if (!latestData) {
    topbarSlot.innerHTML = '';
    pickerSlot.innerHTML = '';
    bodySlot.innerHTML = `
      <div class="loading-card">
        <div class="spinner"></div>
        <div class="loading-text">正在连接会话遥测…</div>
      </div>
    `;
    return;
  }

  const { active, conversations, serverTimeMs } = latestData;
  const accent = active ? levelColorVar(active.level) : 'var(--cm-muted)';

  topbarSlot.innerHTML = renderTopbarMarkup(accent);

  // Never replace the picker slot during background telemetry ticks while the user has it open.
  if (updatePicker) {
    pickerSlot.innerHTML = active
      ? renderPickerMarkup(conversations, active, serverTimeMs)
      : '';
  }

  bodySlot.innerHTML = renderBodyMarkup(latestData);
}

// Single delegated click listener on root: survives partial DOM updates without re-binding.
root.addEventListener('click', (ev) => {
  const target = (ev.target as HTMLElement | null)?.closest<HTMLElement>('[data-action]');
  if (!target) return;
  const action = target.dataset.action;

  if (action === 'toggle-picker') {
    pickerOpen = !pickerOpen;
    render({ updatePicker: true });
    return;
  }

  if (action === 'pick-auto') {
    autoFollow = true;
    pinnedConvId = null;
    switchingConvId = null;
    pickerOpen = false;
    render({ updatePicker: true });
    void fetchTelemetry(true);
    return;
  }

  if (action === 'pick-conv') {
    const cid = target.dataset.convId;
    if (!cid) return;
    autoFollow = false;
    pinnedConvId = cid;
    switchingConvId = cid;
    pickerOpen = false;
    render({ updatePicker: true });
    void fetchTelemetry(true);
    return;
  }

  if (action === 'toggle-follow') {
    autoFollow = !autoFollow;
    pickerOpen = false;
    if (autoFollow) {
      pinnedConvId = null;
      switchingConvId = null;
    } else if (latestData?.active) {
      pinnedConvId = latestData.active.conversationId;
    }
    render({ updatePicker: true });
    void fetchTelemetry(true);
    return;
  }

  if (action === 'toggle-settings') {
    settingsOpen = !settingsOpen;
    render({ updatePicker: false });
    return;
  }

  if (action === 'refresh') {
    pickerOpen = false;
    void fetchTelemetry(true);
    return;
  }

  if (action === 'copy-compact') {
    void handleCopyCompact();
    return;
  }

  if (action === 'set-budget') {
    const budget = Number(target.dataset.budget || '200000');
    const profile = target.dataset.profile || '1m';
    void handleSetBudget(profile, budget);
  }
});

document.addEventListener('keydown', (ev) => {
  if (ev.key === 'Escape' && pickerOpen) {
    pickerOpen = false;
    render({ updatePicker: true });
  }
});

async function handleCopyCompact(): Promise<void> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText('/compact');
    } else {
      const ta = document.createElement('textarea');
      ta.value = '/compact';
      document.body.appendChild(ta);
      ta.select();
      document.execCommand('copy');
      document.body.removeChild(ta);
    }
    copiedCompact = true;
    render({ updatePicker: false });
    if (copiedTimer) window.clearTimeout(copiedTimer);
    copiedTimer = window.setTimeout(() => {
      copiedCompact = false;
      render({ updatePicker: false });
    }, 3000);
  } catch {
    lastError = '请直接在底部聊天输入框手动输入 /compact 并回车';
    render({ updatePicker: false });
  }
}

async function handleSetBudget(profile: string, budget: number): Promise<void> {
  const seq = ++requestSeq;
  try {
    const res = await app.callServerTool({
      name: 'update_peak_budget',
      arguments: {
        profile,
        peakBudgetTokens: budget,
        conversationId: autoFollow ? undefined : pinnedConvId || undefined,
        autoFollow,
      },
    });
    if (seq !== requestSeq) return;
    const sc = (res as { structuredContent?: TelemetryPayload })?.structuredContent;
    if (sc) {
      latestData = sc;
      lastError = '';
      render({ updatePicker: !pickerOpen });
    }
  } catch (err) {
    if (seq !== requestSeq) return;
    lastError = `保存配置失败: ${String(err)}`;
    render({ updatePicker: false });
  }
}

async function fetchTelemetry(force = false): Promise<void> {
  if (!force && (inFlightCount > 0 || pickerOpen)) return;

  const seq = ++requestSeq;
  inFlightCount += 1;
  try {
    const res = await app.callServerTool({
      name: 'get_context_telemetry',
      arguments: {
        conversationId: autoFollow ? undefined : pinnedConvId || undefined,
        autoFollow,
      },
    });
    if (seq !== requestSeq) return;
    const sc = (res as { structuredContent?: TelemetryPayload })?.structuredContent;
    if (sc) {
      latestData = sc;
      switchingConvId = null;
      lastError = '';
      render({ updatePicker: !pickerOpen });
    }
  } catch (err) {
    if (seq !== requestSeq) return;
    switchingConvId = null;
    lastError = `刷新失败: ${String(err)}`;
    render({ updatePicker: false });
  } finally {
    inFlightCount = Math.max(0, inFlightCount - 1);
  }
}

function startPolling(): void {
  if (pollTimer !== null) return;
  pollTimer = window.setInterval(() => {
    if (!document.hidden && !pickerOpen) {
      void fetchTelemetry(false);
    }
  }, POLL_INTERVAL_MS);
}

function applyThemeFromContext(): void {
  const ctx = app.getHostContext();
  if (ctx?.theme) {
    applyDocumentTheme(ctx.theme);
    document.documentElement.dataset.theme = ctx.theme;
  }
  if (ctx?.styles?.variables) {
    applyHostStyleVariables(ctx.styles.variables);
  }
}

app.ontoolinput = () => {
  if (!latestData) render({ updatePicker: true });
};

app.ontoolresult = (result) => {
  const sc = (result as { structuredContent?: TelemetryPayload })?.structuredContent;
  if (sc && autoFollow) {
    latestData = sc;
    lastError = '';
    render({ updatePicker: !pickerOpen });
  }
};

app.onhostcontextchanged = (ctx) => {
  if (ctx.theme) {
    applyDocumentTheme(ctx.theme);
    document.documentElement.dataset.theme = ctx.theme;
  }
  if (ctx.styles?.variables) {
    applyHostStyleVariables(ctx.styles.variables);
  }
};

document.addEventListener('visibilitychange', () => {
  if (!document.hidden && !pickerOpen) {
    void fetchTelemetry(false);
  }
});

async function boot(): Promise<void> {
  render({ updatePicker: true });
  await app.connect();
  applyThemeFromContext();
  await fetchTelemetry(true);
  startPolling();
}

void boot();
