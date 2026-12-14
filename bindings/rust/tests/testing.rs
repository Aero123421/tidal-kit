use std::time::Duration;
use tidal_kit::{
    Action, App, Error, Event, Key, Modifiers, Options, Result, Style, TestScreen, Tidal,
};

#[derive(Default)]
struct Probe {
    ticks: usize,
    draws: usize,
    events: Vec<Event>,
    fail: bool,
    quit_tick: bool,
}

impl App for Probe {
    fn tick(&mut self) -> Action {
        self.ticks += 1;
        if self.quit_tick {
            Action::Quit
        } else {
            Action::Redraw
        }
    }

    fn event(&mut self, event: Event) -> Action {
        self.events.push(event);
        match event {
            Event::PasteByte(b'!') => Action::Quit,
            Event::Focus(_) | Event::PasteEnd => Action::Ignore,
            _ => Action::Redraw,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        self.draws += 1;
        if self.fail {
            return Err(Error::InvalidLayout);
        }
        ui.clear(0);
        ui.text(0, 0, &format!("海{}", self.ticks), Style::default())?;
        Ok(())
    }
}

fn options(tick_interval: Duration) -> Options {
    Options {
        tick_interval,
        ..Options::default()
    }
}

#[test]
fn svg_snapshot_does_not_advance_the_app() -> Result<()> {
    let mut app = Probe::default();
    let mut s = TestScreen::new(&mut app, 5, 1, Options::default())?;
    assert!(!s.snapshot_svg(Default::default())?.contains('海'));
    assert_eq!(s.app().draws, 0);
    s.step(Duration::ZERO)?;
    assert!(s.snapshot_svg(Default::default())?.contains('海'));
    assert_eq!(s.step(Duration::ZERO)?, None);
    Ok(())
}

#[test]
fn clock_focus_resize_and_diff() -> Result<()> {
    let mut app = Probe::default();
    let mut s = TestScreen::new(&mut app, 5, 1, options(Duration::from_nanos(1)))?;
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(s.snapshot()?, "海1  ");
    assert_eq!(s.step(Duration::from_nanos(999_999))?, None);
    assert!(s.step(Duration::from_nanos(1))?.unwrap() > 0);
    assert!(s.step(Duration::MAX)?.unwrap() > 0);
    assert_eq!(s.step(Duration::ZERO)?, None);
    assert_eq!(s.app().ticks, 3);
    s.dispatch(Event::Focus(false));
    assert_eq!(s.step(Duration::MAX)?, Some(0));
    assert_eq!(s.step(Duration::MAX)?, None);
    s.dispatch(Event::Focus(true));
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(s.resize(0, 1), Err(Error::InvalidSize));
    s.resize(5, 1)?;
    assert_eq!(s.step(Duration::ZERO)?, None);
    assert_eq!(s.snapshot()?, "海4  ");
    s.resize(3, 2)?;
    assert_eq!(s.snapshot()?, "   \n   ");
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(s.snapshot()?, "海4\n   ");
    Ok(())
}

#[test]
fn parser_paste_and_shortcuts() -> Result<()> {
    let mut app = Probe::default();
    let mut s = TestScreen::new(&mut app, 5, 1, Options::default())?;
    s.step(Duration::ZERO)?;
    s.feed(b"\x1b[");
    assert_eq!(s.step(Duration::MAX)?, None);
    s.feed(b"A\x1b");
    assert_eq!(s.app().events.len(), 1);
    s.timeout();
    let key = |key| Event::Key {
        key,
        mods: Modifiers::default(),
    };
    assert_eq!(s.app().events, [key(Key::Up), key(Key::Escape)]);
    s.paste(b"\x03\xff");
    assert_eq!(
        &s.app().events[2..],
        &[
            Event::PasteBegin,
            Event::PasteByte(3),
            Event::PasteByte(255),
            Event::PasteEnd
        ]
    );
    assert_eq!(s.step(Duration::ZERO)?, Some(0));
    assert_eq!(s.app().draws, 2);
    // Gaining focus invalidates the baseline even if the grid stays identical.
    s.dispatch(Event::Focus(true));
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(
        s.dispatch(Event::Key {
            key: Key::Character('c'),
            mods: Modifiers {
                ctrl: true,
                alt: true,
                shift: false
            }
        }),
        Action::Redraw
    );
    s.feed(b"\x03q");
    assert!(s.finished());
    assert_eq!(s.dispatch(key(Key::Enter)), Action::Quit);
    assert_eq!(s.step(Duration::MAX)?, None);
    assert_eq!(s.app().events.len(), 8);
    Ok(())
}

#[test]
fn ctrl_c_policy_is_sampled_once_and_does_not_change_paste() -> Result<()> {
    #[derive(Default)]
    struct CopyApp {
        sampled: std::cell::Cell<bool>,
        events: Vec<Event>,
    }
    impl App for CopyApp {
        fn quit_on_ctrl_c(&self) -> bool {
            assert!(!self.sampled.replace(true));
            false
        }
        fn event(&mut self, event: Event) -> Action {
            self.events.push(event);
            match event {
                Event::Key {
                    key: Key::Escape, ..
                } => Action::Quit,
                _ => Action::Redraw,
            }
        }
        fn draw(&mut self, _: &mut Tidal) -> Result<()> {
            Ok(())
        }
    }
    let mut app = CopyApp::default();
    let mut screen = TestScreen::new(&mut app, 8, 2, Options::default())?;
    assert!(screen.app().sampled.get());
    let ctrl_c = Event::Key {
        key: Key::Character('c'),
        mods: Modifiers {
            ctrl: true,
            ..Default::default()
        },
    };
    screen.feed(b"\x03\x1b[200~\x03\x1b[201~");
    screen.resize(10, 2)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.dispatch(ctrl_c), Action::Redraw);
    assert_eq!(
        screen.app().events,
        [
            ctrl_c,
            Event::PasteBegin,
            Event::PasteByte(3),
            Event::PasteEnd,
            ctrl_c
        ]
    );
    assert!(!screen.finished());
    screen.feed(b"\x1b");
    screen.timeout();
    assert!(screen.finished());
    Ok(())
}

