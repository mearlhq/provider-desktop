import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';

const isWindows = process.platform === 'win32';
const isLinux = process.platform === 'linux';
const helperFile = isWindows ? './desktop-helper.ps1' : isLinux ? './linux_helper.py' : './desktop-helper';
const helperPath = fileURLToPath(new URL(helperFile, import.meta.url));
const powershell = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
const python = existsSync('/usr/bin/python3') ? '/usr/bin/python3' : 'python3';
const command = isWindows ? powershell : isLinux ? python : helperPath;
const argumentsForHelper = isWindows
  ? ['-NoLogo', '-NoProfile', '-NonInteractive', '-Mta', '-ExecutionPolicy', 'RemoteSigned', '-File', helperPath]
  : isLinux ? ['-B', '-u', helperPath] : [];

export class HelperError extends Error {
  constructor(message: string, readonly precondition: boolean) { super(message); }
}

export class DesktopHelper {
  private readonly child = spawn(command, argumentsForHelper, {
    windowsHide: true, stdio: ['pipe', 'pipe', 'inherit'],
  });
  private pending = new Map<number, { resolve: (value: any) => void; reject: (error: Error) => void }>();
  private sequence = 0;
  private failure?: Error;

  constructor(onExit: () => void) {
    createInterface({ input: this.child.stdout }).on('line', line => {
      try {
        const { id, result, error, precondition } = JSON.parse(line);
        const request = this.pending.get(id);
        if (!request) return;
        this.pending.delete(id);
        if (typeof error === 'string') request.reject(new HelperError(error, precondition === true));
        else request.resolve(result);
      } catch {
        this.fail(new Error('The Desktop helper sent an invalid response.'));
        this.child.kill();
      }
    });
    this.child.once('error', error => this.fail(error));
    this.child.stdin.on('error', error => this.fail(error));
    this.child.once('close', () => {
      this.fail(new Error('The Desktop helper exited.'));
      onExit();
    });
  }

  private fail(error: Error) {
    this.failure ??= error;
    for (const request of this.pending.values()) request.reject(this.failure);
    this.pending.clear();
  }

  request<T>(command: string, params: object = {}, deadline = Date.now() + 20_000): Promise<T> {
    if (this.failure) return Promise.reject(this.failure);
    if (deadline <= Date.now()) return Promise.reject(new HelperError('The action deadline passed before dispatch.', true));
    const id = ++this.sequence;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new HelperError('The Desktop helper did not confirm the request before its deadline.', false));
      }, deadline - Date.now());
      this.pending.set(id, {
        resolve: value => { clearTimeout(timer); resolve(value); },
        reject: error => { clearTimeout(timer); reject(error); },
      });
      this.child.stdin.write(JSON.stringify({ id, command, params, deadline }) + '\n');
    });
  }

  stop() { this.child.stdin.end(); }
}
