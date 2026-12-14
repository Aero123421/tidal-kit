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

#[test]
fn clicks_use_release_to_press_time_and_survive_stable_redraws() -> Result<()> {
    use tidal_kit::{Gesture, GestureResult::*};
    let mut g = Gesture::default();
    let area = Rect::new(4, 2, 8, 1);
    let press = mouse(Press, Button::Left, 5, 2);
    let release = mouse(Release, Button::None, 5, 2);
    assert_eq!(g.handle(press, 0)?, Ignored);
    g.sync(area)?;
    let base = u64::from(u32::MAX);
    for (time, count) in [
        (base - 10, 1),
        (base + 410, 2), // Exactly 400 ms since the last release.
        (base + 430, 3),
        (base + 450, 1),
        (base + 871, 1),
        (base, 1), // Backward clock.
        (u64::MAX - 20, 1),
    ] {
        assert_eq!(g.handle(press, time)?, Pressed);
        assert!(g.held() && !g.dragging());
        assert_eq!(g.clicks(), count);
        assert_eq!(g.sync(area)?, Ignored);
        assert_eq!(g.handle(release, time + 20)?, Clicked);
        assert_eq!(g.clicks(), count);
        assert!(!g.held());
    }
    assert_eq!(g.cancel()?, Ignored);
    assert_eq!(g.clicks(), 0);

    let mut single = Gesture::new(0, u16::MAX);
    single.sync(area)?;
    for _ in 0..2 {
        single.handle(press, 42)?;
        assert_eq!(single.handle(release, 42)?, Clicked);
        assert_eq!(single.clicks(), 1);
    }
    Ok(())
}

#[test]
fn repeated_clicks_compare_press_positions_and_modifiers() -> Result<()> {
    use tidal_kit::{Gesture, GestureResult::*};
    let mut g = Gesture::default();
    g.sync(Rect::new(1, 0, 2, 1))?;
    let event = |kind, shift| Event::Mouse {
        kind,
        button: Button::Left,
        x: 1,
        y: 0,
        mods: Modifiers {
            shift,
            ..Default::default()
        },
    };
    let px = |x| {
        Some(MousePixels {
            x,
            y: 0,
            cell_width: 16,
            cell_height: 16,
        })
    };
    for (start, end, shift, count) in [
        (16, 19, false, 1),
        (22, 22, false, 1), // Near the release, too far from the first press.
        (25, 25, false, 2),
        (25, 25, true, 1),
    ] {
        g.handle_with_pixels(event(Press, shift), px(start), start.into())?;
        assert_eq!(
            g.handle_with_pixels(event(Release, shift), px(end), end.into())?,
            Clicked
        );
        assert_eq!(g.clicks(), count);
    }
    assert_eq!(g.sync(Rect::new(1, 0, 1, 1))?, Ignored);
    assert_eq!(g.clicks(), 0);
    Ok(())
}

#[test]
fn drag_latches_until_release_and_honors_the_last_position() -> Result<()> {
    use tidal_kit::{Gesture, GestureResult::*};
    let mut g = Gesture::new(u32::MAX, 2);
    g.sync(Rect::new(2, 1, 4, 1))?;
    let at = |kind| mouse(kind, Button::Left, 2, 1);
    let px = |x| {
        Some(MousePixels {
            x,
            y: 17,
            cell_width: 8,
            cell_height: 16,
        })
    };
    assert_eq!(g.handle_with_pixels(at(Press), px(16), 0)?, Pressed);
    assert_eq!(g.handle_with_pixels(at(Move), px(18), 1)?, Ignored);
    assert_eq!(g.handle_with_pixels(at(Move), px(19), 2)?, Dragged);
    assert!(g.dragging() && g.held());
    assert_eq!(g.clicks(), 0);
    assert_eq!(g.handle_with_pixels(at(Move), px(16), 3)?, Dragged);
    assert_eq!(g.handle_with_pixels(at(Release), px(16), 4)?, Released);
    assert!(!g.dragging() && !g.held());

    g.handle_with_pixels(at(Press), px(16), 5)?;
    assert_eq!(g.handle_with_pixels(at(Release), px(19), 6)?, Released);
    g.handle(at(Press), 7)?;
    assert_eq!(g.handle(mouse(Release, Button::Left, 9, 3), 8)?, Released);
    assert_eq!(g.clicks(), 0);
    Ok(())
}

#[test]
fn bad_geometry_or_pixels_leave_capture_intact_but_a_scale_change_cancels() -> Result<()> {
    use tidal_kit::{Gesture, GestureResult::*};
    let mut g = Gesture::default();
    g.sync(Rect::new(1, 1, 2, 1))?;
    let start = MousePixels {
        x: 12,
        y: 16,
        cell_width: 8,
        cell_height: 16,
    };
    let press = mouse(Press, Button::Left, 1, 1);
    let drag = mouse(Move, Button::Left, 1, 1);
    g.handle_with_pixels(press, Some(start), 1)?;
    for bad in [Rect::new(8192, 0, 1, 1), Rect::new(0, 0, 8192, 8192)] {
        assert_eq!(g.sync(bad), Err(Error::InvalidGesture));
    }
    for bad in [
        MousePixels { x: 0, ..start },
        MousePixels {
            cell_height: 0,
            ..start
        },
    ] {
        assert_eq!(
            g.handle_with_pixels(drag, Some(bad), 2),
            Err(Error::InvalidGesture)
        );
    }
    assert!(g.held() && !g.dragging());
    assert_eq!(g.clicks(), 1);
    let changed = MousePixels {
        cell_width: 10,
        ..start
    };
    assert_eq!(g.handle_with_pixels(drag, Some(changed), 3)?, Cancelled);
    assert_eq!(g.clicks(), 0);
    g.handle(press, 4)?;
    assert_eq!(g.handle_with_pixels(drag, Some(start), 5)?, Cancelled);
    Ok(())
}

#[test]
fn interruptions_discard_the_hold_and_ignore_late_releases() -> Result<()> {
    use tidal_kit::{Gesture, GestureResult::*};
    let mut g = Gesture::default();
    let press = mouse(Press, Button::Left, 1, 1);
    let release = mouse(Release, Button::Left, 1, 1);
    g.sync(Rect::new(1, 1, 1, 1))?;
    for interrupt in [
        press,
        mouse(Move, Button::None, 1, 1),
        Event::Focus(false),
        key(Key::Enter),
        Event::PasteBegin,
    ] {
        assert_eq!(g.handle(press, 0)?, Pressed);
        assert_eq!(g.handle(interrupt, 1)?, Cancelled);
        assert_eq!(g.handle(release, 2)?, Ignored);
        assert!(!g.held() && !g.dragging());
        assert_eq!(g.clicks(), 0);
    }
    g.handle(press, 3)?;
    assert_eq!(g.handle(Event::Focus(true), 4)?, Ignored);
    assert_eq!(g.handle(mouse(Release, Button::Right, 1, 1), 5)?, Ignored);
    assert_eq!(g.cancel()?, Cancelled);
    g.handle(press, 6)?;
    assert_eq!(g.sync(Rect::default())?, Cancelled);
    assert_eq!(g.handle(press, 7)?, Ignored);
    Ok(())
}
