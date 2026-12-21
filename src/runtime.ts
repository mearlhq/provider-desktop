import { readFileSync, statSync } from 'node:fs';
import { isAbsolute } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { createHash } from 'node:crypto';
import {
  formatSnapshotNode, formatSnapshotWithLimits, PageActionDispatchUncertainError, PageActionPreconditionError, runActionBatch,
  splitObservedActionPayload, isPageActAction, type RunActionsParams, type SnapshotNodeBase,
} from '@mearl/browser-core';
import {
  createProviderServer, type ProviderAction, type ProviderActionContext, type ProviderBrowser,
  type BrowserProviderOpenOperation, type JsonObject, type ProviderContext, type ProviderPackageMetadata, type ProviderStringSchema,
} from '@mearl/provider';
import { DesktopHelper, HelperError } from './helper.js';
import { detectProcessCdp } from './cdp-detect.js';

const { version, mearl: { provider } } = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as {
  version: string; mearl: { provider: ProviderPackageMetadata };
};
const { providerId, name, protocolVersion, browserType } = provider;
const actions = [
  'tab_list', 'tab_close', 'page_snapshot', 'page_click', 'page_hover', 'page_type',
  'page_scroll', 'page_press', 'page_drag', 'page_upload', 'page_wait', 'run_actions', 'browser_release',
] satisfies ProviderAction[];
const platform = process.platform === 'linux' ? 'linux' : process.platform === 'win32' ? 'windows' : 'macos';
const appLabel = { macos: 'macOS App', windows: 'Windows App', linux: 'Linux App' }[platform];
const idPrefix = { macos: 'mac', windows: 'win', linux: 'linux' }[platform];
const appIdentifier = { macos: 'Bundle ID or pid:<number>', windows: 'Executable name or path',
  linux: 'Desktop entry ID, executable name, absolute path or pid:<number>' }[platform];

interface App {
  appId: string;
  pid: number;
  started: string;
  title: string;
  owned: boolean;
  screenshot: boolean;
  backgroundKeyboard?: boolean;
  unavailable?: ProviderAction[];
  accessibilityMessage?: string;
}

const entries = new Map<string, { app: App; browser: ProviderBrowser }>();
let helper: DesktopHelper | undefined;
let queue: Promise<unknown> = Promise.resolve();
let attachment = 0;
let stopping = false;
const list = () => [...entries.values()].map(entry => entry.browser);
const publish = () => server.updateBrowsers(list());
function native() {
  if (stopping) throw new Error('The Desktop Provider is stopping.');
  helper ??= new DesktopHelper(() => {
    helper = undefined;
    entries.clear();
    if (!stopping) publish();
  });
  return helper;
}
function serialize<T>(operation: () => Promise<T>) {
  const result = queue.then(operation);
  queue = result.catch(() => {});
  return result;
}

function bounded(value: unknown, name: string, fallback: number, upper: number) {
  if (value === undefined) return fallback;
  if (!Number.isSafeInteger(value) || Number(value) < 1 || Number(value) > upper)
    throw new PageActionPreconditionError(`${name} must be an integer between 1 and ${upper}.`);
  return Number(value);
}

function validateOptions(action: string, data: Record<string, unknown>, supported: string[]) {
  const extra = Object.keys(data).find(key => key !== 'tabId' && !supported.includes(key));
  if (extra) throw new PageActionPreconditionError(`${action}: ${extra} is unavailable for ${appLabel} windows.`);
}