#[test]
fn stops_mid_paste_on_tick_and_on_draw_error() -> Result<()> {
    let mut app = Probe::default();
    assert!(matches!(
        TestScreen::new(&mut app, 0, 1, Options::default()),
        Err(Error::InvalidSize)
    ));
    assert!(matches!(
        TestScreen::new(&mut app, 1, 1, options(Duration::MAX)),
        Err(Error::InvalidInterval)
    ));
    {
        let mut s = TestScreen::new(&mut app, 3, 1, Options::default())?;
        s.paste(b"!more");
        assert!(s.finished());
        assert_eq!(s.app().events, [Event::PasteBegin, Event::PasteByte(b'!')]);
    }
    app.quit_tick = true;
    {
        let mut s = TestScreen::new(&mut app, 3, 1, options(Duration::from_secs(1)))?;
        assert_eq!(s.step(Duration::ZERO)?, None);
        assert!(s.finished());
        assert_eq!(s.app().draws, 0);
    }
    app.fail = true;
    let mut s = TestScreen::new(&mut app, 3, 1, Options::default())?;
    assert_eq!(s.step(Duration::ZERO), Err(Error::InvalidLayout));
    assert!(s.finished());
    assert_eq!(s.step(Duration::ZERO)?, None);
    Ok(())
}

