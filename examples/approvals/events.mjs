// Frame bytes before decoding. A partial UTF-8 sequence or JSON object is
// never actionable, and an unterminated line cannot grow without bound.
export async function readEvents(input, review, redraw = () => {}) {
  const line = Buffer.alloc(131072);
  const decoder = new TextDecoder("utf-8", { fatal:true });
  let used = 0, number = 1;
  for await (const chunk of input) {
    let start = 0;
    while (start < chunk.length) {
      const lf = chunk.indexOf(10, start);
      const end = lf < 0 ? chunk.length : lf;
      if (used + end-start > line.length) throw Error("Line too long at " + number);
      used += chunk.copy(line, used, start, end);
      if (lf < 0) break;
      try {
        review.accept(JSON.parse(decoder.decode(line.subarray(0, used))));
      } catch {
        throw Error("Invalid or conflicting event at line " + number);
      }
      number++;
      used = 0;
      start = lf+1;
    }
    redraw();
  }
  if (used) throw Error("Missing newline at line " + number);
  review.ended = true;
  redraw();
}
