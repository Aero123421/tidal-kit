use std::io::{self, Write};
use tidal_kit::{Attrs, Document, DocumentSpan, Rect, Style, Tidal, Wrap};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stdout().lock();
    let mut ui = Tidal::new(14, 3)?;
    let mut doc = Document::new("Send now\r\nTo 海 e\u{301}ast!!", 12, Wrap::Word)?;
    let anchor = doc.row(1)?.unwrap().range().start;
    let m = doc.find("E", anchor, 1)?[0].range();
    let sel = doc.selection(m.end, m.start)?;
    write!(
        out,
        "{anchor},{},{},{},{}\0{}\0",
        m.start,
        m.end,
        sel.start,
        sel.end,
        doc.selected_text(m.end, m.start)?
    )?;
    let link = Style::new(0x00aadd, 0).with(Attrs::UNDERLINE);
    doc.set_spans(&[DocumentSpan::new(13..16, link).with_tag(0x89abcdef)])?;
    let base = Style::new(0xffffff, 0);
    let mark = DocumentSpan::new(m, base.with(Attrs::REVERSE));

    for (width, clip) in [(12, 12), (6, 5)] {
        doc.reflow(width, Wrap::Word)?;
        let first = doc.locate(anchor)?.unwrap().row;
        let hit = doc.hit(4, first)?.unwrap();
        let area = Rect::new(1, 1, clip, 2);
        let count = doc.draw(&mut ui, area, first, base, Some(mark))?;
        write!(
            out,
            "{},{first},{},{},{},{count}\0{}\0",
            doc.rows(),
            hit.start,
            hit.end,
            hit.tag,
            ui.snapshot()?
        )?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
        doc.draw(&mut ui, area, first, base, Some(mark))?;
        assert!(ui.render()?.is_empty());
    }
    Ok(())
}