async function invoke(request: ProviderActionContext): Promise<unknown> {
  const { action, deadline } = request;
  const entry = entries.get(request.browserId);
  if (!entry) throw new PageActionPreconditionError(`The ${appLabel} is no longer attached.`);
  if (entry.browser.control.kind !== 'provider' || !entry.browser.control.capabilities.actions.includes(action)) {
    if (platform === 'linux' && action === 'page_screenshot')
      throw new PageActionPreconditionError('Linux window screenshots require X11, python3-xlib, and Composite.');
    if (platform === 'linux' && action === 'page_upload')
      throw new PageActionPreconditionError('Linux file upload requires X11, python3-xlib, XTEST, and xclip.');
    if (platform === 'linux' && (action === 'page_press' || action === 'page_drag' || action === 'page_hover'))
      throw new PageActionPreconditionError('Linux physical input requires X11, python3-xlib, and XTEST. Use @eN for AT-SPI actions.');
    throw new PageActionPreconditionError(`${action} is unavailable for ${appLabel} windows.`);
  }
  if (action === 'run_actions') {
    return runActionBatch(request.data as unknown as RunActionsParams, async (name, data) => ({
      success: true, data: await invoke({ ...request, action: name as ProviderAction, data }),
    }));
  }
  const data = isPageActAction(action) ? splitObservedActionPayload(action, request.data).actionData : request.data;
  const call = <T>(command: string, params: object = {}) => native().request<T>(command, { ...entry.app, ...params }, deadline);
  try {
    switch (action) {
      case 'browser_release':
        await call('release');
        return { released: true };
      case 'tab_list': return await call('windows');
      case 'tab_close':
        validateOptions(action, data, []);
        return await call('closeWindow', { tabId: data.tabId });
      case 'page_scroll':
        validateOptions(action, data, ['direction', 'distance', 'selector', 'containerPolicy']);
        if (!['up', 'down', 'left', 'right', 'top', 'bottom'].includes(String(data.direction)) ||
            (data.containerPolicy !== undefined && !['self', 'nearest'].includes(String(data.containerPolicy))))
          throw new PageActionPreconditionError('Supply a scroll direction (up, down, left, right, top, or bottom) and an optional containerPolicy of self or nearest.');
        if (data.selector !== undefined && (typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector)))
          throw new PageActionPreconditionError('Use a current @eN to select the scroll area.');
        return await call('scroll', { ...data, ref: data.selector, distance: bounded(data.distance, 'distance', 400, 10_000) });
      case 'page_press':
        validateOptions(action, data, ['key', 'modifiers', 'pressMode']);
        if (typeof data.key !== 'string' || !data.key.length || data.key.length > 32 ||
            (data.modifiers !== undefined && (!Array.isArray(data.modifiers) || data.modifiers.length > 4 ||
              data.modifiers.some(key => typeof key !== 'string'))) ||
            (data.pressMode !== undefined && !['auto', 'keyboard'].includes(String(data.pressMode))))
          throw new PageActionPreconditionError('Supply a desktop key and optional modifiers.');
        return await call('pressKey', data);
      case 'page_drag':
        validateOptions(action, data, ['from', 'to', 'dragMode', 'durationMs']);
        if (data.dragMode !== undefined && !['auto', 'mouse'].includes(String(data.dragMode)))
          throw new PageActionPreconditionError('Desktop drags require mouse input.');
        for (const end of [data.from, data.to]) {
          if (typeof end === 'string' ? !/^@e\d+$/.test(end) :
              !end || typeof end !== 'object' || !('x' in end) || !('y' in end) ||
                !Number.isFinite(end.x) || !Number.isFinite(end.y))
            throw new PageActionPreconditionError('Supply a current @eN or a screenshot point for each drag endpoint.');
        }
        return await call('drag', { ...data, durationMs: bounded(data.durationMs, 'durationMs', 400, 2000) });
      case 'page_wait': {
        validateOptions(action, data, ['time', 'selector', 'state', 'text', 'exact', 'timeout', 'interval']);
        const timeout = Math.min(deadline ?? Infinity, Date.now() + bounded(data.timeout, 'timeout', 5000, 300_000));
        if (data.time !== undefined) {
          const time = bounded(data.time, 'time', 1, 60_000);
          if (data.selector !== undefined || data.text !== undefined || Date.now() + time >= timeout)
            throw new PageActionPreconditionError('Use a time-only wait that fits within the action deadline.');
          await delay(time);
          return { waited: true };
        }
        const state = data.state ?? 'visible';
        if ((data.selector !== undefined && (typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector))) ||
            (data.text !== undefined && (typeof data.text !== 'string' || !data.text)) ||
            (data.selector === undefined && data.text === undefined) ||
            !['attached', 'detached', 'visible', 'hidden'].includes(String(state)))
          throw new PageActionPreconditionError('Use a current @eN or text and a supported wait state.');
        const interval = bounded(data.interval, 'interval', 200, 10_000);
        while (Date.now() < timeout) {
          if (await call<boolean>('matches', { ...data, ref: data.selector, state })) return { waited: true };
          await delay(Math.min(interval, Math.max(0, timeout - Date.now())));
        }
        throw new PageActionPreconditionError('Timed out waiting for the desktop control.');
      }
      case 'page_snapshot': {
        validateOptions(action, data, ['depth', 'maxChars', 'maxNodes', 'mode', 'ocr']);
        if (data.mode !== undefined && data.mode !== 'full')
          throw new PageActionPreconditionError(`${appLabel} snapshots support mode full.`);
        const ocr = data.ocr ?? 'auto';
        if (ocr !== 'auto' && ocr !== 'always' && ocr !== 'off')
          throw new PageActionPreconditionError(`${appLabel} snapshots support ocr of auto, always, or off.`);
        const maxNodes = bounded(data.maxNodes, 'maxNodes', 200, 1000);
        const maxChars = bounded(data.maxChars, 'maxChars', 24_000, 200_000);
        const depth = bounded(data.depth, 'depth', 15, 40);
        const { tree, truncated, warnings, ocrCount } = await call<{
          tree: SnapshotNodeBase; truncated: boolean; warnings?: string[]; ocrCount?: number;
        }>('snapshot', {
          tabId: data.tabId, maxNodes, depth, ocr,
        });
        const lines: string[] = [];
        formatSnapshotNode(tree, 0, lines);
        const result = formatSnapshotWithLimits(lines, { maxChars, maxNodes });
        return {
          ...result, truncated: result.truncated || truncated, mode: 'full',
          source: ocrCount && ocrCount > 0 ? 'ax+ocr' : 'ax',
          ...(ocrCount && ocrCount > 0 ? { ocrCount } : {}),
          ...(warnings?.length ? { warnings } : {}),
        };
      }
      case 'page_click': {
        validateOptions(action, data, ['selector', 'point', 'clickMode', 'button', 'clickCount', 'modifiers']);
        const button = data.button ?? 'left';
        if (button !== 'left' && button !== 'right' && button !== 'middle')
          throw new PageActionPreconditionError('Desktop click button must be left, right, or middle.');
        const clickCount = data.clickCount === undefined ? 1 : bounded(data.clickCount, 'clickCount', 1, 3);
        const modifiers = data.modifiers ?? [];
        if (!Array.isArray(modifiers) || modifiers.length > 4 || modifiers.some(key => typeof key !== 'string' || !key.length))
          throw new PageActionPreconditionError('Desktop click modifiers must be an array of up to 4 modifier names.');
        if (data.clickMode !== undefined && data.clickMode !== 'auto' && data.clickMode !== 'mouse')
          throw new PageActionPreconditionError('Desktop clicks support clickMode auto or mouse.');
        const mouseOnly = data.clickMode === 'mouse' || button !== 'left' || clickCount > 1 || modifiers.length > 0;
        if (data.point !== undefined && data.selector === undefined) {
          return await call('clickPoint', { tabId: data.tabId, point: data.point, mouseOnly, button, clickCount, modifiers });
        }
        if (data.point !== undefined || typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector))
          throw new PageActionPreconditionError('Use a control @eN from page_snapshot or a point from page_screenshot.');
        return await call('click', { tabId: data.tabId, ref: data.selector, mouseOnly, button, clickCount, modifiers });
      }
      case 'page_hover': {
        validateOptions(action, data, ['selector', 'point']);
        if (data.point !== undefined && data.selector === undefined) {
          if (!data.point || typeof data.point !== 'object' || !('x' in data.point) || !('y' in data.point) ||
              typeof (data.point as { x: unknown }).x !== 'number' || typeof (data.point as { y: unknown }).y !== 'number' ||
              !Number.isFinite((data.point as { x: number }).x) || !Number.isFinite((data.point as { y: number }).y))
            throw new PageActionPreconditionError('Supply a valid screenshot point for page_hover.');
          return await call('hover', { tabId: data.tabId, point: data.point });
        }
        if (data.point !== undefined || typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector))
          throw new PageActionPreconditionError('Use a control @eN from page_snapshot or a point from page_screenshot for page_hover.');
        return await call('hover', { tabId: data.tabId, ref: data.selector });
      }
      case 'page_type': {
        validateOptions(action, data, ['selector', 'text', 'clearFirst']);
        const validSelector = typeof data.selector === 'string' && (data.selector === ':focus' || /^@e\d+$/.test(data.selector));
        if (!validSelector || typeof data.text !== 'string')
          throw new PageActionPreconditionError('Use a text field @eN from page_snapshot or :focus and supply text.');
        return await call('type', { tabId: data.tabId, ref: data.selector, text: data.text, clearFirst: data.clearFirst === true });
      }
      case 'page_upload': {
        validateOptions(action, data, ['selector', 'filePaths']);
        if (typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector))
          throw new PageActionPreconditionError('Use a control @eN from page_snapshot to target desktop file upload.');
        if (!Array.isArray(data.filePaths) || data.filePaths.length === 0 || data.filePaths.length > 32)
          throw new PageActionPreconditionError('Supply between 1 and 32 existing local file paths for page_upload.');
        const filePaths: string[] = [];
        for (const raw of data.filePaths) {
          if (typeof raw !== 'string' || !isAbsolute(raw) || raw.includes('\0'))
            throw new PageActionPreconditionError('page_upload requires absolute local file paths.');
          let info;
          try {
            info = statSync(raw);
          } catch {
            throw new PageActionPreconditionError(`File not found for page_upload: ${raw}`);
          }
          if (!info.isFile())
            throw new PageActionPreconditionError(`page_upload path must be a regular file: ${raw}`);
          filePaths.push(raw);
        }
        return await call('upload', { tabId: data.tabId, ref: data.selector, filePaths });
      }
      case 'page_screenshot':
        validateOptions(action, data, ['format']);
        if (data.format !== undefined && data.format !== 'png')
          throw new PageActionPreconditionError('Desktop window screenshots use PNG.');
        return await call('screenshot', { tabId: data.tabId });
      default: throw new PageActionPreconditionError(`${action} is unavailable for ${appLabel} windows.`);
    }
  } catch (error) {
    if (error instanceof HelperError) {
      if (error.precondition) throw new PageActionPreconditionError(error.message);
      if (isPageActAction(action)) throw new PageActionDispatchUncertainError(error.message, { cause: error });
    }
    throw error;
  }
}

