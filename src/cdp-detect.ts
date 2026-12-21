import { execFile } from 'node:child_process';
import { promisify } from 'node:util';

const exec = promisify(execFile);

export interface DetectedCdp {
  port: number;
  browser?: string;
  webSocketDebuggerUrl?: string;
}

export function extractCdpPortFromArgs(commandLine: string): number | undefined {
  const match = /--remote-debugging-port(?:=|\s+)(\d{1,5})\b/.exec(commandLine);
  if (!match) return undefined;
  const port = Number(match[1]);
  return Number.isSafeInteger(port) && port >= 1 && port <= 65_535 ? port : undefined;
}

export async function probeCdpPort(port: number): Promise<DetectedCdp | undefined> {
  if (!Number.isSafeInteger(port) || port < 1 || port > 65_535) return undefined;
  try {
    const response = await fetch(`http://127.0.0.1:${port}/json/version`, {
      redirect: 'error',
      signal: AbortSignal.timeout(800),
    });
    if (!response.ok) {
      await response.body?.cancel();
      return undefined;
    }
    const json = await response.json() as { Browser?: string; webSocketDebuggerUrl?: string };
    return {
      port,
      browser: typeof json.Browser === 'string' ? json.Browser : undefined,
      webSocketDebuggerUrl: typeof json.webSocketDebuggerUrl === 'string' ? json.webSocketDebuggerUrl : undefined,
    };
  } catch {
    return undefined;
  }
}

export async function detectProcessCdp(pid: number, explicitPort?: number): Promise<DetectedCdp | undefined> {
  if (explicitPort !== undefined) {
    return probeCdpPort(explicitPort);
  }
  if (!Number.isSafeInteger(pid) || pid <= 0) return undefined;
  let args = '';
  try {
    if (process.platform === 'win32') {
      const { stdout } = await exec('powershell.exe', [
        '-NoLogo', '-NoProfile', '-NonInteractive', '-Command',
        `(Get-CimInstance Win32_Process -Filter "ProcessId=${pid}").CommandLine`,
      ], { timeout: 2000, windowsHide: true });
      args = stdout;
    } else {
      const { stdout } = await exec('ps', ['-p', String(pid), '-o', 'args='], { timeout: 1500 });
      args = stdout;
    }
  } catch {
    return undefined;
  }
  const port = extractCdpPortFromArgs(args);
  if (!port) return undefined;
  return probeCdpPort(port);
}
