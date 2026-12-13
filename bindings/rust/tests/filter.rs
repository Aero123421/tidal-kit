use tidal_kit::{find, Error, FilterIndex, Result};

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
fn failed_batch_does_not_shift_positions() -> Result<()> {
    let mut index =
        FilterIndex::from_labels(std::iter::repeat("").take(FilterIndex::MAX_LABELS - 1))?;
    assert_eq!(index.extend(["one", "two"]), Err(Error::InvalidFilter));
    assert_eq!(index.len(), FilterIndex::MAX_LABELS - 1);
    assert_eq!(index.push("last")?, FilterIndex::MAX_LABELS - 1);
    assert_eq!(index.get(index.len() - 1), Some("last"));
    assert_eq!(
        index.filter("LAST")?,
        [(FilterIndex::MAX_LABELS - 1) as u32]
    );
    Ok(())
}
