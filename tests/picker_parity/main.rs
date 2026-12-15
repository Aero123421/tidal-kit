use std::io::{self, Write};
use tidal_kit::{
    Event, Key, Modifiers, MultiPickResult, MultiPicker, PickConfirmation, Rect, Tidal,
};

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
        (Key::Function(3), false),
        (Key::Function(2), false),
        (Key::Down, false),
        (Key::Escape, false),
        (Key::Enter, false),
    ] {
        if key == Key::Function(3) {
            p.set_review_enabled(true)?;
        }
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
        assert_eq!(p.confirmation(), PickConfirmation::Checked);
        write!(out, "{},{}", p.count(), p.selected().unwrap())?;
        for index in p.checked()? {
            write!(out, ",{index}")?;
        }
        write!(out, "\0{}\0", ui.snapshot()?)?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
    }
    p.reset();
    let compact = Rect::new(3, 1, 32, 1);
    let plain = |key| Event::Key {
        key,
        mods: Modifiers::default(),
    };
    p.handle(plain(Key::Character('東')));
    p.draw(&mut ui, compact, true, Default::default())?;
    p.handle(plain(Key::Down));
    assert_eq!(p.selected(), Some(3));
    assert_eq!(p.confirmation(), PickConfirmation::Stale);
    p.draw(&mut ui, compact, true, Default::default())?;
    assert_eq!(p.confirmation(), PickConfirmation::Current);
    assert!(p.checked()?.is_empty());
    Ok(())
}
