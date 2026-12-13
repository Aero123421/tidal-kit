use std::{
    f32::{INFINITY as INF, NAN},
    io::{self, Write},
};
use tidal_kit::{
    Brush, Button, Event, Key, Modifiers, MouseKind, MousePixels, Rect, Tidal, TraceOptions,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stdout().lock();
    let mut ui = Tidal::new(12, 6)?;
    let sparse = ui.trace(
        Rect::new(1, 1, 9, 2),
        &[0., 7., NAN, -1., 1.],
        TraceOptions {
            extent: Some((0., 7.)),
            highlight: Some(2..3),
            ..Default::default()
        },
    )?;
    let data = [
        0., 1., 7., 2., NAN, 4., 4., INF, 3., 6., 7., 3., 1., 2., -INF, 6., 5., 4., 2., 0., 7., 4.,
        5., 2., 1., 1., 3., 6., 7., NAN, 4., 0.,
    ];
    let mut b = Brush::default();
    let lane = Rect::new(4, 4, 11, 4);
    let p = b.draw(&mut ui, lane, &data, Default::default())?;
    assert_eq!((p.area, p.count), (Rect::new(4, 4, 8, 2), 32));
    assert_eq!(p.extent(), Some((0., 7.)));
    assert_eq!(p.value_at(4), Some(5.5));
    assert_eq!(p.value_at_dot(16), Some(7.));
    let gap = sparse.band(2).unwrap();
    let (x, y) = sparse.dot(1, 7.).unwrap();
    let cell = p.at(6, 4).unwrap();
    let dot = p.dot_at(13, 16).unwrap();
    let (px, py) = p.dot(10, data[10]).unwrap();
    write!(
        out,
        "{},{},{x},{y},{},{},{},{},{px},{py}\0",
        gap.x, gap.w, cell.start, cell.end, dot.start, dot.end
    )?;

    let mouse = |kind, x, y| Event::Mouse {
        kind,
        button: Button::Left,
        x,
        y,
        mods: Modifiers::default(),
    };
    let pixel = |x, y| {
        Some(MousePixels {
            x,
            y,
            cell_width: 10,
            cell_height: 16,
        })
    };
    let key = |key, shift| Event::Key {
        key,
        mods: Modifiers {
            shift,
            ..Default::default()
        },
    };
    for (event, pixels) in [
        (mouse(MouseKind::Press, 6, 4), pixel(65, 64)),
        (mouse(MouseKind::Move, 8, 2), pixel(80, 32)),
        (mouse(MouseKind::Release, 4, 4), pixel(40, 64)),
        (key(Key::End, true), None),
        (mouse(MouseKind::Press, 5, 4), None),
        (key(Key::Escape, false), None),
    ] {
        let effect = b.handle_with_pixels(event, pixels)?;
        let plot = b.draw(&mut ui, lane, &data, Default::default())?;
        let r = b.range().unwrap();
        let band = plot.selection(r.clone()).unwrap();
        write!(
            out,
            "{},{},{},{},{},{},{}\0{}\0",
            effect as u32,
            r.start,
            r.end,
            b.cursor().unwrap(),
            u8::from(b.dragging()),
            band.x,
            band.w,
            ui.snapshot()?
        )?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
        b.draw(&mut ui, lane, &data, Default::default())?;
        assert!(ui.render()?.is_empty());
    }
    Ok(())
}
