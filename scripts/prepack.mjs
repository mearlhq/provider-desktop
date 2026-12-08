import { execFileSync } from 'node:child_process';

if (process.platform !== 'darwin')
  throw new Error('Build the shared Desktop Provider release archive on macOS to include the Universal 2 helper.');
execFileSync(process.execPath, ['node_modules/typescript/bin/tsc'], { stdio: 'inherit' });
await import('./build-native.mjs');
