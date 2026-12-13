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
