use std::io::{self, Write};
use tidal_kit::{
    Align, Attrs, Axis, Button, Event, Hint, HintStyle, Key, MapMode, Modifiers, MouseKind,
    MousePixels, PaneMap, Rect, Slider, Style, StylePatch, Theme, Tidal,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stdout().lock();
    let mouse = |kind, x, y| Event::Mouse {
        kind,
        button: Button::Left,
        x,
        y,
        mods: Modifiers::default(),
    };
    let pixel = |x| {
        Some(MousePixels {
            x,
            y: 34,
            cell_width: 8,
            cell_height: 16,
        })
    };
    let press = mouse(MouseKind::Press, 5, 2);
    let pane = PaneMap::new(Rect::new(3, 1, 8, 4), 128, 32);
    let (x, y) = pane.pointer(press, pixel(44)).unwrap();
    let (cx, cy) = pane.project(x, y).unwrap();
    let (ex, ey) = pane.unproject_with_mode(11., 0., MapMode::Clamp).unwrap();
    assert_eq!(pane.unproject_with_mode(11., 2., MapMode::Inside), None);
    write!(out, "{x},{y},{cx},{cy},{},{}\0", ex.floor(), ey.floor())?;

    let mut ui = Tidal::new(12, 7)?;
    let mut h = Slider::with_page(100, 25, 15)?;
    let mut v = Slider::new(100, 25)?;
    let key = |key, shift| Event::Key {
        key,
        mods: Modifiers {
            shift,
            ..Default::default()
        },
    };
    for (rows, event, pixels) in [
        (false, key(Key::Right, true), None),
        (false, press, pixel(44)),
        (false, mouse(MouseKind::Move, 5, 2), pixel(47)),
        (false, key(Key::Escape, false), None),
        (true, mouse(MouseKind::Press, 1, 6), None),
        (true, mouse(MouseKind::Release, 1, 0), None),
    ] {
        let active = if rows { &mut v } else { &mut h };
        let effect = active.handle_with_pixels(event, pixels)?;
        write!(
            out,
            "{},{},{}\0",
            effect as u32,
            active.value(),
            u8::from(active.dragging())
        )?;
        h.draw(
            &mut ui,
            Rect::new(3, 2, 11, 1),
            Axis::Columns,
            !rows,
            Default::default(),
        )?;
        v.draw(
            &mut ui,
            Rect::new(1, 1, 1, 8),
            Axis::Rows,
            rows,
            Default::default(),
        )?;
        write!(out, "{}\0", ui.snapshot()?)?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
    }
    ui.present_inline(&mut out)?;
    out.write_all(&[0])?;
    out.write_all(ui.render_inline()?)?;
    out.write_all(&[0])?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    ui.clear(0x101820);
    let style = Style::new(0x90abc0, 0x101820).with(Attrs::DIM);
    ui.text(8, 2, "NEXT", style)?;
    let area = Rect::new(1, 1, 7, 4);
    let sub = Rect::new(1, 1, 20, 8);
    let mut parent = ui.view(area);
    let mut child = parent.view(sub);
    assert_eq!(child.text(0, 0, "A海e\u{301}B🌊", style)?, 5);
    child.text(2, 1, "👩‍💻x", style)?;
    write!(out, "{}\0", ui.snapshot()?)?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    ui.view(area).view(sub).restyle(
        Rect::new(2, 0, 8, 2),
        StylePatch {
            bg: Some(0x407080),
            opacity: 128,
            add: Attrs::UNDERLINE,
            remove: Attrs::DIM,
            ..Default::default()
        },
    )?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    ui.view(area).view(sub).restyle(
        Rect::new(1, 0, 1, 1),
        StylePatch {
            fg: Some(0xff0000),
            ..Default::default()
        },
    )?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    for high in [false, true] {
        let t = Theme::from_colors(0xfaf3e8, 0x414b60, 0xee7400, high)?;
        write!(
            out,
            "{},{},{},{},{},{}\0",
            t.bg, t.fg, t.muted, t.edge, t.accent, t.selected
        )?;
    }
    let bar = ui.hints(
        Rect::new(1, 5, 10, 1),
        &[
            Hint::new("Ctrl+E", "export"),
            Hint {
                key: "F2",
                label: "保存",
                compact: Some(""),
                priority: 3,
            },
            Hint {
                key: "?",
                label: "help",
                compact: Some(""),
                priority: 2,
            },
        ],
        HintStyle {
            gap: 1,
            alignment: Align::Right,
            pressed: Some(1),
            ..HintStyle::default()
        },
    )?;
    assert_eq!(
        [0, 1, 8, 9].map(|x| bar.hit(x)),
        [None, Some(1), None, Some(2)]
    );
    assert!(bar.spans()[2].compact);
    write!(out, "{}\0", ui.snapshot()?)?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    let layer = ui.capture_layer(Rect::new(2, 2, 6, 2))?;
    ui.clear(0x101820);
    ui.text(0, 1, "..海.....", style)?;
    ui.text(0, 4, "............", style)?;
    ui.draw_layer(Rect::new(3, 1, 6, 2), &layer, Default::default())?;
    ui.draw_layer(
        Rect::new(1, 4, 4, 2),
        &layer,
        tidal_kit::LayerOptions {
            source_x: 2,
            source_y: 0,
            skip_spaces: true,
        },
    )?;
    write!(out, "{}\0", ui.snapshot()?)?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    ui.clear(0x101820);
    let row = tidal_kit::FormRow {
        label: "名",
        message: "重複",
        status: tidal_kit::FormStatus::Invalid,
        min_input: 6,
        ..Default::default()
    };
    for (i, rect) in [Rect::new(2, 1, 10, 2), Rect::new(1, 4, 11, 2)]
        .into_iter()
        .enumerate()
    {
        let form = ui.form_row(rect, row, Theme::default())?;
        assert_eq!(form, tidal_kit::layout_form_row(rect.w, rect.h, row)?);
        assert_eq!(form.stacked, i == 0);
        ui.text(rect.x + form.input.x, rect.y + form.input.y, "Ada", style)?;
    }
    write!(out, "{}\0", ui.snapshot()?)?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;

    use tidal_kit::{DesignRole, DesignState, HintBarOptions, HintVariant, ThemePreset};
    ui.clear(0x101820);
    let mut strip = ui.view(Rect::new(1, 1, 10, 5));
    let harbor = Theme::preset(ThemePreset::Harbor)?;
    let actions = [
        Hint::new("e\u{301}", "編集"),
        Hint {
            compact: Some(""),
            ..Hint::new("海", "Go")
        },
        Hint::new("?", "Help"),
    ];
    let opts = HintBarOptions {
        variant: HintVariant::Toolbar,
        alignment: Align::Center,
        wrap: true,
        padding: Some(0),
        separator: Some("·"),
        theme: harbor,
        primary: Some(0),
        trailing: Some(1),
        surface: Some(Style::new(harbor.muted, harbor.bg).with(Attrs::REVERSE)),
        hovered: Some(0),
        selected: Some(1),
        pressed: Some(2),
        disabled: &[2],
        label: Some(Style::new(0xabcdef, 0x123456).with(Attrs::ITALIC)),
        divider: Some(harbor.style(DesignRole::Keycap, DesignState::FOCUSED)?),
        ..Default::default()
    };
    for area in [Rect::new(0, 0, 20, 4), Rect::new(0, 4, 20, 1)] {
        let layout = strip.hint_bar(area, &actions, opts)?;
        assert_eq!(layout.background, harbor.muted);
        for y in 0..area.h {
            for x in 0..10 {
                out.write_all(&[layout.hit(x, y).map_or(b'.', |i| b'0' + i as u8)])?;
            }
        }
        out.write_all(&[0])?;
    }
    for (y, caption) in [(0, "Play"), (6, "Pause")] {
        let items = [Hint::new("P", caption), Hint::new("Q", "")];
        let playback = HintBarOptions {
            reserve: &[7],
            ..Default::default()
        };
        let bar = ui.hint_bar(Rect::new(0, y, 12, 1), &items, playback)?;
        assert_eq!(bar.hit(6, 0), (y != 0).then_some(0));
        assert_eq!(bar.hit(9, 0), Some(1));
    }
    write!(out, "{}\0", ui.snapshot()?)?;
    ui.present(&mut out)?;
    out.write_all(&[0])?;
    Ok(())
}
