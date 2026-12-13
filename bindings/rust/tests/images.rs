//! Cell drawing is available without the optional pixels library.
use tidal_kit::{Error, ImageFit, ImageMode, ImageOptions, Mode, Rect, Result, Style, Tidal};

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
