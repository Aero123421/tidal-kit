use std::io::{self, Write};
use tidal_kit::{
    Axis, Button, Event, Key, MapMode, Modifiers, MouseKind, MousePixels, PaneMap, Rect, Slider,
    Tidal,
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
    Ok(())
}
