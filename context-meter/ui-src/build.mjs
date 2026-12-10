import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const BUILD_DIR = dirname(fileURLToPath(import.meta.url));
const OUT_HTML = resolve(BUILD_DIR, '../ui/app.html');

const jsBundle = execFileSync(
  resolve(BUILD_DIR, 'node_modules/.bin/esbuild'),
  [
    resolve(BUILD_DIR, 'app.ts'),
    '--bundle',
    '--format=esm',
    '--target=es2022',
    '--minify',
  ],
  { encoding: 'utf-8', maxBuffer: 10 * 1024 * 1024 },
);

// Prevent accidental closing script tags inside inline bundle
const safeJs = jsBundle.replace(/<\/script/gi, '<\\/script');

const css = `
:root {
  color-scheme: light dark;
  --cm-bg: var(--color-background-primary, #ffffff);
  --cm-surface: var(--color-background-secondary, #f6f7f9);
  --cm-surface-2: var(--color-background-tertiary, #eceff3);
  --cm-text: var(--color-text-primary, #17191c);
  --cm-text-2: var(--color-text-secondary, #525965);
  --cm-muted: var(--color-text-tertiary, #7b8494);
  --cm-border: var(--color-border-primary, rgba(128, 138, 155, 0.22));
  --cm-success: #16a34a;
  --cm-warn: #d97706;
  --cm-orange: #ea580c;
  --cm-danger: #dc2626;
  --cm-info: #2563eb;
  --cm-font: var(--font-sans, -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", system-ui, sans-serif);
  --cm-mono: ui-monospace, "SF Mono", Menlo, Monaco, Consolas, monospace;
}

@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    --cm-bg: var(--color-background-primary, #14161a);
    --cm-surface: var(--color-background-secondary, #1c1f26);
    --cm-surface-2: var(--color-background-tertiary, #252933);
    --cm-text: var(--color-text-primary, #eef1f6);
    --cm-text-2: var(--color-text-secondary, #adb5c4);
    --cm-muted: var(--color-text-tertiary, #7f8899);
    --cm-border: var(--color-border-primary, rgba(255, 255, 255, 0.1));
    --cm-success: #22c55e;
    --cm-warn: #f59e0b;
    --cm-orange: #f97316;
    --cm-danger: #ef4444;
    --cm-info: #60a5fa;
  }
}

[data-theme="dark"] {
  --cm-bg: var(--color-background-primary, #14161a);
  --cm-surface: var(--color-background-secondary, #1c1f26);
  --cm-surface-2: var(--color-background-tertiary, #252933);
  --cm-text: var(--color-text-primary, #eef1f6);
  --cm-text-2: var(--color-text-secondary, #adb5c4);
  --cm-muted: var(--color-text-tertiary, #7f8899);
  --cm-border: var(--color-border-primary, rgba(255, 255, 255, 0.1));
  --cm-success: #22c55e;
  --cm-warn: #f59e0b;
  --cm-orange: #f97316;
  --cm-danger: #ef4444;
  --cm-info: #60a5fa;
}

* { box-sizing: border-box; }
html, body {
  margin: 0;
  padding: 0;
  background: var(--cm-bg);
  color: var(--cm-text);
  font-family: var(--cm-font);
  font-size: 13px;
  line-height: 1.45;
  -webkit-font-smoothing: antialiased;
}

.shell {
  padding: 12px 14px 16px;
  display: flex;
  flex-direction: column;
  gap: 10px;
  max-width: 680px;
  margin: 0 auto;
}

.body-stack {
  display: flex;
  flex-direction: column;
  gap: 10px;
}

.mono {
  font-family: var(--cm-mono);
  font-variant-numeric: tabular-nums;
}

.muted { color: var(--cm-muted); }
.text-warn { color: var(--cm-warn); }

.topbar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
}

.brand {
  display: flex;
  align-items: center;
  gap: 7px;
  min-width: 0;
}

.pulse-dot {
  width: 8px;
  height: 8px;
  border-radius: 999px;
  flex-shrink: 0;
  box-shadow: 0 0 0 3px color-mix(in srgb, currentColor 18%, transparent);
}

.brand-title {
  font-weight: 650;
  font-size: 13.5px;
  letter-spacing: -0.01em;
}

.pill-zero {
  font-size: 10px;
  font-family: var(--cm-mono);
  padding: 1px 6px;
  border-radius: 999px;
  background: var(--cm-surface-2);
  color: var(--cm-text-2);
  border: 1px solid var(--cm-border);
}

.topbar-actions {
  display: flex;
  align-items: center;
  gap: 5px;
}

.mode-btn, .icon-btn {
  appearance: none;
  border: 1px solid var(--cm-border);
  background: var(--cm-surface);
  color: var(--cm-text-2);
  border-radius: 6px;
  cursor: pointer;
  font-family: inherit;
  font-size: 11.5px;
  padding: 3px 8px;
  line-height: 1.4;
  transition: background 0.12s ease, border-color 0.12s ease, color 0.12s ease;
}

.icon-btn {
  padding: 3px 7px;
  font-size: 13px;
}

.mode-btn:hover, .icon-btn:hover {
  background: var(--cm-surface-2);
  color: var(--cm-text);
}

.mode-btn.active {
  border-color: color-mix(in srgb, var(--cm-info) 55%, transparent);
  color: var(--cm-info);
  background: color-mix(in srgb, var(--cm-info) 10%, transparent);
}

.picker-wrap {
  display: flex;
  flex-direction: column;
  gap: 6px;
}

.picker-trigger {
  appearance: none;
  width: 100%;
  display: flex;
  align-items: center;
  gap: 6px;
  background: var(--cm-surface);
  color: var(--cm-text);
  border: 1px solid var(--cm-border);
  border-radius: 8px;
  padding: 7px 10px;
  font-size: 12px;
  font-family: var(--cm-font);
  cursor: pointer;
  text-align: left;
  transition: border-color 0.12s ease, background 0.12s ease;
}

.picker-trigger:hover, .picker-trigger.open {
  border-color: var(--cm-info);
  background: var(--cm-surface-2);
}

.picker-trigger-title {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.picker-caret {
  color: var(--cm-muted);
  font-size: 11px;
  flex-shrink: 0;
}

.picker-panel {
  background: var(--cm-surface);
  border: 1px solid color-mix(in srgb, var(--cm-info) 40%, var(--cm-border));
  border-radius: 9px;
  padding: 5px;
  display: flex;
  flex-direction: column;
  gap: 3px;
}

.picker-scroll {
  max-height: 220px;
  overflow-y: auto;
  display: flex;
  flex-direction: column;
  gap: 2px;
}

.picker-divider {
  height: 1px;
  background: var(--cm-border);
  margin: 2px 4px;
}

.picker-item {
  appearance: none;
  width: 100%;
  border: 1px solid transparent;
  background: transparent;
  color: var(--cm-text);
  border-radius: 6px;
  padding: 6px 8px;
  display: flex;
  align-items: center;
  gap: 6px;
  cursor: pointer;
  font-family: var(--cm-font);
  font-size: 12px;
  text-align: left;
}

.picker-item:hover {
  background: var(--cm-surface-2);
}

.picker-item.is-active {
  background: color-mix(in srgb, var(--cm-info) 12%, transparent);
  border-color: color-mix(in srgb, var(--cm-info) 38%, transparent);
}

.picker-dot {
  flex-shrink: 0;
  font-size: 11px;
  width: 14px;
  text-align: center;
}

.picker-tok {
  flex-shrink: 0;
  font-size: 11px;
  color: var(--cm-text-2);
  background: var(--cm-surface-2);
  padding: 1px 5px;
  border-radius: 4px;
  min-width: 44px;
  text-align: center;
}

.picker-title {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.picker-meta {
  flex-shrink: 0;
  font-size: 10.5px;
  color: var(--cm-muted);
}

.picker-empty {
  padding: 10px;
  text-align: center;
  color: var(--cm-muted);
  font-size: 11.5px;
}

.tag-btw, .tag-compact {
  display: inline-block;
  font-family: var(--cm-mono);
  font-size: 9.5px;
  padding: 0 4px;
  border-radius: 3px;
  margin-right: 4px;
  vertical-align: 1px;
}

.tag-btw {
  background: var(--cm-surface-2);
  color: var(--cm-muted);
}

.tag-compact {
  background: color-mix(in srgb, var(--cm-success) 16%, transparent);
  color: var(--cm-success);
}

.err-banner {
  font-size: 11.5px;
  padding: 6px 10px;
  border-radius: 7px;
  background: color-mix(in srgb, var(--cm-danger) 12%, transparent);
  color: var(--cm-danger);
  border: 1px solid color-mix(in srgb, var(--cm-danger) 30%, transparent);
}

.card {
  background: var(--cm-surface);
  border: 1px solid var(--cm-border);
  border-radius: 10px;
  padding: 12px;
}

.hero-card {
  display: flex;
  flex-direction: column;
  gap: 10px;
}

.hero-top {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
}

.hero-num-wrap {
  display: flex;
  align-items: baseline;
  gap: 6px;
  flex-wrap: wrap;
}

.hero-num {
  font-family: var(--cm-mono);
  font-variant-numeric: tabular-nums;
  font-size: 26px;
  font-weight: 700;
  letter-spacing: -0.03em;
  line-height: 1.05;
}

.hero-denom {
  font-size: 12px;
  color: var(--cm-text-2);
}

.delta {
  font-family: var(--cm-mono);
  font-size: 11px;
  padding: 1px 5px;
  border-radius: 4px;
}

.delta-up {
  background: color-mix(in srgb, var(--cm-warn) 14%, transparent);
  color: var(--cm-warn);
}

.delta-down {
  background: color-mix(in srgb, var(--cm-success) 16%, transparent);
  color: var(--cm-success);
}

.status-badge {
  font-size: 11px;
  font-weight: 600;
  padding: 2px 8px;
  border-radius: 999px;
  border: 1px solid currentColor;
  background: color-mix(in srgb, currentColor 10%, transparent);
  white-space: nowrap;
}

.gauge-block {
  display: flex;
  flex-direction: column;
  gap: 5px;
}

.gauge-header {
  display: flex;
  justify-content: space-between;
  font-size: 11.5px;
  color: var(--cm-text-2);
}

.progress-track {
  position: relative;
  height: 10px;
  border-radius: 999px;
  background: var(--cm-surface-2);
  overflow: hidden;
}

.progress-track.track-thin {
  height: 5px;
}

.progress-fill {
  height: 100%;
  border-radius: 999px;
  transition: width 0.35s ease, background-color 0.25s ease;
}

.tick {
  position: absolute;
  top: 0;
  bottom: 0;
  width: 1.5px;
  background: color-mix(in srgb, var(--cm-text) 28%, transparent);
  pointer-events: none;
}

.tick-warn {
  background: color-mix(in srgb, var(--cm-orange) 80%, transparent);
}

.rec-box {
  display: flex;
  flex-direction: column;
  gap: 8px;
  padding-top: 8px;
  border-top: 1px solid var(--cm-border);
}

.rec-text {
  margin: 0;
  font-size: 12px;
  color: var(--cm-text-2);
}

.compact-btn {
  appearance: none;
  border-radius: 7px;
  padding: 7px 12px;
  font-size: 12px;
  font-weight: 600;
  font-family: inherit;
  cursor: pointer;
  width: 100%;
  transition: opacity 0.15s ease, background 0.15s ease;
}

.compact-btn.btn-primary {
  background: var(--cm-orange);
  color: #ffffff;
  border: 1px solid transparent;
}

.compact-btn.btn-primary:hover { opacity: 0.92; }

.compact-btn.btn-subtle {
  background: var(--cm-surface-2);
  color: var(--cm-text);
  border: 1px solid var(--cm-border);
}

.compact-btn.btn-subtle:hover {
  border-color: var(--cm-info);
}

.compact-btn.confirming {
  background: var(--cm-danger);
  color: #ffffff;
  border-color: transparent;
}

.metrics-grid {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 8px;
}

.metric-card {
  background: var(--cm-surface);
  border: 1px solid var(--cm-border);
  border-radius: 9px;
  padding: 9px 10px;
  display: flex;
  flex-direction: column;
  gap: 2px;
  min-width: 0;
}

.metric-label {
  font-size: 10.5px;
  color: var(--cm-muted);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.metric-val {
  font-size: 14.5px;
  font-weight: 650;
  color: var(--cm-text);
  white-space: nowrap;
}

.metric-val .slash {
  color: var(--cm-muted);
  font-weight: 400;
}

.metric-sub {
  font-size: 10.5px;
  color: var(--cm-text-2);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}

.section-head {
  display: flex;
  justify-content: space-between;
  align-items: center;
  font-size: 11.5px;
  font-weight: 600;
  color: var(--cm-text-2);
  margin-bottom: 6px;
}

.spark-card {
  padding: 10px 12px;
}

.spark-svg {
  width: 100%;
  height: 76px;
  display: block;
}

.spark-label {
  font-size: 9px;
  font-family: var(--cm-mono);
}

.spark-empty {
  height: 54px;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 11.5px;
  color: var(--cm-muted);
}

.settings-card {
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.preset-row {
  display: flex;
  gap: 6px;
  flex-wrap: wrap;
}

.preset-btn {
  appearance: none;
  flex: 1;
  min-width: 48px;
  padding: 5px 8px;
  border-radius: 6px;
  border: 1px solid var(--cm-border);
  background: var(--cm-bg);
  color: var(--cm-text-2);
  font-family: var(--cm-mono);
  font-size: 11.5px;
  cursor: pointer;
}

.preset-btn.active {
  border-color: var(--cm-info);
  color: var(--cm-info);
  background: color-mix(in srgb, var(--cm-info) 12%, transparent);
  font-weight: 650;
}

.settings-hint {
  font-size: 11px;
  color: var(--cm-muted);
}

.footer {
  display: flex;
  justify-content: space-between;
  align-items: center;
  gap: 8px;
  font-size: 11px;
  padding: 0 2px;
}

.model-chip {
  font-family: var(--cm-mono);
  font-size: 10.5px;
  color: var(--cm-text-2);
  background: var(--cm-surface);
  border: 1px solid var(--cm-border);
  border-radius: 5px;
  padding: 2px 6px;
  max-width: 58%;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.loading-card, .empty-state {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 8px;
  padding: 28px 16px;
  color: var(--cm-text-2);
  font-size: 12.5px;
}

.spinner {
  width: 14px;
  height: 14px;
  border: 2px solid var(--cm-border);
  border-top-color: var(--cm-info);
  border-radius: 50%;
  animation: spin 0.7s linear infinite;
}

@keyframes spin {
  to { transform: rotate(360deg); }
}
`;

const html = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>Context Meter</title>
  <style>${css}</style>
</head>
<body>
  <div id="app"></div>
  <script type="module">${safeJs}</script>
</body>
</html>
`;

mkdirSync(dirname(OUT_HTML), { recursive: true });
writeFileSync(OUT_HTML, html, 'utf-8');
console.log(`Built ${OUT_HTML} (${(Buffer.byteLength(html, 'utf-8') / 1024).toFixed(1)} KiB)`);
