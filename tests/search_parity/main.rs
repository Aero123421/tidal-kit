use tidal_kit::{find, FilterIndex};

fn main() -> tidal_kit::Result<()> {
    let labels = include_bytes!("labels").split(|&b| b == 0x1e);
    let index = FilterIndex::from_labels(labels)?;
    for bytes in include_bytes!("queries").split(|&b| b == 0x1e) {
        let query = std::str::from_utf8(bytes).unwrap();
        if query.len() > 512 {
            assert!(index.filter(query).is_err() && find("", query).is_err());
            println!("limit");
            continue;
        }
        let hits = index.filter(query)?;
        let mut first = [99];
        assert_eq!(index.filter_into(query, &mut first)?, hits.len());
        assert_eq!(first[0], hits.first().copied().unwrap_or(99));
        for start in 0..=index.len() {
            let before = hits.partition_point(|&row| (row as usize) < start);
            assert_eq!(index.filter_from(query, start)?, hits[before..]);
        }
        for row in hits {
            let label = index.get_bytes(row as usize).unwrap();
            let span = find(label, query)?.unwrap();
            print!("{row}:{}:{} ", span.start, span.end);
        }
        println!();
    }
    Ok(())
}
