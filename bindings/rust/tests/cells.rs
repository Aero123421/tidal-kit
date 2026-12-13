use std::time::Duration;
use tidal_kit::{
    ansi_width, Action, AnsiColors, AnsiOptions, App, Attrs, Error, Event, Mode, Options, Result,
    Style, TestScreen, TextArea, Theme, Tidal, MAX_TEXT_BYTES,
};

#[test]
fn read_clusters_and_anchor_custom_input_without_dirtying_diff() -> Result<()> {
    let mut ui = Tidal::new(10, 2)?;
    let style = Style::new(0x010203, 0x040506).with(Attrs::BOLD | Attrs::UNDERLINE);
    let emoji = "👩🏻‍❤️‍💋‍👨🏾";
    assert_eq!(emoji.chars().count(), 10);
    ui.text(1, 1, emoji, style)?;
    ui.text(3, 1, "e\u{301}", style)?;
    assert_eq!(ui.text_cursor(), None);
    ui.set_text_cursor(Some((1, 1)))?;
    ui.render()?;
    let first = ui.cell_at(1, 1).unwrap();
    assert_eq!((first.text(), first.width, first.style), (emoji, 2, style));
    let tail = ui.cell_at(2, 1).unwrap();
    assert_eq!((tail.text(), tail.width), ("", 0));
    assert_eq!(ui.cell_at(3, 1).unwrap().text(), "e\u{301}");
    assert_eq!(ui.cell_at(0, 2), None);
    assert_eq!(ui.cell_at(u32::MAX, 0), None);
    assert_eq!(ui.set_text_cursor(Some((10, 1))), Err(Error::InvalidCursor));
    assert_eq!(ui.text_cursor(), Some((1, 1)));
    assert!(ui.render()?.is_empty());
    ui.set_text_cursor(Some((3, 1)))?;
    assert!(!ui.render()?.is_empty());
    ui.set_text_cursor(None)?;
    assert_eq!(ui.text_cursor(), None);
    ui.set_text_cursor(Some((0, 0)))?;
    ui.clear(0);
    assert_eq!(ui.text_cursor(), None);
    assert_eq!(first.text(), emoji);
    Ok(())
}

#[test]
fn ansi_styles_stay_within_policy_and_controls_are_never_replayed() -> Result<()> {
    let mut ui = Tidal::new(8, 3)?;
    let line = "\x1b[2J\x1b]8;;https://example.org\x07\x1b[1;7;38;2;1;2;3;48;5;196mX\x1b]8;;\x07\x1b[m!\nmore";
    assert_eq!(ansi_width(line, 4)?, 2);
    let style = Style::new(0x456789, 0x123456);
    for (y, colors) in [AnsiColors::All, AnsiColors::Foreground, AnsiColors::Plain]
        .into_iter()
        .enumerate()
    {
        let options = AnsiOptions {
            style,
            colors,
            ..Default::default()
        };
        assert_eq!(ui.ansi_line(1, y as u32, 7, line, options)?, 2);
        assert_eq!(ui.cell_at(2, y as u32).unwrap().style, style);
    }
    let all = ui.cell_at(1, 0).unwrap().style;
    assert_eq!(
        all,
        Style::new(0x010203, 0xff0000).with(Attrs::BOLD | Attrs::REVERSE)
    );
    assert!(all.attrs.contains(Attrs::BOLD | Attrs::REVERSE));
    assert!(!all.attrs.contains(Attrs::BOLD | Attrs::STRIKE));
    assert_eq!(
        ui.cell_at(1, 1).unwrap().style,
        Style::new(0x010203, style.bg).with(Attrs::BOLD)
    );
    assert_eq!(ui.cell_at(1, 2).unwrap().style, style);
    assert_eq!(ui.snapshot()?, " X!     \n X!     \n X!     ");
    let bytes = String::from_utf8_lossy(ui.render()?);
    assert!(!bytes.contains("example.org") && !bytes.contains("\x1b]"));
    Ok(())
}

#[test]
fn ansi_scroll_and_limits_apply_to_bytes_and_strings() -> Result<()> {
    let mut ui = Tidal::new(8, 1)?;
    let line = "海\tA\x1b[1m海";
    assert_eq!(ansi_width(line, 4)?, 7);
    assert_eq!(ansi_width(line, 0)?, 6);
    let opts = AnsiOptions {
        scroll: 1,
        ..Default::default()
    };
    ui.text(0, 0, "........", Style::default())?;
    assert_eq!(ui.ansi_line(0, 0, 5, line, opts)?, 5);
    assert_eq!(ui.snapshot()?, "   A ...");
    assert!(ui.cell_at(4, 0).unwrap().style.attrs.contains(Attrs::BOLD));
    let raw = b"X\xff\r\0Y\nZ";
    assert_eq!(ansi_width(raw, 4)?, 3);
    assert_eq!(ui.ansi_line(5, 0, u32::MAX, raw, Default::default())?, 3);
    assert_eq!(ui.snapshot()?, "   A X�Y");
    let mut large = vec![b'A'; MAX_TEXT_BYTES];
    assert_eq!(ansi_width(&large, 4)?, MAX_TEXT_BYTES as u32);
    large.push(b'!');
    assert_eq!(ansi_width(&large, 4), Err(Error::TextTooLong));
    assert_eq!(ui.ansi_line(0, 0, 8, &large, opts), Err(Error::TextTooLong));
    assert_eq!(ui.snapshot()?, "   A X�Y");
    Ok(())
}

#[test]
fn headless_check_tracks_a_wide_caret_with_no_text_change() -> Result<()> {
    struct Draft(TextArea);
    impl App for Draft {
        fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
            self.0.draw(ui, ui.area(), true, Theme::HIGH_CONTRAST_DARK)
        }
        fn event(&mut self, e: Event) -> Action {
            self.0.handle(e).unwrap();
            Action::Redraw
        }
    }
    let mut draft = Draft(TextArea::new("A海", 32)?);
    let mut screen = TestScreen::new(&mut draft, 8, 1, Options::default())?;
    let bytes = screen.step_bytes(Duration::ZERO)?.unwrap();
    assert!(String::from_utf8_lossy(bytes).contains("38;2;"));
    let label = screen.snapshot()?;
    assert_eq!(screen.text_cursor(), Some((3, 0)));
    screen.set_mode(Mode::Mono)?;
    let frame = String::from_utf8_lossy(screen.step_bytes(Duration::ZERO)?.unwrap());
    assert!(!frame.contains("38;") && !frame.contains("48;"));
    assert!(frame.contains(";7m"));
    screen.feed(b"\x1b[D");
    assert!(screen.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(screen.snapshot()?, label);
    assert_eq!(screen.text_cursor(), Some((1, 0)));
    let caret = screen.cell_at(1, 0).unwrap();
    assert_eq!((caret.text(), caret.width), ("海", 2));
    assert_eq!(caret.style.fg, Theme::HIGH_CONTRAST_DARK.accent);
    assert!(caret.style.attrs.contains(Attrs::REVERSE));
    assert!(!screen
        .cell_at(3, 0)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::REVERSE));
    assert_eq!(screen.step_bytes(Duration::ZERO)?, None);
    Ok(())
}
