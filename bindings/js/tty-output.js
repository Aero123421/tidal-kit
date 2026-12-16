// Node's stream may block the event loop in write(2) before returning a
// backpressure flag. On Linux reopen the exact tty from procfs. A separate
// open file description keeps the parent's descriptor flags unchanged.
import { constants as C, fstatSync, closeSync, openSync, readFileSync, readSync, writeSync } from "node:fs";
import { Writable } from "node:stream";
import { setImmediate as yieldToInput, setTimeout as sleep } from "node:timers/promises";
import { ReadStream } from "node:tty";
import { isMainThread } from "node:worker_threads";

// Node calls the failed write's callback before emitting 'error'. Destruction
// can defer that event past the session's cleanup, even after a timeout.
// Cover only that emission, without retaining the session or ending the stream.
function guardWriteError(stream) {
  if (!stream.errored || stream.destroyed) return;
  const release = () => stream.off("error", release).off("close", release);
  stream.once("error", release).once("close", release);
}

// A true return from write() only means the buffer has room. A wrapped
// terminal may still be flushing the frame when the user asks to stop.
export function streamOutput(stream) {
  if (!(stream instanceof Writable)) return;
  const pending = new Set();
  let timer;
  return {
    write(chunk, restore = false) {
      return new Promise((resolve, reject) => {
        pending.add(reject);
        if (restore) timer = setTimeout(() => reject(new Error("Terminal stream reset timed out")), 350);
        try {
          stream.write(chunk, error => {
            pending.delete(reject);
            if (!error) return resolve();
            guardWriteError(stream);
            reject(error);
          });
        } catch (error) {
          pending.delete(reject);
          reject(error);
        }
      });
    },
    close() {
      clearTimeout(timer);
      // Release any abandoned frame or overlay even if its callback never runs.
      for (const reject of pending) reject(new Error("Terminal output closed"));
      pending.clear();
    },
  };
}

// Node has no tcgetpgrp. Linux reports the controlling tty and its current
// foreground group in the same /proc record as our process group.
export function jobTerminal(host, stdout) {
  const { stdin } = host;
  if (host !== process || host.platform !== "linux" || !isMainThread ||
      stdin.fd !== 0 || !stdin.isTTY || !stdout.isTTY || typeof stdout._refreshSize !== "function" ||
      stdin.isRaw || stdin.readableFlowing || stdin.readableLength ||
      stdin.listenerCount("data") || stdin.listenerCount("readable") ||
      host.listenerCount("SIGTSTP") || host.listenerCount("SIGCONT"))
    throw new Error("jobControl requires exclusive Linux terminal and job signal ownership");

  function foreground() {
    const stat = readFileSync("/proc/self/stat", "utf8");
    // comm can contain spaces, newlines and even closing parentheses.
    const fields = stat.slice(stat.lastIndexOf(")") + 2).split(" ");
    const device = BigInt.asUintN(32, BigInt(fields[4]));
    for (const fd of [stdin.fd, stdout.fd]) {
      const s = fstatSync(fd, { bigint: true });
      // 5:0 is /dev/tty, an alias for this process's controlling terminal.
      if (!device || !s.isCharacterDevice() || (s.rdev !== device && s.rdev !== 0x500n))
        throw new Error("jobControl requires both streams on the controlling terminal");
    }
    return Number(fields[2]) > 0 && fields[2] === fields[5];
  }
  if (!foreground()) throw new Error("jobControl requires a foreground process group");

  // libuv may try another terminal reset at process exit, even after
  // setRawMode(false). Closing a private stream after restoration prevents
  // that background tcsetattr (SIGTTOU) without ever closing the host's fd.
  const openInput = () => openSync("/proc/self/fd/0", C.O_RDONLY | C.O_NONBLOCK | C.O_NOCTTY);
  function stream() {
    const fd = openInput();
    try {
      if (fd < 3) throw new Error("jobControl requires open standard descriptors");
      return new ReadStream(fd);
    } catch (error) { closeSync(fd); throw error; }
  }

  async function suspend(stopped) {
    if (!foreground() || host.listenerCount("SIGTSTP") !== 1 || host.listenerCount("SIGCONT"))
      throw new Error("Lost Linux job control ownership");
    // Only stop this process. A shell can resume it with bg before fg.
    // Let pending shutdown signals run before touching any terminal modes.
    process.kill(process.pid, "SIGSTOP");
    await yieldToInput();
    await yieldToInput();
    while (!stopped() && !foreground()) await sleep(100);
    // getWindowSize() reads cached columns/rows. Linux sent SIGWINCH to
    // the shell, so use Node's resize hook without signalling other listeners.
    if (!stopped()) stdout._refreshSize();
  }

  function discardInput() {
    // Only after the shell gave us the terminal back. Never set O_NONBLOCK
    // on the file description we share with the parent.
    const fd = openInput();
    try {
      const bytes = Buffer.allocUnsafe(4096);
      for (let i = 0; i < 16; i++) {
        if (!readSync(fd, bytes)) return;
      }
      throw new Error("Terminal input did not settle on resume");
    } catch (error) {
      if (error.code !== "EAGAIN" && error.code !== "EWOULDBLOCK") throw error;
    } finally { closeSync(fd); }
  }
  return { stream, suspend, discardInput, foreground };
}

export function ttyOutput(host, policy, stdout) {
  const source = stdout.fd;
  if (policy === "stream" || host !== process || host.platform !== "linux" ||
      (source !== 1 && source !== 2) || !stdout.isTTY || stdout.writableLength) return;
  let fd;
  try {
    const st = fstatSync(source,{bigint:true});
    if (!st.isCharacterDevice()) return;
    fd = openSync("/proc/self/fd/" + source, C.O_WRONLY | C.O_NONBLOCK | C.O_NOCTTY);
    const out = fstatSync(fd,{bigint:true});
    if (!out.isCharacterDevice() || st.dev!==out.dev || st.rdev!==out.rdev || st.ino!==out.ino)
      throw new Error("Not the same output");
  } catch {
    if (fd !== undefined) closeSync(fd);
    return;
  }
  let deadline = Infinity, sent = 0, closed = false;
  return {
    finish() { deadline=Math.min(deadline,performance.now()+260); },
    async write(chunk, restore = false) {
      const buf=typeof chunk==="string" ? Buffer.from(chunk) : chunk;
      const limit=restore ? performance.now()+55 : Infinity;
      let offset=0, delay=0;
      while (offset<buf.length) {
        if (closed || performance.now() >= (restore ? limit : deadline)) {
          throw Object.assign(new Error("TTY drain timed out"),{code:"TIDAL_DRAIN_TIMEOUT"});
        }
        try {
          const n=writeSync(fd,buf,offset,Math.min(65536,buf.length-offset));
          if (!n) throw new Error("Terminal output closed");
          offset+=n;
          sent+=n;
          delay=0;
          if (sent>=65536) {
            sent=0;
            await yieldToInput();
          }
        } catch(error) {
          if (error.code==="EINTR") continue;
          if (error.code!=="EAGAIN" && error.code!=="EWOULDBLOCK") throw error;
          // A fast reader often drains a full PTY in one poll turn. Give
          // stdin that turn before paying a timer tick per image packet.
          // A stalled reader still backs off until the next successful write.
          if (delay === 0) await yieldToInput();
          else await sleep(delay);
          delay=delay === 0 ? 1 : Math.min(8,delay*2);
        }
      }
    },
    close() { if(!closed){closed=true;closeSync(fd);} },
  };
}
