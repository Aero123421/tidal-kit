use tidal_kit::{
    Attrs, Brush, BrushResult::*, Button, Error, Event, Key, Modifiers, MouseKind, MousePixels,
    Rect, Result, Style, Tidal, TraceOptions, TracePlot,
};

#[test]
fn clipped_geometry_uses_absolute_cells_and_dots() -> Result<()> {
    let mut ui = Tidal::new(5, 3)?;
    let p = ui.trace(
        Rect::new(2, 1, 8, 4),
        &[0., 7., 1., 2., 3., 4.],
        Default::default(),
    )?;
    assert_eq!((p.area, p.count), (Rect::new(2, 1, 3, 2), 6));
    assert_eq!(p.extent(), Some((0., 7.)));
    assert_eq!(p.at(3, 2), Some(2..4));
    assert_eq!(p.dot_at(6, 8), Some(2..3));
    assert_eq!(p.dot_at(7, 8), Some(3..4));
    assert_eq!(p.band(3), Some(Rect::new(3, 1, 1, 2)));
    assert_eq!(p.selection(3..usize::MAX), Some(Rect::new(3, 1, 2, 2)));
    assert_eq!(p.dot(0, 0.), Some((4, 11)));
    assert_eq!(p.dot(1, 7.), Some((5, 4)));
    assert_eq!(p.value_at(1), Some(5.5));
    assert_eq!(p.value_at_dot(11), Some(0.));
    assert_eq!(p.at(1, 1), None);
    assert_eq!(p.dot_at(4, 3), None);
    assert_eq!(p.dot(0, f32::NAN), None);
    assert_eq!(p.dot(6, 2.), None);
    assert_eq!(p.value_at(3), None);
    assert_eq!(p.band(usize::MAX), None);
    assert_eq!(p.selection(2..2), None);
    Ok(())
}

#[test]
fn gaps_separate_runs_and_highlights_include_missing_data() -> Result<()> {
    let mut ui = Tidal::new(1, 2)?;
    let area = Rect::new(0, 0, 1, 2);
    let samples = [1., f32::NAN, 0., f32::INFINITY, 1., f32::NEG_INFINITY];
    let p = ui.trace(area, &samples, Default::default())?;
    assert_eq!(ui.snapshot()?, "⠉\n⡀");
    assert_eq!(p.extent(), Some((0., 1.)));
    let options = TraceOptions {
        highlight: Some(0..1),
        ..Default::default()
    };
    let p = ui.trace(area, &[f32::NAN], options)?;
    assert_eq!(p.extent(), None);
    assert_eq!(p.at(0, 1), Some(0..1));
    assert_eq!(p.value_at(0), None);
    let gap = ui.cell_at(0, 0).unwrap();
    assert_eq!(gap.text(), " ");
    assert_eq!(
        gap.style,
        Style::new(0x69e1e5, 0x0b0e18).with(Attrs::REVERSE)
    );
    let options = TraceOptions {
        extent: Some((-1., 1.)),
        ..Default::default()
    };
    let p = ui.trace(area, &[-2., 2.], options)?;
    assert_eq!(p.dot(0, -2.), None);
    assert_eq!(ui.snapshot()?, "⢸\n⡇");
    let p = ui.trace(area, &[], Default::default())?;
    assert_eq!(p.at(0, 0), None);
    assert_eq!(p.extent(), None);
    Ok(())
}

fn mouse(kind: MouseKind, x: u32) -> Event {
    Event::Mouse {
        button: Button::Left,
        kind,
        x,
        y: 1,
        mods: Modifiers::default(),
    }
}

fn key(key: Key, shift: bool) -> Event {
    Event::Key {
        key,
        mods: Modifiers {
            shift,
            ..Default::default()
        },
    }
}

#[test]
fn drag_then_extend_across_the_anchor() -> Result<()> {
    let mut brush = Brush::default();
    let mut ui = Tidal::new(8, 2)?;
    let area = Rect::new(2, 1, 4, 1);
    assert_eq!(brush.handle(key(Key::End, false))?, Ignored);
    brush.sync(area, 16)?;
    brush.set(Some(2..usize::MAX))?;
    assert_eq!(brush.range(), Some(2..16));
    assert_eq!(brush.handle(mouse(MouseKind::Press, 3))?, Preview);
    assert_eq!(brush.range(), Some(4..8));
    let selected = Style::new(1, 2).with(Attrs::UNDERLINE);
    let options = TraceOptions {
        selected,
        highlight: Some(0..4),
        ..Default::default()
    };
    let p = brush.draw(&mut ui, area, &[5.; 16], options)?;
    assert_eq!(p.extent(), Some((5., 5.)));
    assert_eq!(p.dot(0, 5.), Some((4, 5)));
    assert_eq!(ui.cell_at(3, 1).unwrap().style, selected);
    assert_ne!(ui.cell_at(2, 1).unwrap().style, selected);
    assert!(brush.dragging());
    assert_eq!(brush.handle(mouse(MouseKind::Release, 0))?, Changed);
    assert_eq!((brush.range(), brush.cursor()), (Some(0..8), Some(0)));
    assert_eq!(brush.handle(key(Key::End, true))?, Changed);
    assert_eq!((brush.range(), brush.cursor()), (Some(7..16), Some(15)));
    brush.sync(area, 6)?;
    assert_eq!(brush.range(), Some(5..6));
    brush.set(None)?;
    assert_eq!(brush.cursor(), None);
    Ok(())
}

