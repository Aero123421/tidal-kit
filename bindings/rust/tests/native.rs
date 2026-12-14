use std::io;
use tidal_kit::*;
#[test]
fn text_lifetime_and_resize() -> Result<()> {
    let mut ui = Tidal::new(30, 4)?;
    let s = Style::default().with(Attrs::BOLD | Attrs::ITALIC);
    ui.panel(Rect::new(0, 0, 30, 4), s);
    assert_eq!(measure("海e\u{301}")?, 3);
    assert_eq!(ui.text_clipped(2, 1, 2, "a海", s)?, 1);
    assert_eq!(ui.text(29, 1, "猫", s)?, 0);
    ui.text(2, 2, "海\x1b]source\x07", s)?;
    let bytes = ui.render()?.to_owned();
    let data = std::str::from_utf8(&bytes).unwrap();
    assert!(data.contains("海") && !data.contains("\x1b]") && !data.contains('\x07'));
    assert!(ui.render()?.is_empty());
    ui.invalidate();
    assert_eq!(ui.render()?, bytes);
    assert_eq!(ui.resize(0, 2), Err(Error::InvalidSize));
    assert_eq!((ui.width(), ui.height()), (30, 4));
    assert!(ui.render()?.is_empty());
    ui.resize(12, 3)?;
    ui.set_mode(Mode::Mono)?;
    assert!(!std::str::from_utf8(ui.render()?).unwrap().contains("38;"));
    Ok(())
}
#[test]
fn direct_and_batch_agree() -> Result<()> {
    let mut a = Tidal::new(32, 8)?;
    let mut b = Tidal::new(32, 8)?;
    let mut batch = Batch::new();
    let style = Style::new(0x74edbc, 0x090b1f);
    let r = Rect::new(0, 0, 32, 8);
    a.fill(r, ' ', style);
    batch.fill(r, ' ', style)?;
    a.text(0, 1, "日本語", style)?;
    batch.text(0, 1, 32, "日本語", style)?;
    a.text(9, 1, "hello", style)?;
    batch.text(9, 1, 23, "hello", style)?;
    a.line((1, 12), (49, 19), style.fg);
    batch.line((1, 12), (49, 19), style.fg)?;
    a.progress(2, 6, 24, 0.678, style);
    batch.progress(2, 6, 24, 0.678, style)?;
    assert_eq!(batch.len(), 5);
    b.submit(&batch)?;
    assert_eq!(a.render()?, b.render()?);
    batch.clear();
    assert!(batch.is_empty());
    b.submit(&batch)?;
    assert!(b.render()?.is_empty());
    Ok(())
}
#[test]
fn size_text_and_record_limits() -> Result<()> {
    assert!(matches!(Tidal::new(u32::MAX, 2), Err(Error::InvalidSize)));
    assert!(matches!(Tidal::new(1024, 1025), Err(Error::InvalidSize)));
    assert_eq!(
        measure(&"x".repeat(MAX_TEXT_BYTES + 1)),
        Err(Error::TextTooLong)
    );
    let mut batch = Batch::new();
    for _ in 0..MAX_RECORDS {
        batch.line((0, 0), (1, 1), 0)?;
    }
    assert_eq!(batch.line((0, 0), (1, 1), 0), Err(Error::BatchFull));
    assert_eq!(batch.len(), MAX_RECORDS);
    let mut ui = Tidal::new(20, 300)?;
    let _ = ui.render()?;
    assert_eq!(ui.submit(&batch), Err(Error::BatchRejected));
    assert!(ui.render()?.is_empty());
    Ok(())
}
#[test]
fn write_failure_requests_repaint() -> Result<()> {
    let mut ui = Tidal::new(40, 9)?;
    let mut tiny = [0u8; 4];
    assert_eq!(
        ui.present(&mut &mut tiny[..]).unwrap_err().kind(),
        io::ErrorKind::WriteZero
    );
    let mut out = Vec::new();
    assert!(ui.present(&mut out).unwrap() > 40 * 9);
    assert_eq!(ui.present(&mut out).unwrap(), 0);
    assert_eq!(
        ui.present_inline(&mut &mut tiny[..]).unwrap_err().kind(),
        io::ErrorKind::WriteZero
    );
    out.clear();
    assert!(ui.present_inline(&mut out).unwrap() > 40 * 9);
    assert!(out.starts_with(b"\r\x1b[0m\x1b[J") && out.ends_with(b"\r\x1b[8A"));
    assert!(ui.render_inline()?.is_empty());
    assert!(ui.render()?.starts_with(b"\x1b[1;1H"));
    Ok(())
}
#[test]
fn live_size_checks_each_output_stream() {
    use io::IsTerminal;
    for (stream, is_tty) in [
        (LiveStream::Stdout, io::stdout().is_terminal()),
        (LiveStream::Stderr, io::stderr().is_terminal()),
    ] {
        let size = stream.size();
        if !is_tty {
            assert_eq!(size, None);
        }
        if let Some((cols, rows)) = size {
            assert!(cols > 0 && rows > 0);
        }
    }
}

