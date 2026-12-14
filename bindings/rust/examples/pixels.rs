//! Inspect sample tide heights. Try --hover for pointer input or --snapshot for text.
use std::{
    env,
    fmt::Write as _,
    io::{self, Write},
};
use tidal_kit::{
    run_standalone, Action, App, Button, Event, ImageFit, ImageOptions, ImageProtocol, Key, Mode,
    MouseKind, MouseOptions, MousePixelMode, MousePixels, Options, PaneMap, PixelRect,
    PixelSurface, Rect, Result, Style, Tidal,
};

// Synthetic readings every two hours in metres, midnight to midnight.
const HEIGHTS: [f32; 13] = [
    0.9, 1.6, 2.4, 2.1, 1.2, 0.6, 0.8, 1.8, 2.8, 2.5, 1.5, 0.7, 0.8,
];
const BG: u32 = 0x0a142a;
const MINT: u32 = 0x70f4ce;

struct Tides {
    chart: Option<PixelSurface>,
    label: String,
    selected: usize,
    images: ImageProtocol,
    cell: Option<(u16, u16)>,
    hover: bool,
    pane: Option<PaneMap>,
    inset: f64,
}

impl Tides {
    fn new() -> Self {
        Self {
            chart: None,
            label: String::with_capacity(28),
            selected: 8,
            images: ImageProtocol::Auto,
            cell: None,
            hover: false,
            pane: None,
            inset: 0.,
        }
    }

    fn set_images(&mut self, value: &str) -> Option<()> {
        fn axis(s: &str) -> Option<u16> {
            if !s.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            s.parse().ok().filter(|n| (1..=256).contains(n))
        }
        (self.images, self.cell) = match value {
            "cells" => (ImageProtocol::Cells, None),
            "auto" => (ImageProtocol::Auto, None),
            "kitty" => (ImageProtocol::Kitty, None),
            "sixel" => (ImageProtocol::Sixel, None),
            _ => {
                let (w, h) = value.strip_prefix("sixel:")?.split_once('x')?;
                (ImageProtocol::Sixel, Some((axis(w)?, axis(h)?)))
            }
        };
        Some(())
    }

    fn plot(&mut self, ui: &mut Tidal, area: Rect) -> Result<()> {
        self.pane = ui.pane_map(area);
        let Some(PaneMap {
            area,
            width,
            height,
        }) = self.pane
        else {
            return Ok(());
        };
        let chart = match &mut self.chart {
            Some(surface) => surface,
            None => self.chart.insert(PixelSurface::new(width, height)?),
        };
        if (chart.width(), chart.height()) != (width, height) {
            chart.resize(width, height)?;
        }

        // Fit the data to both axes, but use one scale for a round marker.
        let (w, h) = (width as f32, height as f32);
        let short = w.min(h);
        let stroke = (short / 34.).clamp(2.4, 6.);
        let radius = (2.1 * stroke).min(short * 0.2);
        let pad = (radius + 1.).min(short * 0.25);
        self.inset = f64::from(pad);
        let point = |i: usize| {
            let x = pad + (w - 2. * pad) * i as f32 / (HEIGHTS.len() - 1) as f32;
            let y = h - pad - (h - 2. * pad) * HEIGHTS[i] / 3.;
            (x, y)
        };

        let mut canvas = chart.canvas();
        canvas.gradient(PixelRect::new(0., 0., w, h), BG, 0x183457, 255)?;
        for i in 1..HEIGHTS.len() {
            canvas.line(point(i - 1), point(i), stroke, MINT, 255)?;
        }
        let (x, y) = point(self.selected);
        canvas.line((x, y), (x, h), (stroke * 0.5).max(1.), 0xffbf73, 210)?;
        canvas.glow(x, y, 4. * radius, 0xffbc6b, 190)?;
        canvas.circle(x, y, radius, 0xffdb95, 255)?;
        chart.draw_to(
            ui,
            area,
            ImageOptions {
                fit: ImageFit::Stretch,
                ..Default::default()
            },
        )
    }
}

impl App for Tides {
    fn mouse_options(&self) -> MouseOptions {
        if self.hover {
            MouseOptions {
                hover: true,
                pixels: MousePixelMode::Auto,
            }
        } else {
            MouseOptions::default()
        }
    }

    fn mouse_event(&mut self, event: Event, pixels: Option<MousePixels>) -> Action {
        if !self.hover {
            return Action::Ignore;
        }
        let Event::Mouse {
            button: Button::None | Button::Left,
            kind: MouseKind::Move | MouseKind::Press,
            ..
        } = event
        else {
            return Action::Ignore;
        };
        let Some(pane) = self.pane else {
            return Action::Ignore;
        };
        let Some((x, _)) = pane.pointer(event, pixels) else {
            return Action::Ignore;
        };
        // Invert the plotted x scale and redraw only on a new reading.
        let t = ((x - self.inset) / (f64::from(pane.width) - 2. * self.inset)).clamp(0., 1.);
        let index = (t * (HEIGHTS.len() - 1) as f64).round() as usize;
        if index == self.selected {
            return Action::Ignore;
        }
        self.selected = index;
        Action::Redraw
    }

    fn image_protocol(&self) -> ImageProtocol {
        self.images
    }

