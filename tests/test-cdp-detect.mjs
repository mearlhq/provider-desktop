import assert from 'node:assert/strict';
import http from 'node:http';
import { extractCdpPortFromArgs, probeCdpPort } from '../dist/cdp-detect.js';

assert.equal(extractCdpPortFromArgs('/Applications/Code.app/Contents/MacOS/Electron --remote-debugging-port=9222 --foo'), 9222);
assert.equal(extractCdpPortFromArgs('slack --remote-debugging-port 9333'), 9333);
assert.equal(extractCdpPortFromArgs('chrome --remote-debugging-port=0'), undefined);
assert.equal(extractCdpPortFromArgs('notepad.exe'), undefined);

const server = http.createServer((req, res) => {
  res.setHeader('Content-Type', 'application/json');
  if (req.url === '/json/version') {
    res.end(JSON.stringify({ Browser: 'Electron/33.0.0', webSocketDebuggerUrl: 'ws://127.0.0.1:1/devtools/browser/test' }));
    return;
  }
  res.statusCode = 404;
  res.end('{}');
});

await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
const { port } = server.address();
try {
  const probed = await probeCdpPort(port);
  assert.equal(probed?.port, port);
  assert.equal(probed?.browser, 'Electron/33.0.0');
} finally {
  server.close();
}

console.log('test-cdp-detect.mjs: OK');
