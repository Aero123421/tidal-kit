use std::{ffi::OsString, time::Duration};
use tidal_kit::{
    take_snapshot_size, Action, App, Error, Event, Key, Modifiers, Options, Result, Style,
    TestScreen, Tidal,
};

#[test]
fn snapshot_dimensions_preserve_other_flags_and_reject_partial_input() {
    let args = |s: &str| s.split_whitespace().map(OsString::from).collect::<Vec<_>>();
    for (input, size) in [
        ("--tsv", None),
        ("--snapshot --tsv", Some((80, 12))),
        ("--tsv --snapshot 1 1", Some((1, 1))),
        ("--snapshot 256 128 --tsv", Some((256, 128))),
    ] {
        let mut rest = args(input);
        assert_eq!(take_snapshot_size(&mut rest, (80, 12)), size);
        assert_eq!(rest, args("--tsv"));
    }
    for tail in [
        "--snapshot",
        "1",
        "1 --tsv",
        "1 1 --snapshot",
        "0 1",
        "1 0",
        "257 1",
        "1 129",
        "-1 2",
        "+1 2",
        "1 2x",
        "4294967297 2",
    ] {
        let input = args(&format!("--snapshot {tail}"));
        let mut rest = input.clone();
        assert_eq!(take_snapshot_size(&mut rest, (80, 12)), None, "{tail}");
        assert_eq!(rest, input);
    }
}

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

#[derive(Default)]
struct FocusProbe {
    sampled: std::cell::Cell<bool>,
    quit: bool,
    wakes: usize,
    probe: Probe,
}

impl App for FocusProbe {
    fn focused_input(&self) -> bool {
        assert!(!self.sampled.replace(true));
        true
    }

    fn quit_on_ctrl_c(&self) -> bool {
        self.quit
    }
    fn wake(&mut self) -> Action {
        self.wakes += 1;
        Action::Redraw
    }
    fn event(&mut self, event: Event) -> Action {
        self.probe.event(event)
    }
    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        self.probe.draw(ui)
    }
}

#[test]
fn focused_input_keeps_wakes_focus_and_builtin_exit() -> Result<()> {
    let mut plain = Probe::default();
    let mut legacy = TestScreen::new(&mut plain, 10, 2, Options::default())?;
    legacy.feed(b"\x1b[Ox");
    assert_eq!(
        legacy.app().events,
        [
            Event::Focus(false),
            Event::Key {
                key: Key::Character('x'),
                mods: Modifiers::default()
            }
        ]
    );
    for quit in [true, false] {
        let mut app = FocusProbe {
            quit,
            ..Default::default()
        };
        let mut s = TestScreen::new(&mut app, 10, 2, Options::default())?;
        assert!(s.app().sampled.get());
        s.feed(b"\x1b[Ox\x1b[<0;1;1M\x1b[200~!\x03\x1b[201~");
        assert_eq!(s.dispatch(Event::Unknown([0; 6])), Action::Ignore);
        assert_eq!(s.wake(), Action::Redraw);
        assert_eq!(s.app().wakes, 1);
        s.feed(b"\x03");
        assert_eq!(s.finished(), quit);
        assert_eq!(s.app().probe.events, [Event::Focus(false)]);
        if !quit {
            s.feed(b"\x1b[I\x03");
            assert_eq!(
                s.app().probe.events,
                [
                    Event::Focus(false),
                    Event::Focus(true),
                    Event::Key {
                        key: Key::Character('c'),
                        mods: Modifiers {
                            ctrl: true,
                            ..Default::default()
                        }
                    }
                ]
            );
        }
    }
    Ok(())
}

