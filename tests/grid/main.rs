use std::io::{self, Write};
use tidal_kit::{
    Align, Button, DataGrid, Event, GridEffect, GridOptions, GridOrder, Key, Modifiers, MouseKind,
    Rect, Theme, Tidal,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut ui = Tidal::new(24, 5)?;
    let mut grid = DataGrid::new(0xffffffff, &[3, 6, 5, 4], 1)?;
    let mut out = io::stdout().lock();
    let headers = ["ID", "Name", "Type", "N"];
    let labels = ["7", "海e\u{301}", "π", "42"];
    let press = |x, y| Event::Mouse {
        button: Button::Left,
        kind: MouseKind::Press,
        x,
        y,
        mods: Modifiers::default(),
    };
    let enter = || Event::Key {
        key: Key::Enter,
        mods: Modifiers::default(),
    };

    for (w, h) in [(24, 5), (11, 5), (3, 2)] {
        ui.resize(w, h)?;
        let options = GridOptions {
            theme: Theme::DUSK,
            focused: w != 11,
            alignments: &[Align::Left, Align::Left, Align::Center, Align::Right],
        };
        let mut visits = String::new();
        grid.draw(
            &mut ui,
            Rect::new(2, 1, 80, 12),
            &headers,
            options,
            |r, c| {
                visits.push_str(&format!("{r}:{c} "));
                Ok(labels[c])
            },
        )?;
        let cursor = grid.cursor_bounds().unwrap();
        write!(
            out,
            "{visits}\0{},{},{},{}\0{}\0",
            cursor.x,
            cursor.y,
            cursor.w,
            cursor.h,
            ui.snapshot()?
        )?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
        if w == 24 {
            let GridEffect::Sort(sort) = grid.handle(press(19, 1))? else {
                panic!("sort")
            };
            assert_eq!((sort.column, sort.order), (3, GridOrder::Ascending));
            grid.set_sort(Some(sort))?;
            grid.handle(press(2, 2))?;
            assert_eq!(grid.handle(enter())?, GridEffect::Ignored);
            grid.select(0, 0, false)?;
            grid.handle(Event::Key {
                key: Key::End,
                mods: Modifiers {
                    ctrl: true,
                    shift: true,
                    alt: false,
                },
            })?;
        }
    }
    assert_eq!(
        grid.handle(enter())?,
        GridEffect::Activate {
            row: 0xfffffffe,
            column: 3
        }
    );
    Ok(())
}
