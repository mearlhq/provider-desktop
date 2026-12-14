import { copyFileSync, mkdtempSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

copyFileSync('native/Desktop.ps1', 'dist/desktop-helper.ps1');
for (const file of ['linux_helper.py', 'linux_x11.py']) copyFileSync(`native/${file}`, `dist/${file}`);
if (process.platform === 'darwin') {
  const scratch = mkdtempSync(join(tmpdir(), 'mearl-desktop-build-'));
  try {
    const binaries = ['arm64', 'x86_64'].map(arch => {
      const file = join(scratch, arch);
      execFileSync('swiftc', ['-parse-as-library', '-O', '-target', `${arch}-apple-macos14.0`,
        'native/Desktop.swift', 'native/Preview.swift', '-o', file], { stdio: 'inherit' });
      return file;
    });
    execFileSync('lipo', ['-create', ...binaries, '-output', 'dist/desktop-helper'], { stdio: 'inherit' });
    execFileSync('codesign', ['--force', '--sign', '-', 'dist/desktop-helper'], { stdio: 'inherit' });
    for (const arch of ['arm64', 'x86_64']) execFileSync('lipo', ['dist/desktop-helper', '-verify_arch', arch], { stdio: 'inherit' });
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}
