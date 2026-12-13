//! Cell drawing is available without the optional pixels library.
use std::time::Duration;
use tidal_kit::{
    run, Action, App, Error, Event, ImageFit, ImageMode, ImageOptions, ImageProtocol, Mode,
    Options, Rect, Result, Style, TerminalOptions, TestScreen, Tidal,
};

#[test]
fn draw_in_clipped_area_overlay_and_diff() -> Result<()> {
    let mut ui = Tidal::new(4, 2)?;
    let area = Rect::new(1, 0, u32::MAX, u32::MAX);
    let options = ImageOptions {
        mode: ImageMode::Half,
        fit: ImageFit::Stretch,
        ..Default::default()
    };
    let red_blue = [255, 0, 0, 0, 0, 255];
    for first in [true, false] {
        ui.draw_rgb(area, &red_blue, 1, 2, options)?;
        ui.text(2, 1, "X", Style::default())?;
        assert_eq!(ui.snapshot()?, " ▀▀▀\n ▀X▀");
        let frame = std::str::from_utf8(ui.render()?).unwrap();
        assert_eq!(frame.is_empty(), !first);
        assert!(!frame.contains("\x1b_G"));
    }
    // No changes on rejection or a fully clipped placement.
    for (w, h) in [(0, 1), (u32::MAX, u32::MAX), (1, 3), (1, 1)] {
        assert_eq!(
            ui.draw_rgb(area, &red_blue, w, h, options),
            Err(Error::InvalidImage)
        );
    }
    ui.draw_rgb(Rect::new(4, 0, 8, 8), &red_blue, 1, 2, options)?;
    assert!(ui.render()?.is_empty());
    Ok(())
}

#[test]
fn mono_screen_overrides_image_mode_and_fits_after_clipping() -> Result<()> {
    let mut ui = Tidal::new(4, 1)?;
    let area = Rect::new(1, 0, 90, 1);
    ui.set_mode(Mode::Mono)?;
    ui.draw_rgb(area, &[255; 3], 1, 1, ImageOptions::default())?;
    assert_eq!(ui.snapshot()?, " @@ ");
    ui.draw_rgb(
        area,
        &[255; 3],
        1,
        1,
        ImageOptions {
            fit: ImageFit::Cover,
            mode: ImageMode::Half,
            background: 0,
        },
    )?;
    assert_eq!(ui.snapshot()?, " @@@");
    assert!(!std::str::from_utf8(ui.render()?).unwrap().contains("38;"));
    ui.set_mode(Mode::Rgb)?;
    ui.draw_rgb(
        area,
        &[0; 3],
        1,
        1,
        ImageOptions {
            background: 0xffffff,
            mode: ImageMode::Mono,
            ..Default::default()
        },
    )?;
    assert_eq!(ui.snapshot()?, "   @");
    Ok(())
}

struct Preview(ImageProtocol);

impl App for Preview {
    fn image_protocol(&self) -> ImageProtocol {
        self.0
    }

    fn event(&mut self, _: Event) -> Action {
        Action::Ignore
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let opts = ImageOptions {
            mode: ImageMode::Half,
            ..Default::default()
        };
        ui.draw_rgb(ui.area(), &[255, 0, 0, 0, 255, 0], 1, 2, opts)
    }
}

#[test]
fn headless_images_always_render_cells() -> Result<()> {
    assert_eq!(ImageProtocol::default(), ImageProtocol::Cells);
    for protocol in [
        ImageProtocol::Cells,
        ImageProtocol::Auto,
        ImageProtocol::Kitty,
    ] {
        let mut app = Preview(protocol);
        let mut screen = TestScreen::new(&mut app, 1, 1, Options::default())?;
        assert!(screen.step(Duration::ZERO)?.is_some());
        assert_eq!(screen.snapshot()?, "▀");
    }
    Ok(())
}

#[test]
fn forced_kitty_rejects_unsupported_sessions_before_opening_terminal() {
    for terminal in [
        TerminalOptions {
            inline_rows: 1,
            ..Default::default()
        },
        TerminalOptions {
            controlling_tty: true,
            ..Default::default()
        },
    ] {
        let options = Options {
            terminal,
            ..Default::default()
        };
        assert_eq!(
            run(&mut Preview(ImageProtocol::Kitty), options),
            Err(Error::InvalidTerminalOptions)
        );
        assert!(matches!(
            TestScreen::new(&mut Preview(ImageProtocol::Kitty), 1, 1, options),
            Err(Error::InvalidTerminalOptions)
        ));
        // Auto still allows a portable cell fallback in both sessions.
        assert!(TestScreen::new(&mut Preview(ImageProtocol::Auto), 1, 1, options).is_ok());
    }
}
