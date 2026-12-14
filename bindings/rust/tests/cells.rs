use std::time::Duration;
use tidal_kit::{
    ansi_width, color_scale, contrast_ratio, indexed_color, ink, wrapped_height, Action,
    AnsiColors, AnsiOptions, App, Attrs, Error, Event, IndexedColor, Mode, Oklch, Options, Rect,
    Result, Style, TestScreen, TextArea, Theme, Tidal, Wrap, MAX_TEXT_BYTES,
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

#[test]
fn oklch_round_trips_srgb_including_the_outer_blue_lobe() -> Result<()> {
    let red = Oklch::from_rgb(0xff0000)?;
    assert!((red.l - 0.62795536).abs() < 1e-7);
    assert!((red.c - 0.25768331).abs() < 1e-7);
    assert!((red.h - 29.233885).abs() < 1e-5);
    for rgb in [0xff0000, 0x00ff00, 0x0000ff, 0x69e1e5, 0xffc18f] {
        let color = Oklch::from_rgb(rgb)?;
        assert!(color.in_gamut());
        assert_eq!(color.to_rgb(), rgb);
    }
    for gray in 0..=255 {
        let rgb = gray * 0x010101;
        let color = Oklch::from_rgb(rgb)?;
        assert_eq!((color.c, color.h), (0.0, 0.0));
        assert_eq!(color.to_rgb(), rgb);
    }
    let blue = Oklch::from_rgb(0x0000ff)?;
    assert!(Oklch::max_chroma(blue.l, blue.h) < 0.28 && 0.28 < blue.c);
    assert!(!Oklch { c: 0.28, ..blue }.in_gamut());
    Ok(())
}

#[test]
fn chroma_mapping_wraps_hue_and_handles_nonfinite_components() {
    for h in [-630.0, 90.0, 450.0] {
        let color = Oklch { l: 0.6, c: 0.2, h };
        let c = Oklch::max_chroma(color.l, h);
        assert!((c - 0.12261436).abs() < 1e-7);
        assert!(Oklch { c, ..color }.in_gamut());
        assert!(!color.in_gamut());
        assert_eq!(color.to_rgb(), 0x9d7c00);
    }
    let base = Oklch {
        l: 0.5,
        c: 0.1,
        h: 0.0,
    };
    for bad in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        let hue = Oklch { h: bad, ..base };
        assert!(!hue.in_gamut());
        assert_eq!(hue.to_rgb(), base.to_rgb());
        assert_eq!(
            Oklch::max_chroma(base.l, bad),
            Oklch::max_chroma(base.l, 0.0)
        );
        assert_eq!(Oklch::max_chroma(bad, 0.0), 0.0);
        assert_eq!(Oklch { l: bad, ..base }.to_rgb(), 0);
        assert_eq!(Oklch { c: bad, ..base }.to_rgb(), 0x636363);
    }
    assert_eq!(Oklch { l: 1.5, ..base }.to_rgb(), 0xffffff);
    assert_eq!(Oklch { c: -1.0, ..base }.to_rgb(), 0x636363);
}

#[test]
fn indexed_color_matches_rendered_foreground_and_background() -> Result<()> {
    for rgb in [0x1000000, u32::MAX] {
        assert_eq!(Oklch::from_rgb(rgb), Err(Error::InvalidRgb));
        assert_eq!(indexed_color(rgb), Err(Error::InvalidRgb));
    }
    for (rgb, index, color) in [
        (0, 16, 0),
        (0xfe0201, 196, 0xff0000),
        (0xffffff, 231, 0xffffff),
        (0x0d0d0d, 232, 0x080808), // Tie with slot 233.
        (0x111111, 233, 0x121212),
    ] {
        assert_eq!(indexed_color(rgb)?, IndexedColor { index, color });
    }
    let mut ui = Tidal::new(1, 1)?;
    ui.set_mode(Mode::Indexed)?;
    let style = Style::new(0xfe0201, 0x111111);
    ui.text(0, 0, "X", style)?;
    let bytes = String::from_utf8_lossy(ui.render()?);
    assert!(bytes.contains(&format!("38;5;{}", indexed_color(style.fg)?.index)));
    assert!(bytes.contains(&format!("48;5;{}", indexed_color(style.bg)?.index)));
    Ok(())
}

