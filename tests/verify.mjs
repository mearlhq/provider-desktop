import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const dir = mkdtempSync(join(tmpdir(), 'mearl-desktop-test-'));
const appId = 'com.apple.TextEdit';
const file = join(dir, `Mearl-${process.pid}.txt`);
const args = ['--local'];

function mearl(action, payload, browser) {
  return JSON.parse(execFileSync('mearl', [action, ...args, ...(browser ? ['--browser', browser] : []),
    ...(payload ? ['--payload', JSON.stringify(payload)] : [])], { encoding: 'utf8', timeout: 20_000 }));
}

let browserId;
let owned = false;
try {
  writeFileSync(file, 'Fixture for Mearl\n');
  const started = mearl('browser_manage', { operation: 'launch', provider: 'desktop', providerOptions: { appId } });
  browserId = started.browserId;
  owned = started.ownership === 'owned';
  assert(owned, 'Quit TextEdit before running this smoke test.');
  execFileSync('open', ['-b', appId, file]);

  let target;
  let tabs;
  for (let attempt = 0; attempt < 35 && !target; attempt++) {
    tabs = mearl('tab_list', undefined, browserId).tabs;
    target = tabs.find(tab => tab.title.startsWith(`Mearl-${process.pid}`));
    if (!target) await new Promise(resolve => setTimeout(resolve, 150));
  }
  assert(target, `Expected the fixture window, received ${JSON.stringify(tabs)}`);
  const { tabId } = target;
  const snapshot = mearl('page_snapshot', { tabId }, browserId).snapshot;
  const input = snapshot.split('\n').find(line => line.includes('[textbox') && line.includes('Fixture for Mearl'))?.match(/@e\d+/);
  assert(input, 'Snapshot has the TextEdit document body');
  const batch = mearl('run_actions', { tabId, actions: [
    { action: 'page_type', data: { selector: input[0], text: 'Mearl native input verified', clearFirst: true } },
    { action: 'page_snapshot' },
  ] }, browserId);
  assert.equal(batch.completedSteps, 2, batch.error);
  assert.match(batch.results[1].data.snapshot, /Mearl native input verified/);
  const screenshot = mearl('page_screenshot', { tabId }, browserId);
  assert.equal(screenshot.meta.format, 'png');
  assert(screenshot.meta.width >= 420);
  const click = mearl('page_click', { tabId, point: {
    x: Math.floor(screenshot.meta.width / 2), y: Math.floor(screenshot.meta.height / 2),
  } }, browserId);
  assert.equal(click.clicked, true);
  assert.throws(() => mearl('page_eval', { tabId, expression: '1' }, browserId), /page_eval/);
  mearl('browser_manage', { operation: 'close' }, browserId);
  browserId = undefined;
  console.log('Desktop CLI verified launch, tab list, snapshot, type, screenshot, coordinate click, unsupported action, and close.');
} finally {
  if (browserId) {
    try { mearl('browser_manage', { operation: owned ? 'close' : 'detach' }, browserId); } catch { /* Preserve the test failure. */ }
  }
  rmSync(dir, { recursive: true, force: true });
}