#[test]
fn focus_change_retires_a_split_paste_and_its_submit() -> Result<()> {
    use Event::{Focus, PasteBegin, PasteByte, PasteEnd};
    let enter = Event::Key {
        key: Key::Enter,
        mods: Modifiers::default(),
    };
    for split_opener in [false, true] {
        let mut app = FocusProbe::default();
        let mut s = TestScreen::new(&mut app, 10, 2, Options::default())?;
        if split_opener {
            s.feed(b"\x1b[200");
            s.dispatch(Focus(false));
            s.dispatch(Focus(true));
            s.feed(b"~abc\x1b[201~\r\n");
        } else {
            s.dispatch(Focus(false));
            s.feed(b"\x1b[200~abc");
            s.dispatch(Focus(true));
            s.feed(b"def\x1b[201~\r\n");
        }
        assert_eq!(s.app().probe.events, [Focus(false), Focus(true)]);
        s.feed(b"\r");
        assert_eq!(s.app().probe.events, [Focus(false), Focus(true), enter]);

        // A duplicate focus report leaves the opener intact.
        s.feed(b"\x1b[200");
        s.dispatch(Focus(true));
        s.feed(b"~x\x1b[201~\r");
        assert_eq!(
            &s.app().probe.events[3..],
            &[Focus(true), PasteBegin, PasteByte(b'x'), PasteEnd, enter]
        );
    }

    // With the default policy even a paste begun while blurred reaches the app.
    let mut app = Probe::default();
    let mut s = TestScreen::new(&mut app, 10, 2, Options::default())?;
    s.dispatch(Focus(false));
    s.feed(b"\x1b[200~a");
    s.dispatch(Focus(true));
    s.feed(b"b\x1b[201~\r\n");
    assert_eq!(
        s.app().events,
        [
            Focus(false),
            PasteBegin,
            PasteByte(b'a'),
            Focus(true),
            PasteByte(b'b'),
            PasteEnd,
            enter,
            enter
        ]
    );
    Ok(())
}

#[test]
fn focus_loss_cancels_gestures() -> Result<()> {
    use tidal_kit::{Button, MouseKind::*};
    use Event::{Focus, PasteBegin, PasteByte, PasteEnd};
    let mut app = FocusProbe::default();
    let mut s = TestScreen::new(&mut app, 10, 2, Options::default())?;
    let mouse = |button, kind| Event::Mouse {
        button,
        kind,
        x: 0,
        y: 0,
        mods: Modifiers::default(),
    };
    let press = mouse(Button::Left, Press);
    let drag = mouse(Button::Left, Move);
    let release = mouse(Button::Left, Release);
    let up = mouse(Button::None, Release);
    let hover = mouse(Button::None, Move);
    let wheel = mouse(Button::WheelUp, Press);
    let right = mouse(Button::Right, Press);
    s.dispatch(press);
    s.dispatch(PasteBegin);
    s.dispatch(Focus(false));
    s.dispatch(right);
    s.dispatch(PasteBegin);
    s.dispatch(Focus(true));
    for e in [
        PasteByte(b'!'),
        PasteEnd,
        drag,
        release,
        mouse(Button::Right, Release),
    ] {
        assert_eq!(s.dispatch(e), Action::Ignore);
    }
    assert_eq!(
        s.app().probe.events,
        [press, PasteBegin, Focus(false), Focus(true)]
    );

    // Hover drops all buttons. A specific release drops only its own button.
    for (event, expected) in [
        (press, Action::Redraw),
        (hover, Action::Redraw),
        (release, Action::Ignore),
        (wheel, Action::Redraw),
        (press, Action::Redraw),
        (right, Action::Redraw),
        (drag, Action::Redraw),
        (release, Action::Redraw),
        (release, Action::Ignore),
        (up, Action::Redraw),
        (up, Action::Ignore),
    ] {
        assert_eq!(s.dispatch(event), expected, "{event:?}");
    }
    s.dispatch(press);
    s.resize(8, 1)?;
    assert_eq!(s.dispatch_mouse(release, None)?, Action::Redraw);

    // A focus sequence inside pasted text remains literal.
    s.feed(b"\x1b[200~\x1b[O\x1b[201~");
    assert!(s.app().probe.events.ends_with(&[
        PasteBegin,
        PasteByte(27),
        PasteByte(b'['),
        PasteByte(b'O'),
        PasteEnd
    ]));
    Ok(())
}