#[test]
fn perceptual_scale_and_ink_follow_the_active_output_mode() -> Result<()> {
    let stops = [0, 0xffffff];
    assert_eq!(color_scale(&stops, 3)?, [0, 0x636363, 0xffffff]);
    assert_eq!(color_scale(&stops, 1)?, [0]);
    assert_eq!(color_scale(&[0xff123456], 3)?, [0x123456; 3]);
    let authored = [0x263448, 0xf1f1f1, 0xc94c35];
    assert_eq!(color_scale(&authored, 5)?[2], authored[1]);
    for (input, len) in [
        (&[][..], 1),
        (&[1; 257], 1),
        (&stops, 0),
        (&stops, 65_537),
        (&stops, usize::MAX),
    ] {
        assert_eq!(color_scale(input, len), Err(Error::InvalidColorScale));
    }
    let mut ui = Tidal::new(4, 2)?;
    assert_eq!(ui.mode(), Mode::Rgb);
    assert_eq!(contrast_ratio(0, 0xffffff, ui.mode()), Some(21.0));
    assert_eq!(ink(0x202030, 0, 0xffffff, ui.mode()), 0xffffff);
    assert_eq!(ink(0x757575, 0, 0xffffff, ui.mode()), 0xffffff);
    ui.set_mode(Mode::Indexed)?;
    ui.resize(8, 3)?;
    assert_eq!(contrast_ratio(0x111111, 0x121212, ui.mode()), Some(1.0));
    assert_eq!(ink(0x757575, 0, 0xffffff, ui.mode()), 0);
    assert_eq!(ink(0xffffff, 0x111111, 0x121212, ui.mode()), 0x111111);
    ui.set_mode(Mode::Mono)?;
    assert_eq!(contrast_ratio(0, 0xffffff, ui.mode()), None);
    assert_eq!(ink(0, 0x123456, 0xffffff, ui.mode()), 0x123456);
    Ok(())
}

#[test]
fn wrapped_rows_clip_to_the_pane_and_preserve_code_indentation() -> Result<()> {
    let mut ui = Tidal::new(5, 3)?;
    let style = Style::new(0xffffff, 0x123456).with(Attrs::REVERSE);
    let text = "a   b\r\n\r👩‍💻e\u{301}\n海\r";
    assert_eq!(wrapped_height(text, 3, None, Wrap::Glyph)?, 5);
    assert_eq!(wrapped_height(text, 3, Some(2), Wrap::Glyph)?, 2);
    let area = Rect::new(2, 0, 8, 5);
    ui.fill(ui.area(), '#', Style::default());
    assert_eq!(ui.wrapped_text(area, text, 1, Wrap::Glyph, style)?, 3);
    let expected = "## b#\n#####\n##👩‍💻e\u{301}";
    assert_eq!(ui.snapshot()?, expected);
    assert_eq!(ui.cell_at(2, 0).unwrap().style, style);
    assert_eq!(ui.cell_at(3, 2).unwrap().width, 0);
    assert_eq!(
        ui.wrapped_text(area, text, u32::MAX, Wrap::Glyph, style)?,
        0
    );
    assert_eq!(ui.snapshot()?, expected);
    assert_eq!(ui.wrapped_text(area, "a   b", 1, Wrap::Word, style)?, 1);
    assert_eq!(ui.cell_at(2, 0).unwrap().text(), "b");
    assert_eq!(wrapped_height("手順 CLIを開く", 8, None, Wrap::Word)?, 3);
    assert_eq!(wrapped_height("手順 CLIを開く", 8, None, Wrap::Prose)?, 2);
    for wrap in [Wrap::Word, Wrap::Glyph, Wrap::Prose] {
        assert_eq!(wrapped_height("海\r\n", 1, None, wrap)?, 1);
    }
    let narrow = Rect::new(0, 0, 1, 3);
    assert_eq!(ui.wrapped_text(narrow, "海\r\n", 0, Wrap::Glyph, style)?, 1);
    assert_eq!(ui.cell_at(0, 0).unwrap().text(), "…");
    Ok(())
}

#[test]
fn wrapping_handles_empty_and_bounded_input() -> Result<()> {
    let mut ui = Tidal::new(3, 1)?;
    let wrap = Wrap::default();
    assert_eq!(wrap, Wrap::Word);
    assert_eq!(wrapped_height("", 10, None, wrap)?, 0);
    assert_eq!(wrapped_height("x", 0, None, wrap)?, 0);
    assert_eq!(wrapped_height("x", 8192, Some(0), wrap)?, 0);
    assert_eq!(
        wrapped_height("x", 8193, None, wrap),
        Err(Error::InvalidWrapWidth)
    );
    let mut text = "x".repeat(MAX_TEXT_BYTES);
    assert_eq!(wrapped_height(&text, 3, Some(1), wrap)?, 1);
    text.push('x');
    assert_eq!(
        wrapped_height(&text, 3, None, wrap),
        Err(Error::TextTooLong)
    );
    assert_eq!(
        ui.wrapped_text(ui.area(), &text, 0, wrap, Style::default()),
        Err(Error::TextTooLong)
    );
    Ok(())
}
