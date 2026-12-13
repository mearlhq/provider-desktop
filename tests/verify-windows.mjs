import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { DesktopHelper, HelperError } from '../dist/helper.js';

const powershell = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
const directory = mkdtempSync(join(tmpdir(), 'mearl-windows-'));
const decoyScript = join(directory, 'decoy.ps1');

writeFileSync(decoyScript, `
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = 'MearlForegroundDecoy'
$form.Width = 700
$form.Height = 500
$form.StartPosition = 'CenterScreen'
$box = New-Object System.Windows.Forms.TextBox
$box.Dock = 'Fill'
$box.Multiline = $true
$box.Text = 'Decoy foreground window'
$form.Controls.Add($box)
$form.Add_Shown({ $form.Activate() })
[System.Windows.Forms.Application]::Run($form)
`, 'utf8');

function ps(script) {
  return execFileSync(powershell, ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script], { encoding: 'utf8' }).trim();
}

async function eventually(probe, message) {
  for (let attempt = 0; attempt < 30; attempt++) {
    const value = await probe();
    if (value) return value;
    await delay(150);
  }
  assert.fail(message);
}

function findEditable(node) {
  if (!node) return undefined;
  if (node.role === 'textbox' || node.role === 'document') return node;
  for (const child of node.children ?? []) {
    const found = findEditable(child);
    if (found) return found;
  }
}

function getMainWindowHandle(pid) {
  return Number(ps(`(Get-Process -Id ${pid} -ErrorAction SilentlyContinue).MainWindowHandle.ToInt64()`)) || 0;
}

function win32Call(action, hwnd = 0) {
  return ps(`
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TestWin32 {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int nCmdShow);
}
'@
${action.replaceAll('$HWND', `[IntPtr]${hwnd}`)}
`);
}

const decoy = spawn(powershell, ['-NoLogo', '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', decoyScript], { stdio: 'inherit' });
const helper = new DesktopHelper(() => {});
let app;

