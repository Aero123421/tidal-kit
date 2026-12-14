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
const options = { mouse: true, hover: true, focus: true, maxRedrawFps: 10, fps: 0 };
if (pixels) Object.assign(options, {
  mode: "rgb", images: "kitty", measureCells: true, mousePixels: "zero-based",
});
function preview(cell) {
  return (ui, bounds) => {
    const box = { ...bounds, width: 4, height: 2, fit: "stretch" };
    const target = ui.measureImage(box);
    if (target.kind !== (cell ? "measured" : "estimated") ||
        target.width !== 4 * (cell?.width ?? 8) || target.height !== 2 * (cell?.height ?? 16))
      throw Error("component frame and image target disagree");
    const rgb = new Uint8Array(target.width * target.height * 3).fill(100);
    ui.drawRGB(target.width, target.height, rgb, box);
  };
}
const buttonProps = {
  id: "open", capturePointer: true,
  onActivate() { events.push("open"); },
  onPointerCancel() { events.push("cancel"); },
  onEvent(e) {
    if (e.kind === "move" && e.button === "none") { events.push("hover"); return true; }
    if (e.type === "mouse" && e.button === "left")
      events.push(e.pixel ? [e.kind, e.x, e.y, e.pixel.x, e.pixel.y] : e.kind);
  },
};
function listen(update) {
  return e => {
    if (e.type === "key") events.push(e.code === "enter" ? editor.value : e.text);
    if (e.type === "paste") events.push(e.text);
    if (e.type === "focus") events.push(e.focused);
    if (e.type === "mouse" && e.button === "wheel_down") events.push("wheel");
    if (e.type === "mouse" && e.kind === "move" && e.button === "none") {
      update(e.pixel ? "Pixel" + e.pixel.x + "/" + e.x : "Pointer" + e.x);
    }
  };
}
"""
react = """
import { createElement as h, useState } from "react";
import { App, Column, Text, Button, View, useFrame, useInput } from "tidal-kit-react";
function Demo() {
  const [label, update] = useState("Ready");
  const cell = useFrame().cellPixels;
  useInput(listen(update));
  return h(Column, {}, h(Text, {}, label), h(Button, buttonProps, "Open"),
    h(View, { painter: editor, id: "field", height: 1 }),
    pixels && h(View, { painter: preview(cell), height: 2 }));
}
await App.render(h(Demo), options);
"""
solid = """
import { render, column, text, button, view, createSignal } from "tidal-kit-solid";
await render(({ onInput, frame }) => {
  const [label, update] = createSignal("Ready");
  onInput(listen(update));
  return () => column({}, text(label()), button("Open", buttonProps),
    view(editor, { id: "field", height: 1 }),
    ...(pixels ? [view(preview(frame().cellPixels), { height: 2 })] : []));
}, options);
"""


def test(name, script, pixels=False):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 10, 40, 0, 0))
    before = termios.tcgetattr(slave)
    program = "const pixels = " + json.dumps(pixels) + ";" + common + script + "\nconsole.error(JSON.stringify(events));"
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
        if pixels:
            wait(b"\x1b[16t")
            os.write(master, b"\x1b[6;21;10t")
            wait(b"\x1b[?1016$p")
            os.write(master, b"\x1b[?1016;2$y")
            wait(b"\x1b[?1016h\x1b[?1016$p")
            os.write(master, b"\x1b[?1016;1$y")
            wait(b"s=40,v=42,")
            os.write(master, b"\x1b[<35;84;10M")
            wait(b"Pixel84/8")
            os.write(master, b"\x1b[<0;19;23M\x1b[<32;326;153M\x1b[<0;326;153m")
        else:
            wait(b"Ready")
            assert b"\x1b[?1006h\x1b[?1003h" in data
            hover = b"\x1b[<35;4;1M"
            os.write(master, hover * 80 + b"\x1b[<35;9;1M")
            wait(b"Pointer8")
            # A reactive hover update must not invalidate the current focus map
            # before the following real input. Drag outside the one-line button.
            # The second gesture loses its release. Cancel it before hit-testing
            # the hover, even when the late up arrives in this same read.
            actions = [b"a\r", b"\x1b[200~paste\x1b[201~", b"\x1b[<65;1;1M",
                       b"\x1b[O", b"\x1b[I", b"\x1b[<0;2;2M\x1b[<32;33;8M\x1b[<0;33;8m",
                       b"\x1b[<0;2;2M\x1b[<35;3;2M\x1b[<0;3;2m", b"\tabc" + "海".encode() + b"\r"]
            packet = b"".join(hover + action for action in actions)
            assert os.write(master, packet) == len(packet)
            wait("abc海".encode())
        os.write(master, b"\x03")
        wait(b"\x1b[?1049l")
        assert child.wait(timeout=3) == 0
        assert b"\x1b[?1003l\x1b[?1006l" in data
        assert b"\x1b[?1002" not in data
        seen = json.loads(child.stderr.read())
        if pixels:
            assert b"\x1b[?1016l" in data
            assert seen == [["press", 1, 1, 19, 23], "open", ["move", 32, 7, 326, 153],
                            ["release", 32, 7, 326, 153]], seen
        else:
            assert b"\x1b[?1016" not in data and b"\x1b[16t" not in data
            assert seen == ["a", "open", "paste", "wheel", False, True,
                            "press", "open", "move", "release",
                            "press", "open", "cancel", "hover", "abc海"], seen
        assert termios.tcgetattr(slave) == before
        print("PASS", name, "measured image and pixel pointer" if pixels else "cell hover and input", "with teardown")
    finally:
        if child.poll() is None:
            child.kill()
        child.wait()
        child.stderr.close()
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    for name, script in (("React", react), ("Solid", solid)):
        test(name, script)
        test(name, script, pixels=True)
