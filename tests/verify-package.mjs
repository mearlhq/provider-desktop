import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { accessSync, constants, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const archive = resolve(process.argv[2]);
const scratch = mkdtempSync(join(tmpdir(), 'mearl-desktop-package-'));
try {
  execFileSync('tar', ['-xzf', archive, '-C', scratch]);
  const manifest = JSON.parse(execFileSync('tar', ['-xOf', archive, 'package/package.json'], { encoding: 'utf8' }));
  assert.deepEqual(manifest.os, ['darwin', 'win32', 'linux']);
  assert.equal(manifest.license, 'Apache-2.0');
  const binary = join(scratch, 'package', 'dist', 'desktop-helper');
  accessSync(binary, constants.X_OK);
  for (const arch of ['arm64', 'x86_64']) execFileSync('lipo', [binary, '-verify_arch', arch]);
  execFileSync('codesign', ['--verify', binary]);
  for (const relative of ['LICENSE', 'dist/runtime.js', 'dist/helper.js', 'dist/desktop-helper.ps1', 'dist/linux_helper.py', 'dist/linux_x11.py']) {
    execFileSync('tar', ['-tf', archive, `package/${relative}`]);
  }
  const module = pathToFileURL(join(scratch, 'package', 'dist', 'helper.js'));
  const { DesktopHelper } = await import(module.href);
  const helper = new DesktopHelper(() => {});
  try {
    assert.deepEqual(await helper.request('alive', { apps: [] }), []);
  } finally {
    helper.stop();
  }
  console.log('Verified the license, cross-platform files, and the packaged macOS helper.');
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
