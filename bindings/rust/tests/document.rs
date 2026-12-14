use tidal_kit::{
    Attrs, Document, DocumentPosition, DocumentRange, DocumentSpan, Error, Rect, Result, Style,
    Tidal, Wrap, MAX_TEXT_BYTES,
};

#[test]
fn owns_text_and_reflows_without_invalidating_bytes_or_tags() -> Result<()> {
    let mut doc = Document::new(&String::from("abc   海\r\n"), 3, Wrap::Word)?;
    let source = doc.text().as_ptr();
    doc.set_spans(&[DocumentSpan::new(6..9, Style::default()).with_tag(u32::MAX)])?;
    assert_eq!(doc.rows(), 2);
    let first = doc.row(0)?.unwrap();
    assert_eq!((first.range(), first.next), (0..3, 6));
    assert_eq!(doc.locate(5)?, Some(DocumentPosition { row: 0, column: 3 }));
    let last = doc.row(1)?.unwrap();
    assert_eq!((last.range(), last.next), (6..9, 11));
    assert_eq!(
        doc.locate(11)?,
        Some(DocumentPosition { row: 1, column: 2 })
    );
    assert_eq!(doc.row(2)?, None);
    assert_eq!(doc.hit(0, 1)?, doc.hit(1, 1)?);
    assert_eq!(doc.hit(2, 1)?, None);
    assert_eq!(doc.reflow(0, Wrap::Glyph)?, 0);
    assert_eq!(doc.row(0)?, None);
    assert_eq!(doc.locate(0)?, None);
    assert_eq!(doc.hit(0, 0)?, None);
    assert_eq!(doc.selected_text(10, 9)?, "\r\n");
    assert_eq!(doc.find("海", 0, 1)?[0].range(), 6..9);
    assert_eq!(doc.reflow(1, Wrap::Glyph)?, 7);
    assert_eq!(doc.text().as_ptr(), source);
    assert_eq!(doc.text(), "abc   海\r\n");
    let hit = doc.hit(0, 6)?.unwrap();
    assert_eq!((hit.range(), hit.tag), (6..9, u32::MAX));
    let mut ui = Tidal::new(1, 1)?;
    assert_eq!(
        doc.draw(&mut ui, Rect::new(0, 0, 1, 1), 6, Style::default(), None)?,
        1
    );
    assert_eq!(ui.cell_at(0, 0).unwrap().text(), "…");
    Ok(())
}

#[test]
fn exact_matches_expand_only_for_selection_and_paint() -> Result<()> {
    let mut doc = Document::new("e\u{301}👩‍💻", 8, Wrap::Glyph)?;
    let accent = doc.find("\u{301}", 0, 1)?[0].range();
    assert_eq!(accent, 1..3);
    assert!(doc.find("é", 0, 1)?.is_empty());
    assert_eq!(doc.selection(1, 1)?, 0..0);
    assert_eq!(doc.selected_text(3, 1)?, "e\u{301}");
    let laptop = doc.find("💻", 0, 1)?[0].range();
    assert_eq!(
        doc.locate(laptop.start)?,
        Some(DocumentPosition { row: 0, column: 1 })
    );
    assert_eq!(doc.selected_text(laptop.start, laptop.end)?, "👩‍💻");
    let style = Style::new(0xf0c111, 0x112233).with(Attrs::BOLD);
    let mark = style.with(Attrs::REVERSE);
    doc.set_spans(&[
        DocumentSpan::new(accent, style),
        DocumentSpan::new(3..7, style).with_tag(7),
        DocumentSpan::new(laptop.clone(), mark).with_tag(8),
    ])?;
    let mut ui = Tidal::new(8, 1)?;
    let area = Rect::new(0, 0, 8, 1);
    doc.draw(&mut ui, area, 0, Style::default(), None)?;
    assert_eq!(ui.cell_at(0, 0).unwrap().style, style);
    assert_eq!(ui.cell_at(1, 0).unwrap().style, style);
    let highlight = DocumentSpan::new(laptop, mark).with_tag(9);
    doc.draw(&mut ui, area, 0, Style::default(), Some(highlight))?;
    assert_eq!(ui.cell_at(1, 0).unwrap().style, mark);
    let hit = doc.hit(2, 0)?.unwrap();
    assert_eq!((&doc.text()[hit.range()], hit.tag), ("👩‍💻", 7));
    doc.set_spans(&[])?;
    assert_eq!(doc.hit(1, 0)?.unwrap().tag, 0);
    Ok(())
}

#[test]
fn search_resumes_at_source_byte_boundaries() -> Result<()> {
    let doc = Document::new("KkKkk", 0, Wrap::Word)?;
    let mut buffer = [DocumentRange::default(); 1];
    assert_eq!(doc.find_into("kk", 0, &mut buffer)?, 1);
    assert_eq!(buffer[0].range(), 0..4);
    let next = doc.find("kk", buffer[0].range().end, Document::MAX_MATCHES)?;
    assert_eq!(next.len(), 1);
    assert_eq!(next[0].range(), 4..6);
    assert_eq!(doc.find_into("k", 0, &mut [])?, 0);
    assert!(doc.find("", 0, 1)?.is_empty());
    assert!(doc.find("k", 1, 1).is_err());
    assert!(doc.find("k", usize::MAX, 1).is_err());
    assert!(doc.find(&"x".repeat(513), 0, 1).is_err());
    assert!(doc.find("k", 0, Document::MAX_MATCHES + 1).is_err());
    Ok(())
}