#[test]
fn live_status_and_plain_output() -> Result<()> {
    use Live::{Clear, Finish, Log, Update};
    use LiveMode::{Plain, Tty};

    let mut ui = Tidal::new(16, 2)?;
    ui.text(0, 0, "Build 海  ", Style::default())?;
    assert!(ui.render_live(Clear, Tty)?.is_empty());
    assert!(ui.render_live(Update, Plain)?.is_empty());
    let first = ui.render_live(Update, Tty)?.to_owned();
    assert!(std::str::from_utf8(&first).unwrap().contains("Build 海"));
    let log = ui.render_live(Log("line\r\n\x1b[2J"), Plain)?;
    assert!(log.starts_with(b"line") && log.ends_with(b"\n"));
    assert!(!log[..log.len() - 1].iter().any(u8::is_ascii_control));
    assert_eq!(ui.render_live(Finish, Plain)?, "Build 海\n\n".as_bytes());
    assert!(ui.render_live(Clear, Plain)?.is_empty());
    assert_eq!(
        ui.render_live(Log(&"x".repeat(MAX_TEXT_BYTES + 1)), Tty),
        Err(Error::TextTooLong)
    );
    assert!(ui.render_live(Update, Tty)?.is_empty());
    let logged = std::str::from_utf8(ui.render_live(Log("step"), Tty)?).unwrap();
    assert!(logged.contains("step") && logged.contains("Build 海"));
    assert!(!ui.render_live(Finish, Tty)?.is_empty());
    assert!(ui.render_live(Clear, Tty)?.is_empty());
    assert_eq!(ui.render_live(Update, Tty)?, first);
    assert!(!ui.render_live(Clear, Tty)?.is_empty());
    Ok(())
}

#[test]
fn failed_live_write_forces_repaint() -> Result<()> {
    let mut ui = Tidal::new(20, 1)?;
    ui.text(0, 0, "Building", Style::default())?;
    let mut tiny = [0u8; 2];
    let error = ui
        .present_live(&mut &mut tiny[..], Live::Update, LiveMode::Tty)
        .unwrap_err();
    assert_eq!(error.kind(), io::ErrorKind::WriteZero);
    let mut sink = Vec::new();
    let n = ui
        .present_live(&mut sink, Live::Update, LiveMode::Tty)
        .unwrap();
    assert_eq!(n, sink.len());
    assert!(std::str::from_utf8(&sink).unwrap().contains("Building"));
    Ok(())
}

#[test]
fn keyboard_mouse_focus_and_bracketed_paste() -> Result<()> {
    let mut p = Parser::new()?;
    let mut events = Vec::new();
    for byte in "海\x1b[I\x1b[<0;12;3M\x1b[200~\x1b[\x03\x1b[201~\x1b".bytes() {
        p.feed(&[byte], |e| events.push(e));
    }
    p.timeout(|e| events.push(e));
    let mods = Modifiers {
        ctrl: false,
        alt: false,
        shift: false,
    };
    assert_eq!(
        events,
        [
            Event::Key {
                key: Key::Character('海'),
                mods
            },
            Event::Focus(true),
            Event::Mouse {
                kind: MouseKind::Press,
                button: Button::Left,
                x: 11,
                y: 2,
                mods
            },
            Event::PasteBegin,
            Event::PasteByte(27),
            Event::PasteByte(b'['),
            Event::PasteByte(3),
            Event::PasteEnd,
            Event::Key {
                key: Key::Escape,
                mods
            },
        ]
    );
    p.feed(b"\x1b[", |_| panic!());
    p.reset()?;
    p.timeout(|_| panic!());
    Ok(())
}

