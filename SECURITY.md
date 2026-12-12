# Reporting and scope

[Report a vulnerability privately](https://github.com/Aero123421/tidal-kit/security/advisories/new) through GitHub. Include the version, OS, terminal, affected API and a minimal example using synthetic data. Omit tokens, private transcripts and personal files.

## Application responsibilities

- Choose a pixel budget for the target device. A Tidal Pixels surface is capped at 8,388,608 pixels. Its RGB data, blur workspace, encoded output and host copies can coexist. Keep native handle lifetimes exclusive. A context cannot validate foreign pointers.
- In automatic mode, SSH and multiplexer hints select the cell renderer. Explicit Kitty output assumes a compatible terminal. The presenter sends direct pixel data, owns a range of numeric image IDs and never asks the terminal to load a path.

- Keep untrusted text inside text widgets or the canvas API. Renderer-generated control sequences have a different role from display text. Avoid printing raw input or output from subprocesses directly to the terminal.
- Treat application code, callbacks, native libraries, Wasm modules and render trees as trusted. The renderer is not a sandbox. Use valid pointers and lengths with C and avoid concurrent mutations of a single context.
- Set application-specific resource limits. A terminal screen is limited to 1,048,576 cells. A batch is limited to 16,384 records and 1 MiB of text. The editor stores retained history and does not wipe buffers.
- The optional local model example sends requests to the selected loopback service. The model server's retention and network behavior are outside this kit. Logs can contain private content.

[日本語の利用上の注意](docs/SAFETY.md) · [検証範囲](docs/VERIFICATION.md)

These builds have no external audit or distribution signature. The bundled checksums can be used to detect damaged files. They do not authenticate the publisher.
