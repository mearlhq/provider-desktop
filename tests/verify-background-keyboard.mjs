import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createConnection } from 'node:net';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { readLiveProvider } from '@mearl/provider/runtime';

assert.equal(process.platform, 'darwin', 'Run this check on an interactive macOS desktop with Accessibility permission.');

const dir = mkdtempSync(join(tmpdir(), 'mearl-keyboard-test-'));
const providerId = `desktop-keyboard-test-${process.pid}`;
const manifest = JSON.parse(readFileSync('package.json', 'utf8'));
const protocolVersion = manifest.mearl.provider.protocolVersion;
const fixturePath = join(dir, 'KeyboardFixture');

async function waitFor(read, description) {
  for (let attempt = 0; attempt < 100; attempt++) {
    const value = await read();
    if (value) return value;
    await delay(50);
  }
  throw new Error(`Timed out waiting for ${description}.`);
}

async function openFixture(role) {
  const stateDir = join(dir, role);
  const app = join(stateDir, 'KeyboardFixture.app');
  const appId = `org.mearl.fixture.keyboard.${role}.${process.pid}`;
  const executableDir = join(app, 'Contents', 'MacOS');
  mkdirSync(executableDir, { recursive: true });
  copyFileSync(fixturePath, join(executableDir, 'KeyboardFixture'));
  writeFileSync(join(app, 'Contents', 'Info.plist'), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>${appId}</string>
  <key>CFBundleExecutable</key><string>KeyboardFixture</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>`);
  const pidFile = join(stateDir, 'pid');
  const events = join(stateDir, 'events');
  writeFileSync(events, '');
  execFileSync('open', ['-n', ...(role === 'background' ? ['-g'] : []), app, '--args', role, stateDir]);
  const pid = await waitFor(() => existsSync(pidFile) && Number(readFileSync(pidFile, 'utf8')), `${role} test app`);
  return { pid, appId, events: () => readFileSync(events, 'utf8').trim().split('\n').filter(Boolean) };
}

let socketPath;
let sequence = 0;
async function request(action, data, browserId) {
  const socket = createConnection(socketPath);
  socket.setTimeout(15_000, () => socket.destroy(new Error(`Provider command timed out: ${action}`)));
  socket.write(JSON.stringify({ id: String(++sequence), protocolVersion, action, browserId, data }) + '\n');
  let buffer = '';
  for await (const chunk of socket.setEncoding('utf8')) buffer += chunk;
  const response = JSON.parse(buffer);
  if (!response.success) throw new Error(response.error);
  return response.data;
}

async function attach(fixture) {
  const { browserId, details } = await request('browser_attach', { appId: `pid:${fixture.pid}`, backgroundKeyboard: true });
  assert.equal(details.backgroundKeyboard, true);
  const windows = await waitFor(async () => {
    const { tabs } = await request('tab_list', {}, browserId);
    const primary = tabs.find(tab => tab.title === 'Primary' && tab.active);
    const secondary = tabs.find(tab => tab.title === 'Secondary' && !tab.active);
    return primary && secondary && { primary, secondary };
  }, 'two windows with Primary focused');
  return { browserId, ...windows };
}

let foreground;
let background;
let originalPID;
let provider;
let providerExit;
try {
  execFileSync('swiftc', ['tests/BackgroundKeyboardFixture.swift', '-o', fixturePath], { stdio: 'inherit' });
  originalPID = Number(execFileSync(fixturePath, ['front-pid'], { encoding: 'utf8' }));
  foreground = await openFixture('foreground');
  await waitFor(() => foreground.events().includes('activated'), 'foreground test app activation');
  background = await openFixture('background');

  manifest.mearl.provider.providerId = providerId;
  writeFileSync(join(dir, 'package.json'), JSON.stringify(manifest));
  symlinkSync(resolve('dist'), join(dir, 'dist'), 'dir');
  symlinkSync(resolve('node_modules'), join(dir, 'node_modules'), 'dir');
  provider = spawn(process.execPath, ['--preserve-symlinks-main', join(dir, 'dist', 'runtime.js')], { stdio: 'inherit' });
  providerExit = once(provider, 'exit');
  socketPath = await waitFor(() => readLiveProvider(providerId)?.socketPath, 'isolated Desktop Provider');

  const form = await request('browser_providers', { operation: 'launch_form', variant: 'attach', values: {} });
  assert.equal(form.inputSchema.properties.backgroundKeyboard.type, 'boolean');
  const target = await attach(background);
  const user = await attach(foreground);
  const foregroundEvents = foreground.events();
  assert.deepEqual(background.events(), [], 'The target starts without activating or receiving input.');
  const press = tabId => ({ tabId, key: 'a', modifiers: ['Shift'], pressMode: 'keyboard', observe: false });
  const result = await request('page_press', press(target.secondary.tabId), target.browserId);
  assert.deepEqual(result, { pressed: true, dispatchMode: 'backgroundKeyboard' });
  const expected = ['Secondary:down:0:true', 'Secondary:up:0:true'];
  await waitFor(() => background.events().length >= expected.length, 'key-down and key-up in the requested window');
  assert.deepEqual(background.events(), expected);
  const { tabs } = await request('tab_list', {}, target.browserId);
  assert.equal(tabs.find(tab => tab.active)?.tabId, target.primary.tabId);

  await request('page_press', { ...press(target.secondary.tabId), key: 'b' }, target.browserId);
  expected.push('Secondary:down:11:true', 'Secondary:up:11:true');
  await waitFor(() => background.events().length >= expected.length, 'key-up after a delayed key-down handler');
  assert.deepEqual(background.events(), expected);
  const afterDelay = await request('tab_list', {}, target.browserId);
  assert.equal(afterDelay.tabs.find(tab => tab.active)?.tabId, target.primary.tabId);

  await assert.rejects(request('page_press', press(user.secondary.tabId), user.browserId), /cannot switch windows in the foreground app/);
  await assert.rejects(request('browser_attach', { appId: `pid:${background.pid}`, backgroundKeyboard: false }), /Detach.*backgroundKeyboard/);
  await assert.rejects(request('browser_launch', { appId: background.appId, background: false, backgroundKeyboard: false }), /Detach.*backgroundKeyboard/);
  assert.deepEqual(foreground.events(), foregroundEvents, 'The foreground app stays active and receives no synthetic key.');
  assert.equal((await request('browser_attach', { appId: `pid:${background.pid}` })).browserId, target.browserId);
  console.log('Verified exact background tab delivery, focus restoration, and refusal before sending to a different foreground window.');
} finally {
  if (provider && provider.exitCode === null && provider.signalCode === null) provider.kill();
  if (providerExit) await providerExit;
  if (foreground && originalPID) execFileSync(fixturePath, ['restore', String(originalPID), String(foreground.pid)]);
  for (const fixture of [background, foreground]) {
    if (fixture) {
      try { process.kill(fixture.pid); } catch (error) { if (error.code !== 'ESRCH') throw error; }
    }
  }
  rmSync(dir, { recursive: true, force: true });
}
