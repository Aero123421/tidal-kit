//! Cell drawing is available without the optional pixels library.
use std::time::Duration;
use tidal_kit::{
    run, Action, App, Error, Event, ImageFit, ImageMetrics, ImageMode, ImageOptions, ImageProtocol,
    Mode, Options, PaneKind, Rect, Result, Style, TerminalOptions, TestScreen, Tidal,
};

#[test]
fn measure_clips_recomputes_on_resize_and_leaves_the_frame_clean() -> Result<()> {
    let mut ui = Tidal::new(12, 6)?;
    ui.text(0, 0, "untouched", Style::default())?;
    let before = ui.snapshot()?;
    ui.render()?;
    let area = Rect::new(2, 1, 11, 3);
    assert_eq!(
        ui.measure_image(area),
        Some(ImageMetrics {
            kind: PaneKind::Cells,
            width: 80,
            height: 48,
            raster_width: 40,
            raster_height: 24,
        })
    );
    for empty in [
        Rect::new(0, 0, 0, 1),
        Rect::new(0, 0, 1, 0),
        Rect::new(12, 0, 1, 1),
        Rect::new(u32::MAX, 1, u32::MAX, u32::MAX),
    ] {
        assert_eq!(ui.measure_image(empty), None);
    }
    assert_eq!(ui.snapshot()?, before);
    assert!(ui.render()?.is_empty());

    ui.set_mode(Mode::Mono)?;
    ui.resize(5, 2)?;
    let m = ui.measure_image(area).unwrap();
    assert_eq!(m.kind, PaneKind::Cells);
    assert_eq!((m.width, m.height), (24, 16));
    assert_eq!((m.raster_width, m.raster_height), (12, 8));
    assert_eq!(
        ui.measure_image(Rect::new(2, 1, u32::MAX, u32::MAX)),
        Some(m)
    );
    ui.resize(2, 1)?;
    assert_eq!(ui.measure_image(area), None);
    Ok(())
}

#[test]
fn local_images_fit_after_clipping_to_nested_views() -> Result<()> {
    let mut ui = Tidal::new(7, 3)?;
    ui.fill(ui.area(), '.', Style::default());
    let mut parent = ui.view(Rect::new(1, 0, 5, 2));
    let mut pane = parent.view(Rect::new(1, 1, 99, 99));
    let area = Rect::new(2, 0, 99, 99); // Only two cells at (4, 1) remain.
    let size = pane.measure_image(area).unwrap();
    assert_eq!(size.kind, PaneKind::Cells);
    assert_eq!((size.width, size.height), (16, 16));
    assert_eq!((size.raster_width, size.raster_height), (8, 8));
    let rgb = [0, 0, 0, 255, 255, 255];
    let opts = ImageOptions {
        fit: ImageFit::Stretch,
        mode: ImageMode::Mono,
        ..Default::default()
    };
    pane.draw_rgb(area, &rgb, 2, 1, opts)?;
    for outside in [
        Rect::new(4, 0, 1, 1),
        Rect::new(0, 1, 1, 1),
        Rect::new(u32::MAX, 0, 99, 99),
    ] {
        assert!(pane.measure_image(outside).is_none());
        pane.draw_rgb(outside, &rgb, 2, 1, opts)?;
        assert_eq!(
            pane.draw_rgb(outside, &rgb[..3], 2, 1, opts),
            Err(Error::InvalidImage)
        );
    }
    assert_eq!(ui.snapshot()?, ".......\n.... @.\n.......");
    Ok(())
}

#[test]
fn raster_limits_preserve_the_target_aspect_ratio() -> Result<()> {
    for (w, h) in [(8192, 4), (16, 8192), (512, 256)] {
        let ui = Tidal::new(w, h)?;
        let m = ui.measure_image(ui.area()).unwrap();
        assert_eq!((m.width, m.height), (8 * w, 16 * h));
        assert!((1..=4096).contains(&m.raster_width));
        assert!((1..=4096).contains(&m.raster_height));
        assert!(m.raster_width * m.raster_height <= 1_048_576);
        assert_eq!(m.width * m.raster_height, m.height * m.raster_width);
    }
    Ok(())
}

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

struct Preview(ImageProtocol, Option<(u16, u16)>);

impl App for Preview {
    fn image_protocol(&self) -> ImageProtocol {
        self.0
    }

    fn sixel_cell(&self) -> Option<(u16, u16)> {
        self.1
    }

    fn event(&mut self, _: Event) -> Action {
        self.1 = Some((12, 0));
        Action::Redraw
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        assert_eq!(ui.measure_image(ui.area()).unwrap().kind, PaneKind::Cells);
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
    for (protocol, wire) in [
        (ImageProtocol::Cells, 0),
        (ImageProtocol::Auto, 1),
        (ImageProtocol::Kitty, 2),
        (ImageProtocol::Sixel, 3),
    ] {
        assert_eq!(protocol as u32, wire);
        let mut app = Preview(protocol, None);
        let mut screen = TestScreen::new(&mut app, 1, 1, Options::default())?;
        assert!(screen.step(Duration::ZERO)?.is_some());
        assert_eq!(screen.snapshot()?, "▀");
    }
    Ok(())
}

#[test]
fn explicit_graphics_reject_unsupported_sessions_before_opening_terminal() {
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
        for protocol in [ImageProtocol::Kitty, ImageProtocol::Sixel] {
            assert_eq!(
                run(&mut Preview(protocol, None), options),
                Err(Error::InvalidTerminalOptions)
            );
            assert!(matches!(
                TestScreen::new(&mut Preview(protocol, None), 1, 1, options),
                Err(Error::InvalidTerminalOptions)
            ));
        }
        // Auto still allows a portable cell fallback in both sessions.
        assert!(TestScreen::new(&mut Preview(ImageProtocol::Auto, None), 1, 1, options).is_ok());
    }
}

#[test]
fn explicit_cells_require_sixel_and_valid_dimensions_before_open() {
    use ImageProtocol::*;
    for (protocol, cell) in [
        (Auto, (12, 24)),
        (Kitty, (12, 24)),
        (Cells, (12, 24)),
        (Sixel, (0, 1)),
        (Sixel, (1, 0)),
        (Sixel, (257, 1)),
        (Sixel, (1, u16::MAX)),
    ] {
        let mut app = Preview(protocol, Some(cell));
        assert_eq!(
            run(&mut app, Options::default()),
            Err(Error::InvalidTerminalOptions)
        );
        assert!(matches!(
            TestScreen::new(&mut app, 1, 1, Options::default()),
            Err(Error::InvalidTerminalOptions)
        ));
    }
}

#[test]
fn sixel_cell_size_is_checked_again_before_drawing() -> Result<()> {
    for cell in [(1, 256), (256, 1), (12, 24)] {
        let mut app = Preview(ImageProtocol::Sixel, Some(cell));
        let mut screen = TestScreen::new(&mut app, 1, 1, Options::default())?;
        assert!(screen.step(Duration::ZERO)?.is_some());
        assert_eq!(screen.snapshot()?, "▀");
        screen.feed(b"x");
        assert_eq!(
            screen.step(Duration::ZERO),
            Err(Error::InvalidTerminalOptions)
        );
        assert!(screen.step(Duration::ZERO)?.is_none());
    }
    Ok(())
}
