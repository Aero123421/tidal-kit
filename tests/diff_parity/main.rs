use std::io::{self, Write};
use tidal_kit::{DiffRowKind, DiffView, Event, Key, Rect, Tidal};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut screen = Tidal::new(85, 6)?;
    let area = Rect::new(3, 1, 82, 5);
    let patch = "--- a/x\n+++ b/海.zig\n@@ -42 +51,2 @@\n-old\n+新しい\n+more\n--- a/other\n+++ /dev/null\n@@ -90 +0,0 @@\n-last\n";
    let mut view = DiffView::new(patch)?;
    view.set_split(true)?;
    view.draw_dusk(&mut screen, area)?;
    assert!(view.find("LAST", false)?);
    assert!(!view.select_at(43, 3) && !view.select_at(10, 4));
    let mut out = io::stdout().lock();
    for step in 0..5 {
        assert!(match step {
            0 => view.select_at(10, 3),
            1 => view.select_at(65, 3),
            2 | 3 => view.handle(Event::Key {
                key: Key::Character('t'),
                mods: Default::default()
            })?,
            _ => view.find("LAST", false)?,
        });
        view.draw_dusk(&mut screen, area)?;
        let row = view.row(view.info()?.selected.unwrap()).unwrap();
        assert_eq!(view.paired_index(), (step < 4).then(|| 3 - row.index));
        let kind = match row.kind {
            DiffRowKind::Removed => "removed",
            DiffRowKind::Added => "added",
            _ => panic!("expected a changed line"),
        };
        write!(
            out,
            "{}|{}|{kind}|{}|{}|{}|{}\0{}\0",
            row.index,
            row.hunk,
            row.old_line.unwrap_or(0),
            row.new_line.unwrap_or(0),
            row.path,
            row.text,
            screen.snapshot()?
        )?;
        out.write_all(screen.render()?)?;
        out.write_all(&[0])?;
    }
    Ok(())
}
