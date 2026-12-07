import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import {
  formatSnapshotNode, formatSnapshotWithLimits, PageActionDispatchUncertainError, PageActionPreconditionError, runActionBatch,
  splitObservedActionPayload, isPageActAction, type RunActionsParams, type SnapshotNodeBase,
} from '@mearl/browser-core';
import {
  createProviderServer, type ProviderAction, type ProviderActionContext, type ProviderBrowser,
  type ProviderPackageMetadata,
} from '@mearl/provider';
import { DesktopHelper, HelperError } from './helper.js';

const { version, mearl: { provider } } = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as {
  version: string; mearl: { provider: ProviderPackageMetadata };
};
const { providerId, name, protocolVersion, browserType } = provider;
const actions = ['tab_list', 'page_snapshot', 'page_click', 'page_type', 'run_actions', 'browser_release'] satisfies ProviderAction[];

interface App {
  appId: string;
  pid: number;
  started: string;
  title: string;
  owned: boolean;
  screenshot: boolean;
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
  if (extra) throw new PageActionPreconditionError(`${action}: ${extra} is unavailable for macOS App windows.`);
}

async function invoke(request: ProviderActionContext): Promise<unknown> {
  const { action, deadline } = request;
  const entry = entries.get(request.browserId);
  if (!entry) throw new PageActionPreconditionError('The macOS App is no longer attached.');
  if (entry.browser.control.kind !== 'provider' || !entry.browser.control.capabilities.actions.includes(action))
    throw new PageActionPreconditionError(`${action} is unavailable for macOS App windows.`);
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
      case 'page_snapshot': {
        validateOptions(action, data, ['depth', 'maxChars', 'maxNodes', 'mode']);
        if (data.mode !== undefined && data.mode !== 'full')
          throw new PageActionPreconditionError('macOS window snapshots support mode full.');
        const maxNodes = bounded(data.maxNodes, 'maxNodes', 200, 1000);
        const maxChars = bounded(data.maxChars, 'maxChars', 24_000, 200_000);
        const depth = bounded(data.depth, 'depth', 15, 40);
        const { tree, truncated } = await call<{ tree: SnapshotNodeBase; truncated: boolean }>('snapshot', {
          tabId: data.tabId, maxNodes, depth,
        });
        const lines: string[] = [];
        formatSnapshotNode(tree, 0, lines);
        const result = formatSnapshotWithLimits(lines, { maxChars, maxNodes });
        return { ...result, truncated: result.truncated || truncated, mode: 'full', source: 'ax' };
      }
      case 'page_click': {
        validateOptions(action, data, ['selector', 'point', 'clickMode']);
        if (data.point !== undefined && data.selector === undefined) {
          if (data.clickMode !== undefined && data.clickMode !== 'auto' && data.clickMode !== 'mouse')
            throw new PageActionPreconditionError('macOS window coordinate clicks support clickMode auto or mouse.');
          return await call('clickPoint', { tabId: data.tabId, point: data.point });
        }
        if (data.clickMode !== undefined && data.clickMode !== 'auto')
          throw new PageActionPreconditionError('macOS control reference clicks support clickMode auto.');
        if (data.point !== undefined || typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector))
          throw new PageActionPreconditionError('Use a control @eN from page_snapshot or a point from page_screenshot.');
        return await call('click', { tabId: data.tabId, ref: data.selector });
      }
      case 'page_type': {
        validateOptions(action, data, ['selector', 'text', 'clearFirst']);
        if (typeof data.selector !== 'string' || !/^@e\d+$/.test(data.selector) || typeof data.text !== 'string')
          throw new PageActionPreconditionError('Use a text field @eN from page_snapshot and supply text.');
        return await call('type', { tabId: data.tabId, ref: data.selector, text: data.text, clearFirst: data.clearFirst === true });
      }
      case 'page_screenshot':
        validateOptions(action, data, ['format']);
        if (data.format !== undefined && data.format !== 'png')
          throw new PageActionPreconditionError('macOS window screenshots use PNG.');
        return await call('screenshot', { tabId: data.tabId });
      default: throw new PageActionPreconditionError(`${action} is unavailable for macOS App windows.`);
    }
  } catch (error) {
    if (error instanceof HelperError) {
      if (error.precondition) throw new PageActionPreconditionError(error.message);
      if (isPageActAction(action)) throw new PageActionDispatchUncertainError(error.message, { cause: error });
    }
    throw error;
  }
}

const server = createProviderServer({ definition: {
  descriptor: { providerId, name, protocolVersion, version }, browserType, listBrowsers: list,
  getLaunchForm: async () => ({ ...browserType.launchForm! }),
  launch: ({ appId, attachExisting }, { deadline }) => serialize(async () => {
    const app = await native().request<App>('open', { appId, attachExisting }, deadline);
    const existing = [...entries.values()].find(entry => entry.app.pid === app.pid && entry.app.started === app.started);
    if (existing) return existing.browser;
    const key = createHash('sha256').update(`${process.pid}\0${++attachment}\0${app.appId}\0${app.pid}\0${app.started}`).digest('hex').slice(0, 20);
    const browserId = `mac:${key}`;
    const browser: ProviderBrowser = {
      browserId, name: app.title, status: 'connected', persistence: 'ephemeral',
      ownership: app.owned ? 'owned' : 'attached', operations: app.owned ? ['close', 'detach'] : ['detach'],
      control: { kind: 'provider', capabilities: {
        actions: app.screenshot ? [...actions, 'page_screenshot'] : [...actions],
        screenshot: app.screenshot ? 'native' : 'none',
      } },
      details: { platform: 'macos', appId: app.appId },
    };
    entries.set(browserId, { app, browser });
    publish();
    return browser;
  }),
  detach: ({ browserId }, { deadline }) => serialize(async () => {
    const entry = entries.get(browserId);
    if (entry) await native().request('detach', entry.app, deadline);
    entries.delete(browserId);
    publish();
    return { detached: true };
  }),
  close: ({ browserId }, { deadline }) => serialize(async () => {
    const entry = entries.get(browserId);
    if (!entry?.app.owned) throw new Error('Use detach for an already running macOS App.');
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
