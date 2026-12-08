import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { DesktopHelper, HelperError } from '../dist/helper.js';

const fixture = `#!/usr/bin/python3
import sys
import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
from gi.repository import Gdk, Gtk

assert sys.argv[1:] == ['--from-desktop']
print('GTK fixture launched from its desktop entry', flush=True)
window = Gtk.Window(title='Mearl Linux fixture')
window.set_default_size(320, 180)
window.connect('destroy', Gtk.main_quit)
controls = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
window.add(controls)
entry = Gtk.Entry()
entry.get_accessible().set_name('Query')
button = Gtk.Button(label='Apply')
result = Gtk.Label(label='Waiting for actions')
button.connect('clicked', lambda *_: result.set_text('Applied ' + entry.get_text()))
def key_press(_window, event):
    if event.keyval == Gdk.KEY_Return:
        result.set_text('Pressed ' + entry.get_text())
        return True
    return False
window.connect('key-press-event', key_press)
for control in (entry, button, result):
    controls.pack_start(control, False, False, 0)
window.show_all()
entry.grab_focus()
window.present()
Gtk.main()
`;

const directory = mkdtempSync(join(tmpdir(), 'mearl-linux-'));
const executable = join(directory, 'gtk-fixture');
const appId = 'mearl-gtk-fixture.desktop';
const applications = join(directory, 'applications');
process.env.XDG_DATA_HOME = directory;
const manager = spawn('openbox', ['--sm-disable'], { stdio: 'inherit' });
const helper = new DesktopHelper(() => {});
let app;

async function eventually(probe, message) {
  for (let attempt = 0; attempt < 25; attempt++) {
    const value = await probe();
    if (value) return value;
    await delay(120);
  }
  assert.fail(message);
}

function find(node, name) {
  if (node.name === name) return node;
  for (const child of node.children ?? []) {
    const result = find(child, name);
    if (result) return result;
  }
}

try {
  writeFileSync(executable, fixture, { mode: 0o700 });
  mkdirSync(applications);
  writeFileSync(join(applications, appId), `[Desktop Entry]\nName=Mearl GTK Fixture\nType=Application\nExec="${executable}" --from-desktop\n`);
  assert((await helper.request('apps', { operation: 'launch' })).some(option => option.value === appId));
  await delay(400);
  app = await helper.request('open', { appId, background: false });
  assert.equal(app.owned, true);
  assert.equal(app.screenshot, true);
  assert.deepEqual(app.unavailable, []);
  const apps = await helper.request('apps');
  assert(apps.some(option => option.value === `pid:${app.pid}`));
  const attached = await helper.request('open', { appId: `pid:${app.pid}`, operation: 'attach' });
  assert.equal(attached.pid, app.pid);

  const tab = await eventually(async () => {
    const { tabs } = await helper.request('windows', app);
    return tabs.find(candidate => candidate.title === 'Mearl Linux fixture' && candidate.active);
  }, 'GTK fixture window did not become active');
  const params = { ...app, tabId: tab.tabId };
  const takeSnapshot = () => helper.request('snapshot', { ...params, depth: 15, maxNodes: 100 });
  const { tree } = await takeSnapshot();
  const input = find(tree, 'Query');
  const button = find(tree, 'Apply');
  assert.equal(input?.role, 'textbox');
  assert.equal(button?.role, 'button');
  await helper.request('type', { ...params, ref: input.ref, text: '杭州', clearFirst: true });
  await helper.request('type', { ...params, ref: input.ref, text: '到北京' });
  assert.equal((await helper.request('click', { ...params, ref: button.ref })).dispatchMode, 'ax');
  const hasText = text => helper.request('matches', { ...params, state: 'visible', text });
  await eventually(() => hasText('Applied 杭州到北京'), 'GTK did not receive the AT-SPI input and click');
  assert.equal(find((await takeSnapshot()).tree, 'Query').value, '杭州到北京');
  await assert.rejects(helper.request('click', { ...params, ref: button.ref }),
    error => error instanceof HelperError && error.precondition && /fresh page_snapshot/.test(error.message));

  const screenshot = await helper.request('screenshot', params);
  assert.equal(screenshot.meta.format, 'png');
  const png = Buffer.from(screenshot.data, 'base64');
  assert.equal(png.length, screenshot.meta.size);
  assert.equal(png.subarray(0, 8).toString('hex'), '89504e470d0a1a0a');
  assert.equal(png.readUInt32BE(16), screenshot.meta.width);
  assert.equal(png.readUInt32BE(20), screenshot.meta.height);
  assert.equal((await helper.request('pressKey', { ...params, key: 'Enter' })).dispatchMode, 'keyboard');
  await eventually(() => hasText('Pressed 杭州到北京'), 'GTK did not receive the X11 key');

  assert.deepEqual(await helper.request('closeWindow', params), { closed: true });
  app = undefined;
  console.log('Verified Linux GTK desktop entry launch, attach, AT-SPI actions, X11 PNG and key input, and close.');
} finally {
  if (app) {
    try { process.kill(app.pid, 'SIGTERM'); } catch (error) { if (error.code !== 'ESRCH') throw error; }
  }
  helper.stop();
  manager.kill();
  rmSync(directory, { recursive: true, force: true });
}
