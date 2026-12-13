// Node's stream may block the event loop in write(2) before returning a
// backpressure flag. On Linux reopen the exact tty from procfs. A separate
// open file description keeps the parent's descriptor flags unchanged.
import { constants as C, fstatSync, closeSync, openSync, writeSync } from "node:fs";
import { setImmediate as yieldToInput, setTimeout as sleep } from "node:timers/promises";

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
      let offset=0, delay=1;
      while (offset<buf.length) {
        if (closed || performance.now() >= (restore ? limit : deadline)) {
          throw Object.assign(new Error("TTY drain timed out"),{code:"TIDAL_DRAIN_TIMEOUT"});
        }
        try {
          const n=writeSync(fd,buf,offset,Math.min(65536,buf.length-offset));
          if (!n) throw new Error("Terminal output closed");
          offset+=n;
          sent+=n;
          delay=1;
          if (sent>=65536) {
            sent=0;
            await yieldToInput();
          }
        } catch(error) {
          if (error.code==="EINTR") continue;
          if (error.code!=="EAGAIN" && error.code!=="EWOULDBLOCK") throw error;
          await sleep(delay);
          delay=Math.min(8,delay*2);
        }
      }
    },
    close() { if(!closed){closed=true;closeSync(fd);} },
  };
}