    fn sixel_cell(&self) -> Option<(u16, u16)> {
        self.cell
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
        let (w, h) = (ui.width(), ui.height());
        let (hour, level) = (self.selected * 2, HEIGHTS[self.selected]);
        self.label.clear();
        if w < 13 {
            write!(self.label, "{hour:02}:00 {level:.1}m")
        } else {
            write!(self.label, "{hour:02}:00   {level:.1} m")
        }
        .expect("formatting into a String cannot fail");
        if w >= 28 {
            self.label.push_str("   Sample tides");
        }
        ui.text(0, 0, &self.label, Style::new(MINT, BG))?;
        self.plot(ui, Rect::new(0, 1, w, h.saturating_sub(2)))?;
        if h > 1 {
            let hints = match w {
                40.. => "Left / Right   Select time      q   Quit",
                32.. => "Left/Right  Select time   q Quit",
                16.. => "←/→ Time  q Quit",
                11.. => "←/→  q Quit",
                _ => "←→ q",
            };
            ui.text(0, h - 1, hints, Style::new(0xc4d8ef, BG))?;
        }
        Ok(())
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut app = Tides::new();
    let mut snapshot = false;
    for arg in env::args().skip(1) {
        match arg.as_str() {
            "--snapshot" => snapshot = true,
            "--hover" => app.hover = true,
            _ => {
                arg.strip_prefix("--images=").and_then(|mode| app.set_images(mode))
                    .ok_or("usage: pixels [--images=auto|cells|kitty|sixel[:WxH]] [--hover] [--snapshot]")?;
            }
        }
    }
    if snapshot {
        let mut ui = Tidal::new(72, 14)?;
        ui.set_mode(Mode::Mono)?;
        app.draw(&mut ui)?;
        write!(io::stdout().lock(), "{}", ui.snapshot()?)?;
    } else {
        let options = Options {
            mouse: app.hover,
            ..Default::default()
        };
        run_standalone(&mut app, options)?;
    }
    Ok(())
}

#[test]
fn change_reading_and_resize() -> Result<()> {
    use std::time::Duration;
    use tidal_kit::TestScreen;
    let mut app = Tides::new();
    assert_eq!(app.image_protocol(), ImageProtocol::Auto);
    let mut screen = TestScreen::new(&mut app, 72, 14, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("16:00   2.8 m"));
    let first = screen.app().chart.as_ref().unwrap().rgb().as_ptr();
    screen.feed(b"\x1b[D");
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("14:00   1.8 m"));
    assert_eq!(first, screen.app().chart.as_ref().unwrap().rgb().as_ptr());
    for (w, h) in [(57, 16), (32, 8)] {
        screen.resize(w, h)?;
        screen.step(Duration::ZERO)?;
        let frame = screen.snapshot()?;
        assert!(frame.starts_with("14:00   1.8 m   Sample tides"));
        let keys = frame.lines().last().unwrap();
        assert!(["Left", "Right", "Select time", "q", "Quit"]
            .iter()
            .all(|s| keys.contains(s)));
        let chart = screen.app().chart.as_ref().unwrap();
        assert_eq!((chart.width(), chart.height()), (4 * w, 8 * (h - 2)));
    }
    screen.resize(10, 1)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "14:00 1.8m");
    Ok(())
}

#[test]
fn hover_selects_the_nearest_reading() -> Result<()> {
    use std::time::Duration;
    use tidal_kit::{Error, TestScreen};

    let mut app = Tides::new();
    app.hover = true;
    assert!(matches!(
        TestScreen::new(&mut app, 32, 8, Options::default()),
        Err(Error::InvalidTerminalOptions)
    ));
    let mut screen = TestScreen::new(
        &mut app,
        32,
        8,
        Options {
            mouse: true,
            ..Default::default()
        },
    )?;
    screen.step(Duration::ZERO)?;
    screen.feed(b"\x1b[<35;18;2M");
    assert!(screen.step(Duration::ZERO)?.is_some());
    assert!(screen.snapshot()?.starts_with("14:00"));
    // The same reading, the header and the footer need no new frame.
    screen.feed(b"\x1b[<35;18;2M\x1b[<35;1;1M\x1b[<35;32;8M");
    assert_eq!(screen.step(Duration::ZERO)?, None);
    // Two positions within the same terminal cell straddle the midpoint.
    let event = Event::Mouse {
        button: Button::None,
        kind: MouseKind::Move,
        x: 17,
        y: 1,
        mods: Default::default(),
    };
    for (x, index) in [(136, 6), (143, 7)] {
        let pixels = MousePixels {
            x,
            y: 22,
            cell_width: 8,
            cell_height: 16,
        };
        assert_eq!(screen.dispatch_mouse(event, Some(pixels))?, Action::Redraw);
        assert_eq!(screen.app().selected, index);
        assert!(screen.step(Duration::ZERO)?.is_some());
    }
    Ok(())
}

#[test]
fn explicit_cell_size_syntax() {
    let mut app = Tides::new();
    app.set_images("sixel:12x24").unwrap();
    assert_eq!(app.image_protocol(), ImageProtocol::Sixel);
    assert_eq!(app.sixel_cell(), Some((12, 24)));
    for mode in ["sixel", "auto", "kitty", "cells"] {
        app.set_images("sixel:1x256").unwrap();
        app.set_images(mode).unwrap();
        assert_eq!(app.sixel_cell(), None);
    }
    for mode in [
        "sixel:",
        "sixel:12",
        "sixel:0x16",
        "sixel:10x257",
        "sixel:+1x1",
        "sixel:12x3x4",
        "kitty:12x24",
    ] {
        assert!(app.set_images(mode).is_none());
    }
}
