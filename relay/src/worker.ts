// A long-lived Python helper process that keeps models loaded between requests
// (speech/speech_worker.py: Parakeet speech to text and Kokoro text to speech).
//
// Protocol, one JSON object per line:
//   stdout, once loaded:  {"ready": true, ...}
//   stdin, per request:   {"id": 1, ...payload}
//   stdout, per request:  {"id": 1, ...result}  or  {"id": 1, "error": "..."}
// Requests are answered in order. Lines that aren't JSON are ignored. If the
// process dies, pending requests fail and it is restarted with a back-off.

import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { existsSync } from "node:fs";
import { createInterface } from "node:readline";

/** The relay's environment minus its secrets, for child processes (Python, ffmpeg, whisper). */
export function childEnv(extra: Record<string, string> = {}): NodeJS.ProcessEnv {
  const { ANTHROPIC_API_KEY: _key, PIP_SECRET: _secret, MUSE_SECRET: _legacySecret, ...rest } = process.env;
  return { ...rest, ...extra };
}

export interface WorkerOptions {
  /** Short label for logs, e.g. "stt parakeet". */
  name: string;
  python: string;
  script: string;
  env?: Record<string, string>;
  /** Per-request timeout; a stuck worker is killed and restarted. */
  timeoutMs?: number;
  log?: (msg: string) => void;
  /** Runs once after each (re)start, e.g. a first request that compiles kernels. */
  warmUp?: (worker: PythonWorker) => Promise<void>;
}

/** The worker isn't set up or isn't running. */
export class WorkerUnavailableError extends Error {}
/** The worker ran but this request failed (or timed out). */
export class WorkerFailedError extends Error {}

type Reply = Record<string, unknown>;

interface Pending {
  resolve: (reply: Reply) => void;
  reject: (err: Error) => void;
}

export class PythonWorker {
  private child: ChildProcessWithoutNullStreams | null = null;
  private ready: Promise<void> | null = null;
  private closed = false;
  private failures = 0;
  private nextId = 1;
  private readonly pending = new Map<number, Pending>();
  private readonly log: (msg: string) => void;
  private readonly opts: WorkerOptions;

  constructor(opts: WorkerOptions) {
    this.opts = opts;
    this.log = opts.log ?? (() => {});
  }

  /** True once a start has been attempted and not failed. */
  get started(): boolean {
    return this.ready !== null;
  }

  /** Starts the process (once) and resolves when it is loaded and warmed up. */
  ensureReady(): Promise<void> {
    if (this.closed) return Promise.reject(new WorkerUnavailableError(`${this.opts.name} is shut down`));
    if (!this.ready) {
      const ready = this.start().then(async () => {
        if (!this.opts.warmUp) return;
        const t = Date.now();
        await this.opts.warmUp(this);
        this.log(`${this.opts.name}: warmed up in ${Date.now() - t}ms`);
      });
      this.ready = ready;
      ready.catch(() => {
        if (this.ready === ready) this.ready = null;
      });
    }
    return this.ready;
  }

  /** Sends one request to the running process (call `ensureReady` first). */
  request(payload: Record<string, unknown>, signal?: AbortSignal): Promise<Reply> {
    return new Promise((resolve, reject) => {
      const proc = this.child;
      if (!proc) {
        reject(new WorkerFailedError(`${this.opts.name} is not running`));
        return;
      }
      const id = this.nextId++;
      const cleanup = () => {
        clearTimeout(timer);
        signal?.removeEventListener("abort", onAbort);
      };
      const onAbort = () => {
        this.pending.delete(id);
        cleanup();
        reject(signal?.reason ?? new Error("aborted"));
      };
      const timer = setTimeout(() => {
        this.pending.delete(id);
        cleanup();
        reject(new WorkerFailedError(`${this.opts.name} timed out`));
        proc.kill(); // restarted by the exit handler
      }, this.opts.timeoutMs ?? 15_000);
      this.pending.set(id, {
        resolve: (reply) => {
          cleanup();
          resolve(reply);
        },
        reject: (err) => {
          cleanup();
          reject(err);
        },
      });
      if (signal?.aborted) return onAbort();
      signal?.addEventListener("abort", onAbort, { once: true });
      proc.stdin.write(`${JSON.stringify({ ...payload, id })}\n`);
    });
  }

  close(): void {
    this.closed = true;
    this.failAll(new WorkerUnavailableError(`${this.opts.name} is shut down`));
    this.child?.kill();
  }

  private failAll(err: Error): void {
    for (const p of this.pending.values()) p.reject(err);
    this.pending.clear();
  }

  private start(): Promise<void> {
    const { name, python, script } = this.opts;
    if (!existsSync(python)) return Promise.reject(new WorkerUnavailableError(`${name}: Python not found at ${python}`));
    const started = Date.now();
    const proc = spawn(python, [script], {
      env: childEnv({ ...this.opts.env, HF_HUB_DISABLE_PROGRESS_BARS: "1", PYTHONUNBUFFERED: "1" }),
      stdio: ["pipe", "pipe", "pipe"],
    });
    this.child = proc;
    // A write racing the process's exit must not crash the relay; the exit handler reports it.
    proc.stdin.on("error", () => {});
    let lastStderr = "";
    createInterface({ input: proc.stderr }).on("line", (line) => {
      if (line.trim()) lastStderr = line.trim().slice(0, 300);
    });

    return new Promise<void>((resolve, reject) => {
      createInterface({ input: proc.stdout }).on("line", (line) => {
        let msg: Reply;
        try {
          msg = JSON.parse(line) as Reply;
        } catch {
          return; // library chatter
        }
        if (!msg || typeof msg !== "object") return;
        if (msg.ready === true) {
          this.failures = 0;
          this.log(`${name}: model loaded in ${Date.now() - started}ms`);
          resolve();
          return;
        }
        if (typeof msg.id !== "number") return;
        const p = this.pending.get(msg.id);
        if (!p) return; // the caller gave up already
        this.pending.delete(msg.id);
        if (typeof msg.error === "string") p.reject(new WorkerFailedError(`${name}: ${msg.error}`));
        else p.resolve(msg);
      });
      proc.on("error", (err) => reject(new WorkerUnavailableError(`${name} failed to start: ${err.message}`)));
      proc.on("exit", (code, sig) => {
        const why = `${name} exited (${sig ?? code})${lastStderr ? `: ${lastStderr}` : ""}`;
        if (this.child === proc) this.child = null;
        reject(new WorkerUnavailableError(why)); // no-op once resolved
        this.failAll(new WorkerFailedError(why));
        if (this.closed) return;
        this.log(why);
        this.ready = null;
        this.failures += 1;
        if (this.failures <= 5) {
          const delay = Math.min(30_000, 1000 * 2 ** this.failures);
          setTimeout(() => {
            if (!this.closed && !this.ready) this.ensureReady().catch(() => {});
          }, delay).unref();
        }
      });
    });
  }
}
