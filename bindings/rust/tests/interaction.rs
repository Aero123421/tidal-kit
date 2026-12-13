use tidal_kit::{
    Axis::*, Button, Error, Event, Key, MapMode, Mode, Modifiers, MouseKind::*, MousePixels,
    PaneMap, Rect, Result, Slider, SliderResult::*, Theme, Tidal,
};

fn mouse(kind: tidal_kit::MouseKind, button: Button, x: u32, y: u32) -> Event {
    Event::Mouse {
        kind,
        button,
        x,
        y,
        mods: Default::default(),
    }
}

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Default::default(),
    }
}

#[test]
fn stretched_raster_uses_visible_geometry_and_pixel_centers() -> Result<()> {
    let ui = Tidal::new(12, 4)?;
    assert_eq!(ui.pane_map(Rect::new(12, 1, 2, 1)), None);
    let map = ui.pane_map(Rect::new(2, 1, 20, 6)).unwrap();
    assert_eq!(map, PaneMap::new(Rect::new(2, 1, 10, 3), 40, 24));
    let event = mouse(Move, Button::None, 2, 1);
    assert_eq!(map.pointer(event, None), Some((2., 4.)));
    let pixel = MousePixels {
        x: 17,
        y: 19,
        cell_width: 8,
        cell_height: 16,
    };
    let (x, y) = map.pointer(event, Some(pixel)).unwrap();
    assert_eq!((x, y), (0.75, 1.75));
    assert_eq!(map.project(x, y), event.mouse_position(Some(pixel)));
    assert_eq!(
        map.pointer(event, Some(MousePixels { x: 0, ..pixel })),
        None
    );
    assert_eq!(map.pointer(key(Key::Enter), None), None);

    let outside = mouse(Release, Button::Left, 12, 0);
    assert_eq!(map.pointer(outside, None), None);
    assert_eq!(map.unproject(12., 0.), Some((40., -8.)));
    assert_eq!(map.unproject_with_mode(12., 1., MapMode::Inside), None);
    let (x, y) = map
        .pointer_with_mode(outside, None, MapMode::Clamp)
        .unwrap();
    assert_eq!((x.floor(), y), (39., 0.));
    Ok(())
}

#[test]
fn mapping_rejects_invalid_geometries_and_coordinates() {
    let area = Rect::new(8191, 8191, 1, 1);
    let map = PaneMap::new(area, 65535, 1);
    assert_eq!(map.project(0., 0.), Some((8191., 8191.)));
    for invalid in [
        PaneMap::new(area, 65536, 1),
        PaneMap::new(area, 1, 0),
        PaneMap::new(Rect::default(), 1, 1),
        PaneMap::new(Rect::new(1, 0, u32::MAX, 1), 1, 1),
    ] {
        assert_eq!(invalid.project(0., 0.), None);
        assert_eq!(invalid.unproject(0., 0.), None);
    }
    for bad in [f64::INFINITY, f64::NAN, -2_f64.powi(41)] {
        assert_eq!(map.project(bad, 0.), None);
        assert_eq!(map.unproject_with_mode(0., bad, MapMode::Clamp), None);
    }
}

#[test]
fn keyboard_and_wheel_work_in_steps_or_pages() -> Result<()> {
    for (max, value, page) in [(0, 0, 0), (1, 2, 0), (1, 0, 2), (1 << 31, 0, 0)] {
        assert!(matches!(
            Slider::with_page(max, value, page),
            Err(Error::InvalidSlider)
        ));
    }
    let mut s = Slider::new(101, 10)?;
    assert_eq!((s.maximum(), s.page()), (101, 11));
    assert_eq!(s.handle(key(Key::Right))?, Changed);
    s.handle(Event::Key {
        key: Key::Up,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    })?;
    assert_eq!(s.value(), 22);
    s.handle(key(Key::PageDown))?;
    assert_eq!(s.value(), 11);
    s.handle(key(Key::End))?;
    assert_eq!(s.fraction(), 1.);
    assert_eq!(s.handle(key(Key::Right))?, Ignored);
    s.handle(key(Key::Home))?;
    assert_eq!(s.handle(mouse(Press, Button::WheelUp, 1, 1))?, Ignored);
    s.sync(Rect::new(1, 1, 1, 5), Rows)?;
    assert_eq!(s.handle(mouse(Press, Button::WheelRight, 1, 1))?, Changed);
    assert_eq!(s.handle(mouse(Press, Button::WheelDown, 0, 1))?, Ignored);
    assert_eq!(s.value(), 1);
    assert_eq!(s.handle(mouse(Press, Button::Left, 1, 1))?, Preview);
    assert_eq!(s.value(), 101);
    assert_eq!(s.handle(mouse(Release, Button::Left, 1, 5))?, Changed);
    assert_eq!(s.value(), 0);
    Ok(())
}

