use tidal_kit::{
    AnsiColors, AnsiFindOptions, Attrs, IndexedAnsiLine, IndexedAnsiOptions, Style, Tidal,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let overlap = IndexedAnsiLine::new("aba\x1b[31mba ABA", 4)?;
    let mut options = AnsiFindOptions::default();
    assert_eq!(overlap.find_with_options("aba", options)?, Some(0..3));
    options.backward = true;
    assert_eq!(overlap.find_with_options("aba", options)?, Some(6..9));
    options.case_sensitive = true;
    assert_eq!(overlap.find_with_options("aba", options)?, Some(2..5));

    let mut ui = Tidal::new(14, 2)?;
    let first = IndexedAnsiLine::new(
        "!\t\x1b]0;hidden\x07\x1b[31mX\0E\x1b[32mRR\x1b[0mOR海 details\nskip",
        4,
    )?;
    let second = IndexedAnsiLine::new(format!("\x1b[34m{}tail海", "x".repeat(12288)), 4)?;
    let hit = first.find("error海")?.ok_or("missing hit")?;
    assert!(first.find("hidden")?.is_none() && first.find("skip")?.is_none());
    let mark = Style::new(0x123456, 0xabcdef).with(Attrs::BOLD);
    let n = ui.indexed_ansi_line(
        0,
        0,
        14,
        &first,
        &IndexedAnsiOptions {
            ellipsis: true,
            highlight: Some(hit.clone()),
            highlight_style: Some(mark),
            ..Default::default()
        },
    )?;
    let m = ui.indexed_ansi_line(
        0,
        1,
        14,
        &second,
        &IndexedAnsiOptions {
            colors: AnsiColors::Foreground,
            scroll: second.width() - 14,
            ..Default::default()
        },
    )?;
    for x in [5, 7, 10] {
        assert_eq!(ui.cell_at(x, 0).unwrap().style, mark);
    }
    let fg = |x, y| ui.cell_at(x, y).unwrap().style.fg;
    print!(
        "{}|{}|{}|{n}|{}|{m}|{}|{}|{}\n{}\n\0",
        first.width(),
        hit.start,
        hit.end,
        second.width(),
        fg(4, 0),
        fg(7, 0),
        fg(0, 1),
        ui.snapshot()?
    );
    Ok(())
}