#[test]
fn draw_clips_and_leaves_unused_cells_alone() -> Result<()> {
    let doc = Document::new("first\nsecond\nx", 8, Wrap::Glyph)?;
    let mut ui = Tidal::new(6, 2)?;
    let base = Style::default();
    ui.text(0, 0, "......", base)?;
    ui.text(0, 1, "......", base)?;
    let empty = DocumentSpan::new(1..1, base.with(Attrs::REVERSE));
    assert_eq!(
        doc.draw(&mut ui, Rect::new(1, 0, 3, 4), 1, base, Some(empty))?,
        2
    );
    assert_eq!(
        ui.snapshot()?.lines().collect::<Vec<_>>(),
        [".sec..", ".x...."]
    );
    assert_eq!(doc.rows(), 3);
    assert_eq!(doc.hit(5, 1)?.unwrap().range(), 11..12);
    Ok(())
}

#[test]
fn empty_documents_and_failure_atomicity() -> Result<()> {
    let empty = Document::new("", 1, Wrap::Glyph)?;
    assert_eq!(empty.text(), "");
    assert_eq!(empty.rows(), 0);
    assert_eq!(empty.locate(0)?, None);
    assert_eq!(empty.selected_text(0, 0)?, "");
    assert!(Document::new("x", 8193, Wrap::Word).is_err());
    assert!(Document::new(&"x".repeat(MAX_TEXT_BYTES + 1), 0, Wrap::Word).is_err());
    let mut doc = Document::new("海x", 3, Wrap::Glyph)?;
    assert_eq!(doc.reflow(8193, Wrap::Word), Err(Error::InvalidWrapWidth));
    assert_eq!(doc.rows(), 1);
    assert!(doc.locate(1).is_err());
    assert!(doc.selection(0, 2).is_err());
    assert!(doc.selection(usize::MAX, 0).is_err());
    let base = Style::default();
    let invalid = Style::new(1 << 24, 0);
    let good = DocumentSpan::new(0..3, base).with_tag(8);
    doc.set_spans(&[good])?;
    assert!(doc.set_spans(&[good, good]).is_err());
    assert!(doc.set_spans(&[DocumentSpan::new(0..0, base)]).is_err());
    let mut ui = Tidal::new(3, 1)?;
    let area = Rect::new(0, 0, 3, 1);
    ui.text(0, 0, "abc", base)?;
    assert!(doc.draw(&mut ui, area, 0, invalid, None).is_err());
    for bad in [
        DocumentSpan::new(0..1, base),
        DocumentSpan::new(0..usize::MAX, base),
        DocumentSpan::new(0..3, invalid),
    ] {
        assert!(doc.set_spans(&[bad]).is_err());
        assert!(doc.draw(&mut ui, area, 0, base, Some(bad)).is_err());
    }
    assert_eq!(doc.hit(0, 0)?.unwrap().tag, 8);
    assert_eq!(ui.snapshot()?.lines().next(), Some("abc"));
    Ok(())
}

#[test]
fn prose_keeps_quoted_text_together_at_a_soft_break() -> Result<()> {
    let text = "海「空」へ";
    let mut doc = Document::new(text, 6, Wrap::Prose)?;
    assert_eq!(doc.rows(), 3);
    assert_eq!(doc.reflow(6, Wrap::Word)?, 2);
    assert_eq!(doc.reflow(6, Wrap::Prose)?, 3);
    assert_eq!(&text[doc.row(1)?.unwrap().range()], "「空」");

    let mut ui = Tidal::new(6, 3)?;
    let area = ui.area();
    let base = Style::default();
    let expected = "海    \n「空」\nへ    ";
    assert_eq!(tidal_kit::wrapped_height(text, 6, None, Wrap::Prose)?, 3);
    assert_eq!(ui.wrapped_text(area, text, 0, Wrap::Prose, base)?, 3);
    assert_eq!(ui.snapshot()?, expected);
    ui.clear(0);
    assert_eq!(doc.draw(&mut ui, area, 0, base, None)?, 3);
    assert_eq!(ui.snapshot()?, expected);
    Ok(())
}

#[test]
fn indexed_and_immediate_wrapping_agree() -> Result<()> {
    let text = "a  海\r\n\ne\u{301} 👩‍💻\n";
    let mut doc = Document::new(text, 0, Wrap::Word)?;
    for wrap in [Wrap::Word, Wrap::Glyph, Wrap::Prose] {
        for width in 1..=6 {
            let rows = doc.reflow(width, wrap)?;
            assert_eq!(tidal_kit::wrapped_height(text, width, None, wrap)?, rows);
            let mut ui = Tidal::new(width, rows)?;
            let area = Rect::new(0, 0, width, rows);
            let base = Style::default();
            assert_eq!(ui.wrapped_text(area, text, 0, wrap, base)?, rows);
            let expected = ui.snapshot()?;
            ui.clear(0);
            assert_eq!(doc.draw(&mut ui, area, 0, base, None)?, rows);
            assert_eq!(ui.snapshot()?, expected);
        }
    }
    Ok(())
}