function openApp(operation: BrowserProviderOpenOperation, { appId, background, backgroundKeyboard, cdpPort }: JsonObject, { deadline }: ProviderContext) {
  return serialize(async () => {
    if (backgroundKeyboard !== undefined && (platform !== 'macos' || typeof backgroundKeyboard !== 'boolean'))
      throw new Error('backgroundKeyboard is a boolean option for macOS Desktop apps.');
    if (cdpPort !== undefined && (!Number.isSafeInteger(cdpPort) || Number(cdpPort) < 1 || Number(cdpPort) > 65_535))
      throw new Error('cdpPort must be a valid TCP port between 1 and 65535.');
    if (operation === 'attach' && background !== undefined)
      throw new Error('background is only available for browser_manage launch.');
    if (operation === 'launch' && typeof appId === 'string' && appId.startsWith('pid:'))
      throw new Error('Use browser_manage attach to select a running process by PID.');
    const app = await native().request<App>('open', { appId, operation, background, backgroundKeyboard }, deadline);
    const existing = [...entries.values()].find(entry => entry.app.pid === app.pid && entry.app.started === app.started);
    if (existing && existing.app.accessibilityMessage === app.accessibilityMessage) return existing.browser;
    let browserId = existing?.browser.browserId;
    if (!browserId) {
      const key = createHash('sha256').update(`${process.pid}\0${++attachment}\0${app.appId}\0${app.pid}\0${app.started}`).digest('hex').slice(0, 20);
      browserId = `${idPrefix}:${key}`;
    }
    const detectedCdp = await detectProcessCdp(app.pid, typeof cdpPort === 'number' ? cdpPort : undefined);
    const connected = !app.accessibilityMessage;
    const supported = actions.filter(action => !app.unavailable?.includes(action));
    const browser: ProviderBrowser = {
      browserId, name: app.title, status: connected ? 'connected' : 'running_disconnected', persistence: 'ephemeral',
      ownership: app.owned ? 'owned' : 'attached', operations: app.owned && connected ? ['close', 'detach'] : ['detach'],
      control: connected ? { kind: 'provider', capabilities: {
        actions: app.screenshot ? [...supported, 'page_screenshot'] : supported,
        screenshot: app.screenshot ? 'native' : 'none',
      } } : { kind: 'none' },
      details: { platform, appId: app.appId,
        ...(detectedCdp ? { cdpPort: detectedCdp.port } : {}),
        ...(app.backgroundKeyboard && { backgroundKeyboard: true }),
        ...(app.accessibilityMessage && { pid: app.pid, accessibilityMessage: app.accessibilityMessage }),
      },
    };
    entries.set(browserId, { app, browser });
    publish();
    return browser;
  });
}

