import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { accessSync, constants, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

const archive = resolve(process.argv[2]);
const scratch = mkdtempSync(join(tmpdir(), 'mearl-desktop-package-'));
try {
  execFileSync('tar', ['-xzf', archive, '-C', scratch]);
  const manifest = JSON.parse(execFileSync('tar', ['-xOf', archive, 'package/package.json'], { encoding: 'utf8' }));
  assert.deepEqual(manifest.os, ['darwin', 'win32', 'linux']);
  const binary = join(scratch, 'package', 'dist', 'desktop-helper');
  accessSync(binary, constants.X_OK);
  execFileSync('lipo', [binary, '-verify_arch', 'arm64', 'x86_64']);
  execFileSync('codesign', ['--verify', binary]);
  for (const relative of ['dist/runtime.js', 'dist/helper.js', 'dist/desktop-helper.ps1', 'dist/linux_helper.py', 'dist/linux_x11.py']) {
    execFileSync('tar', ['-tf', archive, `package/${relative}`]);
  }
  console.log('The Desktop archive contains both macOS architectures and the Windows and Linux helpers.');
} finally {
  rmSync(scratch, { recursive: true, force: true });
}
