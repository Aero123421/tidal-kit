"""Run the packed Node adapters in a private PTY, including input between frames."""
import fcntl
import json
import os
import pty
import select
import struct
import subprocess
import termios
import time


common = """
import { LineEditor } from "tidal-kit/line-editor";
const events = [];
const editor = new LineEditor();
const options = { mouse: true, hover: true, focus: true, maxRedrawFps: 10 };
const buttonProps = {
  id: "open", capturePointer: true,
  onActivate() { events.push("open"); },
  onEvent(e) {
    if (e.type === "mouse" && e.button === "left") events.push(e.kind);
  },
};
function listen(update) {
  return e => {
    if (e.type === "key") events.push(e.code === "enter" ? editor.value : e.text);
    if (e.type === "paste") events.push(e.text);
    if (e.type === "focus") events.push(e.focused);
    if (e.type === "mouse" && e.button === "wheel_down") events.push("wheel");
    if (e.type === "mouse" && e.kind === "move" && e.button === "none") {
      update("Pointer" + e.x);
    }
  };
}
"""
react = """
import { createElement as h, useState } from "react";
import { App, Column, Text, Button, View, useInput } from "tidal-kit-react";
function Demo() {
  const [label, update] = useState("Ready");
  useInput(listen(update));
  return h(Column, {}, h(Text, {}, label), h(Button, buttonProps, "Open"),
    h(View, { painter: editor, id: "field", height: 1 }));
}
await App.render(h(Demo), options);
"""
solid = """
import { render, column, text, button, view, createSignal } from "tidal-kit-solid";
await render(({ onInput }) => {
  const [label, update] = createSignal("Ready");
  onInput(listen(update));
  return () => column({}, text(label()), button("Open", buttonProps),
    view(editor, { id: "field", height: 1 }));
}, options);
"""


def test(name, script):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 10, 40, 0, 0))
    before = termios.tcgetattr(slave)
    program = common + script + "\nconsole.error(JSON.stringify(events));"
    child = subprocess.Popen(["node", "--input-type=module", "-e", program],
                             stdin=slave, stdout=slave, stderr=subprocess.PIPE)
    data = bytearray()

    def wait(marker):
        deadline = time.monotonic() + 5
        while marker not in data:
            if select.select([master], [], [], .1)[0]:
                data.extend(os.read(master, 65536))
            elif child.poll() is not None or time.monotonic() > deadline:
                raise AssertionError((name, marker, data[-200:], child.stderr.read() if child.poll() is not None else None))

    try:
        wait(b"Ready")
        assert b"\x1b[?1006h\x1b[?1003h" in data
        hover = b"\x1b[<35;4;1M"
        os.write(master, hover * 80 + b"\x1b[<35;9;1M")
        wait(b"Pointer8")
        # A reactive hover update must not invalidate the current focus map
        # before the following real input. Drag outside the one-line button.
        actions = [b"a\r", b"\x1b[200~paste\x1b[201~", b"\x1b[<65;1;1M",
                   b"\x1b[O", b"\x1b[I", b"\x1b[<0;2;2M", b"\x1b[<32;33;8M",
                   b"\x1b[<0;33;8m", b"\tabc" + "海".encode() + b"\r"]
        packet = b"".join(hover + action for action in actions)
        assert os.write(master, packet) == len(packet)
        wait("abc海".encode())
        os.write(master, b"\x03")
        wait(b"\x1b[?1049l")
        assert child.wait(timeout=3) == 0
        assert b"\x1b[?1003l\x1b[?1006l" in data
        assert b"\x1b[?1002" not in data and b"\x1b[?1016" not in data
        seen = json.loads(child.stderr.read())
        assert seen == ["a", "open", "paste", "wheel", False, True,
                        "press", "open", "move", "release", "abc海"], seen
        assert termios.tcgetattr(slave) == before
        print("PASS", name, "hover, keys, paste, wheel, focus, capture, typing and teardown")
    finally:
        if child.poll() is None:
            child.kill()
        child.wait()
        child.stderr.close()
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    test("React", react)
    test("Solid", solid)