#[test]
fn pixel_precision_and_capture_loss() -> Result<()> {
    let mut brush = Brush::default();
    let area = Rect::new(2, 1, 4, 1);
    brush.sync(area, 16)?;
    brush.set(Some(0..1))?;
    let press = mouse(MouseKind::Press, 3);
    let pixel = MousePixels {
        x: 35,
        y: 16,
        cell_width: 10,
        cell_height: 16,
    };
    assert_eq!(brush.handle_with_pixels(press, Some(pixel))?, Preview);
    assert_eq!(brush.range(), Some(6..8));
    assert_eq!(brush.handle(mouse(MouseKind::Move, 4))?, Cancelled);
    assert_eq!(brush.range(), Some(0..1));
    for cancel in [key(Key::Escape, false), Event::Focus(false)] {
        assert_eq!(brush.handle(press)?, Preview);
        assert_eq!(brush.handle(cancel)?, Cancelled);
        assert!(!brush.dragging());
        assert_eq!(brush.range(), Some(0..1));
    }
    brush.handle(press)?;
    assert_eq!(brush.cancel()?, Cancelled);
    assert_eq!(brush.cancel()?, Ignored);
    brush.handle(press)?;
    brush.sync(Rect::new(2, 1, 5, 1), 16)?;
    assert!(!brush.dragging());
    assert_eq!(brush.range(), Some(0..1));
    Ok(())
}

#[test]
fn invalid_arguments_preserve_preview_and_screen() -> Result<()> {
    let mut ui = Tidal::new(4, 2)?;
    let area = Rect::new(0, 0, 4, 2);
    let mut brush = Brush::default();
    brush.sync(area, TracePlot::MAX_SAMPLES)?;
    brush.handle(mouse(MouseKind::Press, 1))?;
    let range = brush.range();
    ui.text(0, 0, "test", Style::default())?;
    let frame = ui.snapshot()?;
    let bad = Some(std::ops::Range { start: 2, end: 1 });
    assert_eq!(brush.set(bad.clone()), Err(Error::InvalidTrace));
    assert!(brush.sync(area, usize::MAX).is_err());
    assert!(brush
        .handle_with_pixels(
            mouse(MouseKind::Release, 1),
            Some(MousePixels {
                x: 0,
                y: 0,
                cell_width: 10,
                cell_height: 16,
            })
        )
        .is_err());
    for options in [
        TraceOptions {
            highlight: bad,
            ..Default::default()
        },
        TraceOptions {
            extent: Some((1., 0.)),
            ..Default::default()
        },
        TraceOptions {
            extent: Some((0., f32::INFINITY)),
            ..Default::default()
        },
        TraceOptions {
            style: Style::new(1 << 24, 0),
            ..Default::default()
        },
    ] {
        assert_eq!(
            brush.draw(&mut ui, area, &[0.], options),
            Err(Error::InvalidTrace)
        );
    }
    assert!(brush.dragging());
    assert_eq!(brush.range(), range);
    assert_eq!(ui.snapshot()?, frame);
    Ok(())
}

#[test]
fn sample_limit_and_last_bucket() -> Result<()> {
    let mut ui = Tidal::new(2, 1)?;
    let n = TracePlot::MAX_SAMPLES;
    let mut samples = vec![0.; n + 1];
    samples[n - 1] = 1.;
    let area = Rect::new(0, 0, 2, 1);
    let plot = ui.trace(area, &samples[..n], Default::default())?;
    assert_eq!(plot.extent(), Some((0., 1.)));
    assert_eq!(plot.at(1, 0), Some(n / 2..n));
    assert_eq!(plot.dot(n - 1, 1.), Some((3, 0)));
    assert_eq!(
        ui.trace(area, &samples, Default::default()),
        Err(Error::InvalidTrace)
    );
    Ok(())
}

#[test]
fn directional_brush_preserves_the_moving_end_after_rebasing() -> Result<()> {
    let mut brush = Brush::default();
    brush.sync(Rect::new(0, 0, 8, 2), 12)?;
    brush.set_directional(Some(3..7), true)?;
    assert_eq!(brush.cursor(), Some(3));
    brush.handle(key(Key::Left, true))?;
    assert_eq!(brush.range(), Some(2..7));
    brush.set_directional(Some(2..usize::MAX), false)?;
    assert_eq!(brush.cursor(), Some(11));
    assert_eq!(
        brush.set_directional(Some(std::ops::Range { start: 5, end: 1 }), true),
        Err(Error::InvalidTrace)
    );
    assert_eq!(brush.range(), Some(2..12));
    assert_eq!(brush.cursor(), Some(11));
    brush.set_directional(None, true)?;
    assert_eq!(brush.range(), None);
    assert_eq!(brush.cursor(), None);
    Ok(())
}