#[test]
fn ordinary_mouse_events_keep_integer_cells_and_forward_once() -> Result<()> {
    use tidal_kit::{Button, MouseKind, MousePixels};
    let mut app = Probe::default();
    let mut screen = TestScreen::new(
        &mut app,
        8,
        4,
        Options {
            mouse: true,
            ..Default::default()
        },
    )?;
    screen.feed(b"\x1b[<35;3;2M");
    let event = Event::Mouse {
        button: Button::None,
        kind: MouseKind::Move,
        x: 2,
        y: 1,
        mods: Modifiers::default(),
    };
    assert_eq!(screen.app().events, [event]);
    assert_eq!(event.mouse_position(None), Some((2.5, 1.5)));
    let p = MousePixels {
        x: 17,
        y: 31,
        cell_width: 8,
        cell_height: 16,
    };
    assert_eq!(event.mouse_position(Some(p)), Some((17.5 / 8., 31.5 / 16.)));
    assert_eq!(
        event.mouse_position(Some(MousePixels {
            cell_height: 0,
            ..p
        })),
        Some((2.5, 1.5))
    );
    assert_eq!(Event::PasteEnd.mouse_position(Some(p)), None);
    Ok(())
}

#[test]
fn synthetic_pixels_follow_the_native_wire_limits() -> Result<()> {
    use tidal_kit::{Button, MouseKind, MouseOptions, MousePixelMode, MousePixels};

    struct Pointer(usize);
    impl App for Pointer {
        fn mouse_options(&self) -> MouseOptions {
            MouseOptions {
                hover: true,
                pixels: MousePixelMode::Auto,
            }
        }
        fn mouse_event(&mut self, _: Event, pixels: Option<MousePixels>) -> Action {
            self.0 += 1;
            if pixels.is_some() {
                Action::Redraw
            } else {
                Action::Quit
            }
        }
        fn event(&mut self, _: Event) -> Action {
            panic!("unexpected dispatch")
        }
        fn draw(&mut self, _: &mut Tidal) -> Result<()> {
            Ok(())
        }
    }
    let mouse = |x, y| Event::Mouse {
        button: Button::None,
        kind: MouseKind::Move,
        x,
        y,
        mods: Modifiers::default(),
    };
    let options = Options {
        mouse: true,
        ..Default::default()
    };
    let mut app = Pointer(0);
    let mut screen = TestScreen::new(&mut app, 4, 4, options)?;
    screen.step(Duration::ZERO)?;
    let invalid = Err(Error::InvalidMouseReport);
    assert_eq!(screen.dispatch_mouse(Event::Focus(false), None), invalid);
    for (event, x, y, w, h) in [
        (mouse(0, 0), 0, 0, 0, 1),
        (mouse(0, 0), 0, 0, 1, 0),
        (mouse(2, 0), 65536, 0, 32768, 1),
        (mouse(0, 2), 0, 65536, 1, 32768),
        (mouse(0, 0), 0, 0, 65536, 1),
        (mouse(0, 0), 0, 0, 1, 65536),
        (mouse(0, 0), 8, 0, 8, 16),
        (mouse(0, 0), 0, 16, 8, 16),
    ] {
        let sample = Some(MousePixels {
            x,
            y,
            cell_width: w,
            cell_height: h,
        });
        assert_eq!(screen.dispatch_mouse(event, sample), invalid);
        assert_eq!(event.mouse_position(sample), event.mouse_position(None));
    }
    assert_eq!(screen.app().0, 0);
    assert_eq!(screen.step(Duration::ZERO)?, None);
    let max = Some(MousePixels {
        x: 65535,
        y: 65535,
        cell_width: 65535,
        cell_height: 65535,
    });
    assert_eq!(screen.dispatch_mouse(mouse(1, 1), max)?, Action::Redraw);
    assert!(screen.step(Duration::ZERO)?.is_some());
    assert_eq!(screen.dispatch_mouse(mouse(1, 1), None)?, Action::Quit);
    assert_eq!(screen.dispatch_mouse(mouse(1, 1), max)?, Action::Quit);
    assert_eq!(screen.app().0, 2);

    let mut cells = Probe::default();
    let mut ordinary = TestScreen::new(&mut cells, 4, 4, options)?;
    assert_eq!(ordinary.dispatch_mouse(mouse(1, 1), max), invalid);
    assert!(ordinary.app().events.is_empty());
    Ok(())
}
