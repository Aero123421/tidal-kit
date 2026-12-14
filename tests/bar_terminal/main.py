from tidal import Action, App, Hint, HintBarOptions, KeyEvent, PixelSurface, Theme

state = ""


def draw(ui):
    ui.clear()
    label = "保存" if state == "u" else "Save"
    items = [Hint("S", label), Hint("?", "Help")]
    opts = HintBarOptions(variant="segmented", primary=0, trailing=1, pressed=1)
    bar = pixels.present_hint_bar(ui, 2, 1, ui.width - 4, 1, items, opts)
    assert bar.shown == 2 and label in ui.snapshot()
    assert bar.background == Theme().selected
    assert bar.hit(ui.width - 5, 0) == 1
    if state == "m":
        ui.text(24, 1, "Menu")


def event(e):
    global state
    if isinstance(e, KeyEvent):
        state = e.text
        return Action.REDRAW


with PixelSurface(1, 1) as pixels, App(images="kitty") as app:
    app.run(draw, event)
