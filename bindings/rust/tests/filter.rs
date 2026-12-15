use tidal_kit::{excerpt, find, Attrs, Error, Excerpt, FilterIndex, Rect, Result, Style, Tidal};

#[test]
fn excerpt_keeps_source_and_display_coordinates_separate() -> Result<()> {
    let text = "abcde\tKſ\r\nuvwxy";
    assert_eq!(
        excerpt(text, find(text, "ks")?.unwrap(), 8)?,
        Excerpt {
            source: 4..14,
            hit: 6..11,
            highlight: 3..5,
            cells: 8,
            leading: true,
            trailing: true,
            full_hit: true,
        }
    );
    let text = "海e\u{301}";
    let row = excerpt(text, find(text, "\u{301}")?.unwrap(), 8192)?;
    assert_eq!(&text[row.hit], "e\u{301}");
    assert_eq!(row.highlight, 2..3);
    for limit in 0..=1 {
        let row = excerpt(text, 0..3, limit)?;
        assert_eq!((row.source, row.hit), (0..0, 0..0));
        assert_eq!((row.highlight, row.cells), (0..limit, limit));
        assert_eq!(row.trailing, limit == 1);
        assert!(!row.leading && !row.full_hit);
    }
    let row = excerpt(text, 0..text.len(), 2)?;
    assert_eq!(row.hit, 0..3);
    assert!(!row.full_hit && !row.trailing);
    Ok(())
}

#[test]
fn draw_excerpt_clips_and_styles_only_the_visible_hit() -> Result<()> {
    let mut ui = Tidal::new(8, 2)?;
    let base = Style::default();
    let accent = Style::new(0xffdd88, 0).with(Attrs::BOLD);
    let area = ui.area();
    ui.fill(area, '.', base);
    let text = "a\r\nb\t";
    let row = ui.draw_excerpt(area, text, 2..3, base, accent)?;
    assert_eq!(row, excerpt(text, 2..3, 8)?);
    assert_eq!(row.hit, 1..3);
    assert_eq!(ui.cell_at(1, 0).unwrap().style, accent);
    assert_eq!(ui.cell_at(2, 0).unwrap().style, base);

    let mut view = ui.view(Rect::new(2, 1, 3, 1));
    for (x, width) in [(0, 3), (2, 1), (3, 0)] {
        let row = view.draw_excerpt(Rect::new(x, 0, 8, 2), "a東京b", 1..7, base, accent)?;
        assert_eq!(row, excerpt("a東京b", 1..7, width)?);
        if width == 3 {
            assert_eq!(view.cell_at(2, 0).unwrap().style, base);
        }
    }
    assert_eq!(ui.cell_at(4, 1).unwrap().style, accent);
    let expected = "a↵b⇥....\n..東…...";
    assert_eq!(ui.snapshot()?, expected);
    for (hit, style) in [(1..3, accent), (0..3, Style::new(1 << 24, 0))] {
        assert_eq!(
            ui.draw_excerpt(area, "海", hit, base, style),
            Err(Error::InvalidExcerpt)
        );
    }
    assert_eq!(ui.snapshot()?, expected);
    Ok(())
}

#[test]
fn excerpt_rejects_invalid_byte_ranges_and_sizes() {
    for (start, end) in [(0, 0), (0, 2), (1, 3), (3, 0), (0, usize::MAX)] {
        assert_eq!(excerpt("海", start..end, 1), Err(Error::InvalidExcerpt));
    }
    assert_eq!(excerpt("a", 0..1, 8193), Err(Error::InvalidExcerpt));
    let long = "a".repeat(tidal_kit::MAX_TEXT_BYTES + 1);
    assert_eq!(excerpt(&long, 0..1, 1), Err(Error::TextTooLong));
}

#[test]
fn original_byte_ranges_with_simple_unicode_folding() -> Result<()> {
    assert_eq!(find("", "")?, Some(0..0));
    assert_eq!(find("海Kſks", "ks")?, Some(3..8));
    assert_eq!(find("ks", "Kſ")?, Some(0..2));
    assert_eq!(find("σ", "ς")?, Some(0..2));
    assert_eq!(find("Straße", "STRAẞE")?, Some(0..7));
    assert_eq!(find("ß", "ss")?, None);
    assert_eq!(find("é", "e\u{301}")?, None);
    assert_eq!(find(b"k\xffs", "ks")?, None);
    assert_eq!(find(b"k\xffs", "s")?, Some(2..3));
    let repeated = "X".repeat(FilterIndex::MAX_QUERY_BYTES);
    assert_eq!(find(&repeated, &repeated)?, Some(0..repeated.len()));
    assert_eq!(
        find(&repeated, &format!("{repeated}X")),
        Err(Error::InvalidFilter)
    );
    Ok(())
}

