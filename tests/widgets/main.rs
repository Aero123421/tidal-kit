// Independent SDK consumer for widgets_parity.py.
use tidal_kit::{measure, Parser, Picker, Result, Theme, Tidal, Track::*};

fn main() -> Result<()> {
    let mut picker = Picker::new(&["Café", "東京", "👩‍💻 海", "波海"].map(String::from))?;
    let mut parser = Parser::new()?;
    for byte in "\x1b[200~海\x1b[201~\x1b[B".bytes() {
        parser.feed(&[byte], |e| {
            picker.handle(e);
        });
    }
    assert_eq!(picker.selected(), Some(3));
    assert_eq!(picker.query(), "海");
    let mut screen = Tidal::new(1, 1)?;
    let theme = Theme::default();
    for w in 1..=40 {
        for h in 1..=10 {
            screen.resize(w, h)?;
            let area = screen.titled_panel(screen.area(), "👩‍💻 界", theme)?;
            let [left, right] = screen.columns(area, 1, [Percent(40), Flex(1)])?;
            picker.draw(&mut screen, left, true, theme)?;
            screen.markdown(right, "# Résumé\n\n👩‍💻 🍎 **海**\n- e\u{0301}", 0, theme)?;
            let frame = screen.snapshot()?;
            assert_eq!(frame.lines().count(), h as usize, "{w}x{h}");
            for line in frame.lines() {
                assert_eq!(measure(line)?, w, "{w}x{h} {line:?}");
            }
            println!("{frame}");
            screen.render()?;
            assert!(screen.render()?.is_empty());
        }
    }
    Ok(())
}
