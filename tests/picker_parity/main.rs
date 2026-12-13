use std::io::{self, Write};
use tidal_kit::{Event, Key, Modifiers, MultiPickResult, MultiPicker, Rect, Tidal};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stdout().lock();
    let mut ui = Tidal::new(46, 7)?;
    let area = Rect::new(3, 1, 55, 8);
    let mut p = MultiPicker::new(&["east", "東京", "west", "東京", "京橋", "north"])?;
    p.set_checked(5, true)?;
    for (key, shift) in [
        (Key::Character('京'), false),
        (Key::Function(2), false),
        (Key::Down, true),
        (Key::Down, true),
        (Key::Up, true),
        (Key::Character('橋'), false),
        (Key::Enter, false),
    ] {
        let expected = if key == Key::Enter {
            MultiPickResult::Confirmed
        } else {
            MultiPickResult::Changed
        };
        let mods = Modifiers {
            shift,
            ..Default::default()
        };
        assert_eq!(p.handle(Event::Key { key, mods }), expected);
        p.draw(&mut ui, area, true, Default::default())?;
        write!(out, "{},{}", p.count(), p.selected().unwrap())?;
        for index in p.checked()? {
            write!(out, ",{index}")?;
        }
        write!(out, "\0{}\0", ui.snapshot()?)?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
    }
    Ok(())
}