try {
  assert.deepEqual(await helper.request('alive', { apps: [] }), []);

  const decoyHwnd = await eventually(async () => {
    const hwnd = getMainWindowHandle(decoy.pid);
    return hwnd > 0 ? hwnd : 0;
  }, 'Decoy foreground window did not appear');

  win32Call('[void][TestWin32]::SetForegroundWindow($HWND)', decoyHwnd);
  await delay(200);
  const fgBeforeLaunch = Number(win32Call('[TestWin32]::GetForegroundWindow().ToInt64()'));

  app = await helper.request('open', { appId: 'notepad.exe', operation: 'launch', background: true });
  assert.equal(app.owned, true);
  assert.equal(app.screenshot, true);

  const tab = await eventually(async () => {
    const { tabs } = await helper.request('windows', app);
    return tabs[0];
  }, 'Notepad window did not appear');

  await delay(250);
  const notepadHwnd = getMainWindowHandle(app.pid);
  assert(notepadHwnd > 0, 'Notepad should expose a main window handle');
  assert.equal(win32Call('[TestWin32]::IsIconic($HWND)', notepadHwnd), 'False', 'Background launch should not minimize Notepad');
  const fgAfterLaunch = Number(win32Call('[TestWin32]::GetForegroundWindow().ToInt64()'));
  console.log(`Launch focus check: fgBefore=${fgBeforeLaunch}, fgAfter=${fgAfterLaunch}, decoy=${decoyHwnd}, notepad=${notepadHwnd}`);

  // Ensure decoy is in the foreground covering Notepad.
  win32Call('[void][TestWin32]::SetForegroundWindow($HWND)', decoyHwnd);
  await delay(200);
  const fgBeforeBgOps = Number(win32Call('[TestWin32]::GetForegroundWindow().ToInt64()'));

  const params = { ...app, tabId: tab.tabId };
  const takeSnapshot = () => helper.request('snapshot', { ...params, depth: 15, maxNodes: 200 });

  const { tree } = await takeSnapshot();
  const editable = findEditable(tree);
  assert(editable, 'Expected editable control in Notepad snapshot');

  const screenshot = await helper.request('screenshot', params);
  assert.equal(screenshot.meta.format, 'png');
  const png = Buffer.from(screenshot.data, 'base64');
  assert.equal(png.length, screenshot.meta.size);
  assert.equal(png.subarray(0, 8).toString('hex'), '89504e470d0a1a0a');
  assert(screenshot.meta.width >= 200 && screenshot.meta.height >= 100, `Unexpected screenshot size ${screenshot.meta.width}x${screenshot.meta.height}`);

  const type1 = await helper.request('type', { ...params, ref: editable.ref, text: 'Hello Background Line 1\nLine 2', clearFirst: true });
  assert.equal(type1.typed, true);
  assert(type1.dispatchMode === 'win32' || type1.dispatchMode === 'uia', `Expected background typing dispatchMode, got ${type1.dispatchMode}`);
  const fgAfterType1 = Number(win32Call('[TestWin32]::GetForegroundWindow().ToInt64()'));
  assert.equal(fgAfterType1, fgBeforeBgOps, 'Background typing should not steal foreground focus');

  const type2 = await helper.request('type', { ...params, ref: editable.ref, text: '\nLine 3 appended', clearFirst: false });
  assert.equal(type2.typed, true);
  assert(type2.dispatchMode === 'win32' || type2.dispatchMode === 'uia', `Expected background append dispatchMode, got ${type2.dispatchMode}`);
  const fgAfterType2 = Number(win32Call('[TestWin32]::GetForegroundWindow().ToInt64()'));
  assert.equal(fgAfterType2, fgBeforeBgOps, 'Background append should not steal foreground focus');
  console.log(`Notepad background typing verified: type1=${type1.dispatchMode}, type2=${type2.dispatchMode}`);

  const { tree: treeAfterType } = await takeSnapshot();
  const editableAfterType = findEditable(treeAfterType);
  assert.match(editableAfterType?.value ?? '', /Hello Background Line 1/);
  assert.match(editableAfterType?.value ?? '', /Line 3 appended/);

  // Test background scrolling with multi-line content (caret starts at bottom after typing).
  const manyLines = Array.from({ length: 80 }, (_, idx) => `Scroll line ${idx + 1}`).join('\n');
  const typeMany = await helper.request('type', { ...params, ref: editableAfterType.ref, text: manyLines, clearFirst: true });
  assert.equal(typeMany.typed, true);
  const scrolledTop = await helper.request('scroll', { ...params, direction: 'top', distance: 400 });
  const scrolledDown = await helper.request('scroll', { ...params, direction: 'down', distance: 400 });
  const scrolledUp = await helper.request('scroll', { ...params, direction: 'up', distance: 400 });
  console.log(`Background scroll results: top=${scrolledTop.scrolled}, down=${scrolledDown.scrolled}, up=${scrolledUp.scrolled}`);
  assert.equal(scrolledDown.scrolled, true, 'Expected scrolling down from top to move the scrollbar');
  assert.equal(scrolledUp.scrolled, true, 'Expected scrolling up after scrolling down to move the scrollbar');

  // Minimize Notepad and verify minimized preconditions + restore via background: false.
  win32Call('[void][TestWin32]::ShowWindow($HWND, 6)', notepadHwnd);
  await delay(250);
  assert.equal(win32Call('[TestWin32]::IsIconic($HWND)', notepadHwnd), 'True');

  await assert.rejects(
    helper.request('screenshot', params),
    error => error instanceof HelperError && error.precondition && /minimized/i.test(error.message),
  );
  await assert.rejects(
    helper.request('pressKey', { ...params, key: 'a', modifiers: [] }),
    error => error instanceof HelperError && error.precondition && /minimized/i.test(error.message),
  );

  await helper.request('open', { appId: 'notepad.exe', operation: 'launch', background: false });
  await delay(250);
  assert.equal(win32Call('[TestWin32]::IsIconic($HWND)', notepadHwnd), 'False', 'background: false should restore a minimized window');

  const restoredShot = await helper.request('screenshot', params);
  assert.equal(restoredShot.meta.format, 'png');

  // Clear content before closing to avoid save confirmation prompt.
  const { tree: treeBeforeClose } = await takeSnapshot();
  const editableBeforeClose = findEditable(treeBeforeClose);
  await helper.request('type', { ...params, ref: editableBeforeClose.ref, text: '', clearFirst: true });
  assert.deepEqual(await helper.request('closeWindow', params), { closed: true });
  app = undefined;

  console.log(`Verified Windows background launch, occluded screenshot, ${type1.dispatchMode} background typing, scroll, minimized guards, restore, and close.`);
} finally {
  if (app) {
    try { process.kill(app.pid); } catch {}
  }
  try { helper.stop(); } catch {}
  try { decoy.kill(); } catch {}
  rmSync(directory, { recursive: true, force: true });
}