#[test]
fn raw_labels_duplicates_and_bounded_results() -> Result<()> {
    let mut index = FilterIndex::new();
    assert!(index.is_empty());
    assert!(index.filter("")?.is_empty());
    index.extend(["海Kſ", "", "\0KS\n", "ß"])?;
    assert_eq!(index.push(b"\xffks")?, 4);
    assert_eq!(index.push("海Kſ")?, 5);
    assert_eq!(index.get(0), Some("海Kſ"));
    assert_eq!(index.get(1), Some(""));
    assert_eq!(index.get(4), None);
    assert_eq!(index.get_bytes(4), Some(&b"\xffks"[..]));
    assert_eq!(index.get_bytes(usize::MAX), None);
    assert_eq!(index.filter("")?, [0, 1, 2, 3, 4, 5]);
    assert_eq!(index.filter("\0ks\n")?, [2]);
    assert_eq!(index.filter("ks")?, [0, 2, 4, 5]);
    assert_eq!(index.filter_into("ks", &mut [])?, 4);
    let mut rows = [99; 3];
    assert_eq!(index.filter_into("ks", &mut rows[..2])?, 4);
    assert_eq!(rows, [0, 2, 99]);
    assert_eq!(index.filter_into("ss", &mut rows)?, 0);
    assert_eq!(
        index.filter_into(&"a".repeat(513), &mut rows),
        Err(Error::InvalidFilter)
    );
    assert_eq!(rows, [0, 2, 99]);
    index.clear();
    assert_eq!(index.push("fresh")?, 0);
    assert_eq!(index.filter("ks")?, []);
    assert_eq!(index.filter_into("FRE", &mut rows)?, 1);
    assert_eq!(rows, [0, 2, 99]);
    Ok(())
}

#[test]
fn appended_search_preserves_original_ids_and_the_previous_prefix() -> Result<()> {
    let mut index = FilterIndex::from_labels(["CAFÉ", "tea", "café"])?;
    let mut rows = [99; 8];
    let old = index.filter_into("café", &mut rows)?;
    let first = index.len();
    index.extend(["", "CAFÉ", "tea", "café"])?;
    index.push(b"\xffcaf\xc3\xa9")?;
    let added = index.filter_from_into("café", first, &mut rows[old..])?;
    assert_eq!(added, 3);
    assert_eq!(rows, [0, 2, 4, 6, 7, 99, 99, 99]);
    assert_eq!(&rows[..old + added], index.filter("café")?);
    assert_eq!(index.filter_from("café", first)?, [4, 6, 7]);
    assert_eq!(index.filter_from("", first)?, [3, 4, 5, 6, 7]);
    assert_eq!(index.filter_from_into("café", first, &mut [])?, 3);
    let mut small = [99; 2];
    assert_eq!(index.filter_from_into("café", first, &mut small[..1])?, 3);
    assert_eq!(small, [4, 99]);
    Ok(())
}

#[test]
fn suffix_bounds_are_checked_before_writing() -> Result<()> {
    let mut index = FilterIndex::from_labels(["old", ""])?;
    let mut rows = [99; 2];
    assert_eq!(index.filter_from_into("", index.len(), &mut rows)?, 0);
    assert!(index.filter_from("x", index.len())?.is_empty());
    for first in [index.len() + 1, usize::MAX] {
        assert_eq!(index.filter_from("", first), Err(Error::InvalidFilter));
        assert_eq!(
            index.filter_from_into("", first, &mut rows),
            Err(Error::InvalidFilter)
        );
    }
    assert_eq!(
        index.filter_from_into(&"x".repeat(513), 2, &mut rows),
        Err(Error::InvalidFilter)
    );
    index.clear();
    assert_eq!(
        index.filter_from_into("", 1, &mut rows),
        Err(Error::InvalidFilter)
    );
    assert_eq!(rows, [99; 2]);
    Ok(())
}

#[test]
fn failed_batch_does_not_shift_positions() -> Result<()> {
    let mut index =
        FilterIndex::from_labels(std::iter::repeat("").take(FilterIndex::MAX_LABELS - 1))?;
    assert_eq!(index.extend(["one", "two"]), Err(Error::InvalidFilter));
    assert_eq!(index.len(), FilterIndex::MAX_LABELS - 1);
    assert_eq!(index.push("last")?, FilterIndex::MAX_LABELS - 1);
    assert_eq!(
        index.filter_from("LAST", index.len() - 1)?,
        [(index.len() - 1) as u32]
    );
    assert_eq!(index.get(index.len() - 1), Some("last"));
    assert_eq!(
        index.filter("LAST")?,
        [(FilterIndex::MAX_LABELS - 1) as u32]
    );
    Ok(())
}