const server = createProviderServer({ definition: {
  descriptor: { providerId, name, protocolVersion, version }, browserType, listBrowsers: list,
  getLaunchForm: async ({ variant }) => {
    const form = browserType.launchForm!;
    const { backgroundKeyboard, ...properties } = form.inputSchema.properties;
    const keyboardOptions: typeof properties = platform === 'macos' ? { backgroundKeyboard } : {};
    const appId = properties.appId as ProviderStringSchema;
    const manual = { ...form.inputSchema, properties: { ...properties, ...keyboardOptions, appId: {
      ...appId, title: appIdentifier,
    } } };
    const operation = variant === 'attach' ? 'attach' : 'launch';
    const options = variant === 'manual' ? [] : await serialize(() =>
      native().request<Array<{ value: string; label: string }>>('apps', { operation }, Date.now() + 5000)).catch(() => []);
    const selectable = operation === 'attach' ? options : options.filter(option => !option.value.startsWith('pid:'));
    const picker = { ...manual, properties: { ...manual.properties, appId: {
      ...manual.properties.appId, title: 'App', ...(selectable.length ? { options: selectable } : {}),
    } } };
    const attachForm = { ...picker, properties: { appId: picker.properties.appId, ...keyboardOptions } };
    const selected = operation === 'attach' ? 'attach' : variant === 'manual' || !selectable.length ? 'manual' : 'app-picker';
    return { ...form, operation, variant: selected, dynamicFields: ['appId'],
      inputSchema: selected === 'attach' ? attachForm : selected === 'manual' ? manual : picker,
      variants: [
        { id: 'app-picker', title: '启动 App', locales: { en: { title: 'Launch an app' } }, inputSchema: picker, dynamicFields: ['appId'] },
        { id: 'manual', title: '手动填写启动参数', locales: { en: { title: 'Enter launch parameters' } }, inputSchema: manual },
        { id: 'attach', title: '接入已运行的 App', locales: { en: { title: 'Attach to a running app' } }, inputSchema: attachForm, dynamicFields: ['appId'] },
      ],
    };
  },
  launch: (options, context) => openApp('launch', options, context),
  attach: (options, context) => openApp('attach', options, context),
  detach: ({ browserId }, { deadline }) => serialize(async () => {
    const entry = entries.get(browserId);
    if (entry) await native().request('detach', entry.app, deadline);
    entries.delete(browserId);
    publish();
    return { detached: true };
  }),
  close: ({ browserId }, { deadline }) => serialize(async () => {
    const entry = entries.get(browserId);
    if (!entry?.app.owned) throw new Error(`Use detach for an already running ${appLabel}.`);
    await native().request('close', entry.app, deadline);
    entries.delete(browserId);
    publish();
    return { closed: true };
  }),
  handleAction: request => serialize(() => invoke(request)),
} });

await server.start();
publish();
const timer = setInterval(() => {
  if (entries.size === 0) return;
  void serialize(async () => {
    if (stopping || entries.size === 0) return;
    const alive = await native().request<number[]>('alive', { apps: [...entries.values()].map(({ app }) => app) });
    let changed = false;
    for (const [id, { app }] of entries) if (!alive.includes(app.pid)) changed = entries.delete(id) || changed;
    if (changed) publish();
  }).catch(() => {});
}, 3000);
timer.unref();
async function stop() {
  if (stopping) return;
  stopping = true;
  clearInterval(timer);
  helper?.stop();
  await server.stop();
}
process.once('SIGTERM', () => void stop());
process.once('SIGINT', () => void stop());
