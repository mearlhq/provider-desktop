import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const dir = mkdtempSync(join(tmpdir(), 'mearl-desktop-test-'));
const appId = 'com.apple.TextEdit';
const file = join(dir, `Mearl-${process.pid}.txt`);
const args = ['--local'];

function mearl(action, payload, browser, session) {
  return JSON.parse(execFileSync('mearl', [action, ...args,
    ...(browser ? ['--browser', browser] : []),
    ...(session ? ['--session', session] : []),
    ...(payload ? ['--payload', JSON.stringify(payload)] : [])], { encoding: 'utf8', timeout: 20_000 }));
}

let browserId;
let owned = false;
let tabId;
try {
  writeFileSync(file, 'Fixture for Mearl\n');
  const started = mearl('browser_manage', {
    operation: 'launch',
    provider: process.env.MEARL_DESKTOP_TEST_PROVIDER ?? 'desktop',
    providerOptions: { appId, background: false },
  });
  browserId = started.browserId;
  owned = started.ownership === 'owned';
  execFileSync('open', ['-b', appId, file]);

  let target;
  let tabs;
  for (let attempt = 0; attempt < 35 && !target; attempt++) {
    tabs = mearl('tab_list', undefined, browserId).tabs;
    target = tabs.find(tab => tab.title.startsWith(`Mearl-${process.pid}`));
    if (!target) await new Promise(resolve => setTimeout(resolve, 150));
  }
  assert(target, `Expected the fixture window, received ${JSON.stringify(tabs)}`);
  ({ tabId } = target);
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
  const click = mearl('page_click', { tabId, clickMode: 'mouse', observe: false, point: {
    x: Math.floor(screenshot.meta.width / 2), y: Math.floor(screenshot.meta.height / 2),
  } }, browserId);
  assert.equal(click.clicked, true);
  assert.equal(click.dispatchMode, 'mouse');
  const dragScreenshot = mearl('page_screenshot', { tabId }, browserId);
  const x = Math.floor(dragScreenshot.meta.width / 2);
  const y = Math.floor(dragScreenshot.meta.height / 2);
  const drag = mearl('page_drag', {
    tabId, from: { x, y }, to: { x: x + 30, y }, dragMode: 'mouse', observe: false,
  }, browserId);
  assert.equal(drag.dragged, true);
  const sampleImage = join(dir, 'sample.png');
  writeFileSync(sampleImage, Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2dIAAAAASUVORK5CYII=', 'base64'));
  const freshSnapshot = mearl('page_snapshot', { tabId }, browserId).snapshot;
  const freshInput = freshSnapshot.split('\n').find(line => line.includes('[textbox'))?.match(/@e\d+/);
  assert(freshInput, 'Fresh snapshot has the TextEdit document body');
  const uploaded = mearl('page_upload', {
    tabId, selector: freshInput[0], files: [{ filePath: sampleImage }], observe: false,
  }, browserId);
  assert.equal(uploaded.uploaded, true);
  assert.equal(uploaded.fileCount, 1);
  assert.equal(uploaded.dispatchMode, 'clipboard');
  const session = mearl('session_manage', { operation: 'new' }, browserId).session;
  assert.equal(session.status, 'active');
  const handedOff = mearl('session_manage', { operation: 'handoff', reason: 'Human review' }, browserId, session.sessionId).session;
  assert.equal(handedOff.status, 'user');
  assert.throws(() => mearl('tab_list', undefined, browserId, session.sessionId), /paused|handoff|user/i);
  const resumed = mearl('session_manage', { operation: 'resume' }, browserId, session.sessionId).session;
  assert.equal(resumed.status, 'active');
  assert(mearl('tab_list', undefined, browserId, session.sessionId).tabs.length >= 1);
  mearl('session_manage', { operation: 'end' }, browserId, session.sessionId);
  assert.throws(() => mearl('page_eval', { tabId, expression: '1' }, browserId), /page_eval/);
  mearl('tab_close', { tabId }, browserId);
  tabId = undefined;
  console.log('Desktop CLI verified launch, tab list, snapshot, type, screenshot, physical click/drag, upload, session handoff/resume, unsupported action, and window close.');
} finally {
  if (browserId) {
    if (!owned && tabId) {
      try { mearl('tab_close', { tabId }, browserId); } catch { /* Preserve the test failure. */ }
    }
    try { mearl('browser_manage', { operation: owned ? 'close' : 'detach' }, browserId); } catch { /* Preserve the test failure. */ }
  }
  rmSync(dir, { recursive: true, force: true });
}
