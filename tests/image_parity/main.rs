use std::io::{self, Write};
use tidal_kit::{
    ImageFit::*, ImageMode::*, ImageOptions, Mode, PixelRect, PixelSurface, Rect, Tidal,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut image = PixelSurface::new(13, 7)?;
    let mut p = image.canvas();
    p.gradient(PixelRect::new(0., 0., 13., 7.), 0x123456, 0x341142, 255)?;
    p.with_clip(PixelRect::new(2., 1., 9., 5.), |c| {
        c.rect(PixelRect::new(0., 2., 8., 5.).rounded(2.), 0x20cf95, 170)?;
        c.line((1., 6.), (10., 0.), 1.5, 0xffcc66, 204)
    })?;
    p.circle(10., 4., 2., 0x759bff, 180)?;
    p.pixel(12, 0, 0xff0099, 255)?;
    let mut out = io::stdout().lock();
    out.write_all(image.rgb())?;

    let area = Rect::new(2, 1, 12, 7);
    for fit in [Contain, Stretch, Cover] {
        for (i, mode) in [Quadrants, Half, Mono, Quadrants].into_iter().enumerate() {
            let mut ui = Tidal::new(10, 5)?;
            if i == 3 {
                ui.set_mode(Mode::Mono)?;
            }
            let opts = ImageOptions {
                fit,
                mode,
                background: 0x345678,
            };
            image.draw_to(&mut ui, area, opts)?;
            write!(out, "{}\0", ui.snapshot()?)?;
            out.write_all(ui.render()?)?;
            out.write_all(&[0])?;
            ui.draw_rgb(area, image.rgb(), 13, 7, opts)?;
            assert!(ui.render()?.is_empty());
        }
    }
    Ok(())
}