#[test]
fn paint_clips_pointer_track_and_cancels_a_moved_drag() -> Result<()> {
    let mut s = Slider::with_page(100, 42, 7)?;
    let mut ui = Tidal::new(15, 3)?;
    ui.set_mode(Mode::Mono)?;
    let area = Rect::new(4, 1, 30, 1);
    let draw = |s: &mut Slider, ui: &mut Tidal, focused| {
        s.draw(ui, area, Columns, focused, Theme::default())
    };
    assert_eq!(draw(&mut s, &mut ui, true)?, Ignored);
    assert!(ui.snapshot()?.contains("━━━━●──────"));
    // The quantized thumb at cell 8 must preserve the more precise value.
    s.handle(mouse(Press, Button::Left, 8, 1))?;
    assert_eq!(s.handle(mouse(Release, Button::Left, 8, 1))?, Changed);
    assert_eq!(s.value(), 42);
    for interrupt in [key(Key::Escape), Event::Focus(false)] {
        assert_eq!(s.handle(mouse(Press, Button::Left, 9, 1))?, Preview);
        assert_eq!(s.value(), 50);
        assert_eq!(s.handle(key(Key::End))?, Ignored);
        assert_eq!(s.handle(interrupt)?, Cancelled);
        assert_eq!(s.value(), 42);
    }
    s.handle(mouse(Press, Button::Left, 14, 1))?;
    assert_eq!(s.value(), 100);
    assert_eq!(draw(&mut s, &mut ui, false)?, Ignored);
    assert!(s.dragging() && ui.snapshot()?.contains('◆'));
    ui.resize(13, 3)?;
    assert_eq!(draw(&mut s, &mut ui, true)?, Cancelled);
    assert!(!s.dragging());
    assert_eq!(s.value(), 42);
    s.handle(mouse(Press, Button::Left, 4, 1))?;
    assert_eq!(s.value(), 0);
    assert_eq!(s.handle(mouse(Release, Button::Left, 80, 8))?, Changed);
    assert_eq!(s.value(), 100);
    Ok(())
}

#[test]
fn precise_drag_rejects_mismatched_reports_and_rolls_back_on_scale_change() -> Result<()> {
    let mut s = Slider::new(87, 50)?;
    s.sync(Rect::new(4, 1, 11, 1), Columns)?;
    let pixel = MousePixels {
        x: 33,
        y: 17,
        cell_width: 8,
        cell_height: 16,
    };
    let press = mouse(Press, Button::Left, 4, 1);
    let drag = mouse(Move, Button::Left, 4, 1);
    assert_eq!(s.handle_with_pixels(press, Some(pixel))?, Preview);
    assert_eq!(s.value(), 1);
    s.handle_with_pixels(drag, Some(MousePixels { x: 39, ..pixel }))?;
    assert_eq!(s.value(), 7);
    assert_eq!(
        s.handle_with_pixels(drag, Some(MousePixels { x: 77, ..pixel })),
        Err(Error::InvalidSlider)
    );
    assert_eq!(
        s.sync(Rect::new(0, 0, 8192, 8192), Columns),
        Err(Error::InvalidSlider)
    );
    assert_eq!(s.set(88), Err(Error::InvalidSlider));
    assert!(s.dragging());
    assert_eq!(s.value(), 7);
    let changed = MousePixels {
        x: 40,
        cell_width: 10,
        ..pixel
    };
    assert_eq!(s.handle_with_pixels(drag, Some(changed))?, Cancelled);
    assert_eq!(s.value(), 50);
    s.handle(press)?;
    s.set(25)?;
    assert_eq!(s.cancel()?, Ignored);
    assert_eq!(s.value(), 25);
    s.handle(press)?;
    assert_eq!(s.cancel()?, Cancelled);
    assert_eq!(s.value(), 25);
    s.sync(Rect::default(), Columns)?;
    assert_eq!(s.handle(press)?, Ignored);
    Ok(())
}
