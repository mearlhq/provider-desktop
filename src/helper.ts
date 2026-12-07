import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

export class HelperError extends Error {
  constructor(message: string, readonly precondition: boolean) { super(message); }
}

export class DesktopHelper {
  private readonly child = spawn(fileURLToPath(new URL('./desktop-helper', import.meta.url)), [], {
    stdio: ['pipe', 'pipe', 'inherit'],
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
        this.fail(new Error('The macOS helper sent an invalid response.'));
        this.child.kill();
      }
    });
    this.child.once('error', error => this.fail(error));
    this.child.stdin.on('error', error => this.fail(error));
    this.child.once('close', () => {
      this.fail(new Error('The macOS helper exited.'));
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
        reject(new HelperError('The macOS helper did not confirm the request before its deadline.', false));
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