#[test]
fn split_click_submit_respects_inline_mode_and_read_boundaries() -> Result<()> {
    use tidal_kit::{Parser, TerminalOptions};
    let enter = |ctrl| Event::Key {
        key: Key::Enter,
        mods: Modifiers {
            ctrl,
            ..Default::default()
        },
    };
    const PREFIX: &[u8] = b"\x1b[<0;1;1";
    for inline_rows in [0, 2] {
        let mut app = FocusProbe::default();
        let options = Options {
            mouse: inline_rows == 0,
            terminal: TerminalOptions {
                inline_rows,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut s = TestScreen::new(&mut app, 16, 4, options)?;
        s.step(Duration::ZERO)?;
        s.feed(PREFIX);
        s.resize(14, 3)?;
        s.step(Duration::ZERO)?;

        // Inline screens ignore the mouse reports but still receive the CRLF.
        let mut want = Vec::new();
        for read in [b"M\r\n".as_slice(), b"\x1b[<0;1;1m\r\n"] {
            s.feed(read);
            if inline_rows != 0 {
                want.extend([enter(false); 2]);
            }
            assert_eq!(
                s.app().probe.events,
                want,
                "inline={inline_rows} after {read:?}"
            );
        }
        // A new read and a modified Enter remain intentional.
        s.feed(b"\r");
        s.feed(PREFIX);
        s.resize(16, 4)?;
        s.feed(b"M\x1b[13;5u");
        want.extend([enter(false), enter(true)]);
        assert_eq!(s.app().probe.events, want);
    }

    // A standalone Parser has no terminal read boundaries.
    let mut parser = Parser::new()?;
    let mut events = Vec::new();
    parser.feed(PREFIX, |e| events.push(e));
    parser.retire_pointer();
    parser.feed(b"M\r\n\x1b[<0;1;1m\r\n", |e| events.push(e));
    assert_eq!(events, [enter(false); 4]);
    Ok(())
}

#[test]
fn resize_retires_a_split_press_and_its_tail_only() -> Result<()> {
    use tidal_kit::{Button, MouseKind};
    let mouse = |button, kind| Event::Mouse {
        button,
        kind,
        x: 0,
        y: 0,
        mods: Modifiers::default(),
    };
    let mut app = Probe::default();
    let mut s = TestScreen::new(
        &mut app,
        80,
        24,
        Options {
            mouse: true,
            ..Options::default()
        },
    )?;
    s.step(Duration::ZERO)?;
    // Same packet boundary as NativeResize.test_split_click_across_resize.
    s.feed(b"\x1b[<0;1;1");
    s.resize(40, 5)?;
    s.step(Duration::ZERO)?;
    s.feed(b"M\x1b[<32;1;1M\x1b[<0;1;1m!");
    assert_eq!(
        s.app().events,
        [Event::Key {
            key: Key::Character('!'),
            mods: Modifiers::default()
        }]
    );

    // A valid capture must still receive its release across resize.
    s.feed(b"\x1b[<0;1;1M\x1b[<32;1");
    s.resize(80, 24)?;
    s.feed(b";1M\x1b[<0;1;");
    s.resize(40, 5)?;
    s.feed(b"1m");
    assert_eq!(
        &s.app().events[1..],
        [
            mouse(Button::Left, MouseKind::Press),
            mouse(Button::Left, MouseKind::Release),
        ]
    );

    // A lost release cannot poison a new press, even on the same button.
    s.feed(b"\x1b");
    s.resize(80, 24)?;
    s.feed(b"[<0;");
    s.feed(b"1;1M\x1b[<2;1;1M\x1b[<32;1;1M\x1b[<2;1;1m\x1b[<0;1;1M\x1b[<0;1;1m");
    assert_eq!(
        &s.app().events[3..],
        [
            mouse(Button::Right, MouseKind::Press),
            mouse(Button::Right, MouseKind::Release),
            mouse(Button::Left, MouseKind::Press),
            mouse(Button::Left, MouseKind::Release),
        ]
    );
    Ok(())
}

#[test]
fn resize_preserves_partial_text_and_paste() -> Result<()> {
    let mut app = FocusProbe::default();
    let mut s = TestScreen::new(&mut app, 80, 24, Options::default())?;
    s.feed(b"\xe6");
    s.resize(40, 5)?;
    s.feed(b"\xb5\xb7\x1b[20");
    s.resize(80, 24)?;
    s.feed(b"0~\x1b[<0;");
    s.resize(40, 5)?;
    s.feed(b"1;1M\x1b[20");
    s.resize(80, 24)?;
    s.feed(b"1~");
    let mut expected = vec![
        Event::Key {
            key: Key::Character('海'),
            mods: Modifiers::default(),
        },
        Event::PasteBegin,
    ];
    expected.extend(b"\x1b[<0;1;1M".iter().copied().map(Event::PasteByte));
    expected.push(Event::PasteEnd);
    assert_eq!(s.app().probe.events, expected);
    Ok(())
}

#[test]
fn only_a_real_change_retires_a_partial_press() -> Result<()> {
    let mut app = Probe::default();
    let mut s = TestScreen::new(
        &mut app,
        8,
        2,
        Options {
            mouse: true,
            ..Options::default()
        },
    )?;
    s.feed(b"\x1b[<0;1;");
    s.dispatch(Event::Focus(false));
    s.feed(b"1M\x1b[<0;1;");
    s.dispatch(Event::Focus(true));
    s.feed(b"1M\x1b[<0;1;1m");
    assert_eq!(s.app().events, [Event::Focus(false), Event::Focus(true)]);
    s.feed(b"\x1b[<0;1;");
    s.dispatch(Event::Focus(true));
    s.resize(8, 2)?;
    assert_eq!(s.resize(0, 1), Err(Error::InvalidSize));
    s.feed(b"1M");
    assert!(matches!(
        s.app().events.last(),
        Some(Event::Mouse {
            kind: tidal_kit::MouseKind::Press,
            ..
        })
    ));
    Ok(())
}

#[test]
fn feed_tracks_the_painted_owner_and_pointer_layout_per_read() -> Result<()> {
    use tidal_kit::{FocusRegion, FocusRouter, Rect};
    struct Form {
        router: FocusRouter,
        events: Vec<Event>,
        text: Vec<(u32, u8)>,
        confirmed: Vec<u32>,
    }
    impl App for Form {
        fn focused_input(&self) -> bool {
            true
        }
        fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
            let id = if ui.width() >= 60 { 1 } else { 2 };
            self.router.sync(
                ui,
                &[
                    FocusRegion::new(id, Rect::new(0, 0, ui.width(), 1)).capture(),
                    FocusRegion::new(3, Rect::new(0, 1, ui.width(), 1)),
                ],
                false,
            )
        }
        fn wake(&mut self) -> Action {
            self.router.invalidate();
            Action::Redraw
        }
        fn event(&mut self, event: Event) -> Action {
            self.events.push(event);
            let routed = self.router.route(event).unwrap();
            if let Event::PasteByte(b) = event {
                self.text.push((routed.target.unwrap(), b));
            }
            if let Some(id) = self.router.confirmed() {
                self.confirmed.push(id);
            }
            Action::Ignore
        }
    }

    let mut form = Form {
        router: FocusRouter::new(2)?,
        events: vec![],
        text: vec![],
        confirmed: vec![],
    };
    let mut s = TestScreen::new(
        &mut form,
        80,
        24,
        Options {
            mouse: true,
            ..Default::default()
        },
    )?;
    s.step(Duration::ZERO)?;
    s.feed(b"\x1b[200");
    s.resize(40, 5)?;
    s.step(Duration::ZERO)?;
    s.feed(b"~OLD\x1b[201~\r");
    assert!(s.app().events.is_empty());
    s.feed(b"\r"); // A new read may submit.
    assert_eq!(s.app().confirmed, [2]);

    // Wake retires the hit map even when the painted bounds are identical.
    s.feed(b"\x1b[<0;1;1");
    s.wake();
    s.step(Duration::ZERO)?;
    s.feed(b"M\x1b[<0;1;1m");
    assert_eq!(s.app().events.len(), 1);
    s.feed(b"\x1b[<0;1;1");
    s.set_reduced_motion(true);
    s.step(Duration::ZERO)?;
    s.feed(b"M\x1b[<0;1;1m");
    assert_eq!(s.app().confirmed, [2, 2]);

    // Geometry alone changes. The keyboard owner survives the resize.
    s.feed(b"\x1b[200");
    s.resize(48, 5)?;
    s.step(Duration::ZERO)?;
    s.feed(b"~A\x1b[201~\r");
    assert_eq!(s.app().confirmed, [2, 2, 2]);
    s.feed(b"\t\x1b[200~B\x1b[201~\r");
    assert_eq!(s.app().text, [(2, b'A'), (3, b'B')]);
    assert_eq!(s.app().confirmed, [2, 2, 2, 3]);
    // The opener belongs to the owner after Tab, even across reads.
    s.feed(b"\t\x1b[200");
    s.feed(b"~ok\x1b[201~\r");
    assert_eq!(&s.app().text[2..], [(2, b'o'), (2, b'k')]);
    assert_eq!(s.app().confirmed, [2, 2, 2, 3, 2]);
    Ok(())
}
