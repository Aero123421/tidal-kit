use tidal_kit::{
    AnsiColors, AnsiFindOptions, AnsiOptions, Attrs, Error, IndexedAnsiLine, IndexedAnsiOptions,
    Rect, Result, Style, Tidal, MAX_TEXT_BYTES,
};

#[test]
fn matches_use_visible_columns_and_survive_the_source() -> Result<()> {
    let mut source =
        b"\x1b]8;;https://secret.invalid\x07S\x00\x1b[31mt\x1b[0mArT\x1b]8;;\x07\t".to_vec();
    source.extend_from_slice("東\x1b[1m京\x1b[0mK!\x1b[2J\nnext".as_bytes());
    let line = IndexedAnsiLine::new(&source, 4)?;
    source.fill(b'x');
    assert_eq!(line.width(), 14);
    assert_eq!(line.find("start")?, Some(0..5));
    assert_eq!(line.find("   東")?, Some(5..10));
    assert_eq!(line.find("東京k")?, Some(8..13));
    for query in ["", "secret", "31m", "next", "\0"] {
        assert_eq!(line.find(query)?, None);
    }

    let mut ui = Tidal::new(8, 2)?;
    ui.fill(ui.area(), '#', Style::default());
    let base = Style::new(0xeeeeee, 0x123456).with(Attrs::ITALIC);
    let mut opts = IndexedAnsiOptions {
        style: base,
        scroll: 8,
        highlight: line.find("東京")?,
        colors: AnsiColors::Plain,
        ellipsis: true,
        ..Default::default()
    };
    let area = Rect::new(1, 0, 5, 1);
    {
        let mut pane = ui.view(area);
        assert_eq!(pane.indexed_ansi_line(0, 1, 9, &line, &opts)?, 0);
        assert_eq!(pane.indexed_ansi_line(0, 0, 9, &line, &opts)?, 5);
    }
    assert_eq!(ui.snapshot()?, "#東京…##\n########");
    for x in [1, 3] {
        assert_eq!(
            ui.cell_at(x, 0).unwrap().style,
            Style::new(base.bg, base.fg)
        );
    }
    assert_eq!(ui.cell_at(5, 0).unwrap().style, base);
    ui.render()?;
    ui.view(area).indexed_ansi_line(0, 0, 5, &line, &opts)?;
    assert!(ui.render()?.is_empty());

    opts.scroll = 9; // Start inside a wide glyph.
    opts.highlight_style = Some(Style::new(1, 2).with(Attrs::UNDERLINE));
    assert_eq!(ui.indexed_ansi_line(0, 1, 5, &line, &opts)?, 5);
    assert_eq!(
        ui.cell_at(1, 1).unwrap().style,
        opts.highlight_style.unwrap()
    );
    assert_eq!(ui.cell_at(4, 1).unwrap().text(), "!");
    opts.scroll = 0;
    assert_eq!(ui.indexed_ansi_line(7, 0, 8, &line, &opts)?, 1);
    drop(line);
    assert_eq!(ui.cell_at(7, 0).unwrap().text(), "…");
    Ok(())
}

#[test]
fn find_options_select_visible_columns_without_changing_defaults() -> Result<()> {
    let line = IndexedAnsiLine::new("海K\tK\x1b[31mK\nK", 4)?;
    let exact = AnsiFindOptions {
        case_sensitive: true,
        backward: false,
    };
    let last = AnsiFindOptions {
        backward: true,
        ..Default::default()
    };
    assert_eq!(line.find_with_options("k", exact)?, None);
    assert_eq!(line.find_with_options("K", exact)?, Some(4..5));
    assert_eq!(line.find_with_options("kk", last)?, Some(4..6));
    assert_eq!(line.find_with_options("K", last)?, Some(5..6));
    assert_eq!(line.find_with_options("", last)?, None);
    assert_eq!(
        line.find_with_options("k", Default::default())?,
        line.find("k")?
    );
    assert_eq!(line.find("k")?, Some(2..3));
    Ok(())
}

#[test]
fn indexed_seeks_restore_sgr_and_tabs_across_checkpoints() -> Result<()> {
    let text = format!("\x1b[1;7;32;41m{}\t海\x1b[m!", "a".repeat(9000));
    let line = IndexedAnsiLine::new(&text, 8)?;
    assert_eq!(line.width(), 9011);
    let mut ui = Tidal::new(10, 2)?;
    for colors in [AnsiColors::All, AnsiColors::Foreground, AnsiColors::Plain] {
        for scroll in [9001, 4095, 0, 8997, 9009, 9011, u32::MAX] {
            ui.clear(0);
            let once = AnsiOptions {
                scroll,
                colors,
                tab_stop: 8,
                ..Default::default()
            };
            let opts = IndexedAnsiOptions {
                scroll,
                colors,
                ..Default::default()
            };
            let n = ui.ansi_line(0, 0, 10, &text, once)?;
            assert_eq!(ui.indexed_ansi_line(0, 1, 10, &line, &opts)?, n);
            for x in 0..10 {
                assert_eq!(ui.cell_at(x, 0), ui.cell_at(x, 1));
            }
        }
    }
    Ok(())
}

#[test]
fn indexed_limits_and_invalid_draws_are_atomic() -> Result<()> {
    assert_eq!(IndexedAnsiLine::new([], 4)?.width(), 0);
    assert_eq!(IndexedAnsiLine::new(b"\t\xff", 0)?.find("�")?, Some(1..2));
    let mut bytes = vec![b'a'; MAX_TEXT_BYTES];
    let line = IndexedAnsiLine::new(&bytes, 4)?;
    bytes[0] = b'\n';
    bytes.push(b'x');
    assert_eq!(
        IndexedAnsiLine::new(bytes, 4).unwrap_err(),
        Error::TextTooLong
    );
    assert_eq!(line.width(), MAX_TEXT_BYTES as u32);
    assert_eq!(line.find(&"A".repeat(512))?, Some(0..512));
    assert_eq!(line.find(&"A".repeat(513)), Err(Error::InvalidFilter));

    let mut ui = Tidal::new(2, 1)?;
    ui.render()?;
    let mut opts = IndexedAnsiOptions::default();
    for (start, end) in [(2, 1), (0, line.width() + 1)] {
        opts.highlight = Some(start..end);
        assert_eq!(
            ui.indexed_ansi_line(0, 0, 1, &line, &opts),
            Err(Error::Render)
        );
    }
    opts.highlight = Some(0..1);
    opts.highlight_style = Some(Style::new(1 << 24, 0));
    assert_eq!(
        ui.indexed_ansi_line(0, 0, 1, &line, &opts),
        Err(Error::Render)
    );
    assert!(ui.render()?.is_empty());
    opts = IndexedAnsiOptions {
        scroll: line.width() - 1,
        ellipsis: true,
        ..Default::default()
    };
    assert_eq!(ui.indexed_ansi_line(0, 0, 1, &line, &opts)?, 1);
    assert_eq!(ui.snapshot()?, "a ");
    Ok(())
}
