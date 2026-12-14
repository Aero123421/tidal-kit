// Consumer checks for the packed adapters under strict, exact optionals.
import type { DesignSystem, DesignSystemOptions, Tidal, ViewRecorder } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { TestScreen } from "tidal-kit/testing";
import { Box, Text, View, useApp, createRoot, render as react } from "tidal-kit-react";
import { box, text, view, mount, render as solid, type Setup } from "tidal-kit-solid";

declare const ui: Tidal;
const line = new LineEditor();
const draft = ui.textArea();
const custom = { draw() {}, handle() { return true; } };

<View painter={line} id="search" />;
<View painter={draft} focusable={false} />;
<View painter={custom} id="link" pointerOnly />;
<View painter={(screen, cell) => screen.text(cell.x, cell.y, "海")} />;
<View painter={{ draw(screen, cell) { screen.text(cell.x, cell.y, "海"); } }} />;
// @ts-expect-error An interactive line editor needs an id.
<View painter={line} />;
// @ts-expect-error A multiline editor defaults to focusable.
<View painter={draft} />;
// @ts-expect-error The same rule applies to custom controllers.
<View painter={custom} />;
// @ts-expect-error A pointer-only action still needs an id.
<View painter={() => {}} focusable={false} pointerOnly />;
// @ts-expect-error An explicitly focusable painter needs an id.
<View painter={() => {}} focusable />;
// @ts-expect-error Solid shares the core view overloads.
view(line);

export function Field() {
  const { ui, focus } = useApp();
  return <View id="q" painter={line} width={focus.bounds("q")?.width ?? ui.width} />;
}
export const setup: Setup = ({ ui, focus }) => () =>
  view(line, { id: "q", width: focus.bounds("q")?.width ?? ui.width });
await TestScreen.create({ draw() {}, onDispose(screen) { screen.measure("海"); } });

const options: DesignSystemOptions = { styles: { title: { fg: 0xabcdef } } };
const system: DesignSystem = ui.designSystem(options);
<Box system={system} title="Editor">
  <Text part="title">Name</Text>
  <View painter={line} id="name" />
  <View painter={(screen, cell) => screen.text(cell.x, cell.y, "Ready", cell.system?.style("success"))} />
</Box>;
ui.draw(box({ system: options, title: "Editor" }, text("Name", { part: "title" }), view(line, { id: "name" })));
ui.draw(text("Ready", { part: "success" }), { system });
// @ts-expect-error Semantic role names are checked by the core and both adapters.
<Text part="notAPart">Unknown</Text>;
// @ts-expect-error A system does not make an interactive editor anonymous.
view(line, { system });

declare const recorder: ViewRecorder;
createRoot(ui, { recorder });
mount(ui, setup, { recorder });
void react(<Field />, { recorder });
void solid(setup, { recorder });
// @ts-expect-error The recorder must match the core's draw options.
mount(ui, setup, { recorder: true });
