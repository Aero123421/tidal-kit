//! Inspect sample tide heights. Run with --snapshot to print a plain text chart.
use std::{
    env,
    io::{self, Write},
};
use tidal_kit::{
    run, Action, App, Event, ImageFit, ImageOptions, ImageProtocol, Key, Mode, Options, PixelRect,
    PixelSurface, Rect, Result, Style, Tidal,
};

// Synthetic readings every two hours in metres, midnight to midnight.
const HEIGHTS: [f32; 13] = [
    0.9, 1.6, 2.4, 2.1, 1.2, 0.6, 0.8, 1.8, 2.8, 2.5, 1.5, 0.7, 0.8,
];
const BG: u32 = 0x0a142a;
const MINT: u32 = 0x70f4ce;

struct Tides {
    chart: PixelSurface,
    selected: usize,
    images: ImageProtocol,
}

impl Tides {
    fn new() -> Result<Self> {
        Ok(Self {
            chart: PixelSurface::new(600, 180)?,
            selected: 8,
            images: ImageProtocol::Auto,
        })
    }

    fn paint(&mut self) -> Result<()> {
        let mut canvas = self.chart.canvas();
        canvas.gradient(PixelRect::new(0., 0., 600., 180.), BG, 0x183457, 255)?;
        let point = |i: usize| (12. + i as f32 * 48., 168. - HEIGHTS[i] * 50.);
        for i in 1..HEIGHTS.len() {
            canvas.line(point(i - 1), point(i), 5., MINT, 255)?;
        }
        let (x, y) = point(self.selected);
        canvas.line((x, y), (x, 180.), 2., 0xffbf73, 210)?;
        canvas.glow(x, y, 40., 0xffbc6b, 190)?;
        canvas.circle(x, y, 10., 0xffdb95, 255)
    }
}

impl App for Tides {
    fn image_protocol(&self) -> ImageProtocol {
        self.images
    }

    fn event(&mut self, event: Event) -> Action {
        let Event::Key { key, .. } = event else {
            return Action::Ignore;
        };
        match key {
            Key::Left if self.selected > 0 => self.selected -= 1,
            Key::Right if self.selected + 1 < HEIGHTS.len() => self.selected += 1,
            Key::Escape | Key::Character('q') => return Action::Quit,
            _ => return Action::Ignore,
        }
        Action::Redraw
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        ui.clear(BG);
        let label = format!(
            "{:02}:00   {:.1} m   Sample tides",
            self.selected * 2,
            HEIGHTS[self.selected]
        );
        ui.text(0, 0, &label, Style::new(MINT, BG))?;
        if ui.height() >= 3 {
            self.paint()?;
            let area = Rect::new(0, 1, ui.width(), ui.height() - 2);
            let options = ImageOptions {
                fit: ImageFit::Stretch,
                ..Default::default()
            };
            self.chart.draw_to(ui, area, options)?;
            ui.text(
                0,
                ui.height() - 1,
                "Left / Right   Select time      q   Quit",
                Style::new(0xc4d8ef, BG),
            )?;
        }
        Ok(())
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut app = Tides::new()?;
    let mut snapshot = false;
    for arg in env::args().skip(1) {
        match arg.as_str() {
            "--snapshot" => snapshot = true,
            "--images=auto" => app.images = ImageProtocol::Auto,
            "--images=cells" => app.images = ImageProtocol::Cells,
            "--images=kitty" => app.images = ImageProtocol::Kitty,
            _ => return Err("usage: pixels [--images=auto|cells|kitty] [--snapshot]".into()),
        }
    }
    if snapshot {
        let mut ui = Tidal::new(72, 14)?;
        ui.set_mode(Mode::Mono)?;
        app.draw(&mut ui)?;
        write!(io::stdout().lock(), "{}", ui.snapshot()?)?;
    } else {
        run(&mut app, Options::default())?;
    }
    Ok(())
}

#[test]
fn change_reading_and_resize() -> Result<()> {
    use std::time::Duration;
    use tidal_kit::TestScreen;
    let mut app = Tides::new()?;
    assert_eq!(app.image_protocol(), ImageProtocol::Auto);
    let mut screen = TestScreen::new(&mut app, 72, 14, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("16:00   2.8 m"));
    screen.feed(b"\x1b[D");
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("14:00   1.8 m"));
    screen.resize(10, 1)?;
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("14:00"));
    Ok(())
}