#[test]
fn preserves_hangul_and_long_emoji_at_the_right_edge() -> Result<()> {
    let source = "한🧑🏻‍❤️‍💋‍🧑🏼";
    let mut ui = Tidal::new(4, 1)?;
    assert_eq!(measure(source)?, 4);
    assert_eq!(ui.text(0, 0, source, Style::default())?, 4);
    assert_eq!(ui.snapshot()?, source);
    let frame = std::str::from_utf8(ui.render()?).unwrap();
    assert!(frame.contains("🧑🏻‍❤️‍💋‍🧑🏼"));
    assert!(ui.render()?.is_empty());
    Ok(())
}

#[test]
fn svg_owns_escaped_text_and_preserves_frame_state() -> Result<()> {
    let mut ui = Tidal::new(8, 1)?;
    ui.render()?;
    ui.text(0, 0, "海<&⠉", Style::new(0x123456, 0))?;
    let first = ui.snapshot_svg(SvgOptions::default())?;
    for token in [
        "<svg ",
        "viewBox=\"0 0 80 20\"",
        "#123456",
        "海",
        "&lt;",
        "&amp;",
        "⠉",
    ] {
        assert!(first.contains(token), "{token} missing in {first}");
    }
    let dots = ui.snapshot_svg(SvgOptions { vector_dots: true })?;
    assert_eq!(dots.matches("<circle ").count(), 2);
    assert!(!dots.contains('⠉'));
    assert!(std::str::from_utf8(ui.render()?).unwrap().contains('海'));
    ui.set_mode(Mode::Mono)?;
    ui.render()?;
    assert!(!ui.snapshot_svg(SvgOptions::default())?.contains("#123456"));
    assert!(ui.render()?.is_empty());
    drop(ui);
    assert!(first.contains('⠉'));
    Ok(())
}

#[test]
fn snapshot_owns_plain_text_and_preserves_pending_diff() -> Result<()> {
    let mut ui = Tidal::new(6, 2)?;
    let style = Style::default().with(Attrs::BOLD);
    ui.text(1, 0, "海e\u{301}", style)?;
    ui.text(0, 1, "👩‍💻!", style)?;
    let first = ui.snapshot()?;
    assert_eq!(first, " 海e\u{301}  \n👩‍💻!   ");
    assert!(!ui.render()?.is_empty());
    assert_eq!(ui.snapshot()?, first);
    assert!(ui.render()?.is_empty());
    ui.text(5, 1, "X", style)?;
    assert!(ui.snapshot()?.ends_with('X'));
    assert!(ui.render()?.contains(&b'X'));
    assert!(ui.render()?.is_empty());
    ui.resize(1, 1)?;
    assert_eq!(ui.snapshot()?, " ");
    drop(ui);
    assert_eq!(first, " 海e\u{301}  \n👩‍💻!   ");
    Ok(())
}

#[test]
fn rejects_invalid_app_input_before_opening_a_terminal() {
    struct Noop;
    impl App for Noop {
        fn draw(&mut self, _: &mut Tidal) -> Result<()> {
            unreachable!()
        }
        fn event(&mut self, _: Event) -> Action {
            unreachable!()
        }
    }
    let options = Options {
        tick_interval: std::time::Duration::MAX,
        ..Options::default()
    };
    assert_eq!(run(&mut Noop, options), Err(Error::InvalidInterval));
    for labels in [
        vec![],
        vec!["a\0b"],
        vec![""; 16385],
        vec![&"a".repeat(MAX_TEXT_BYTES)],
    ] {
        assert_eq!(pick(&labels), Err(Error::InvalidLabels));
    }
}
