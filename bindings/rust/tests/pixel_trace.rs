#![cfg(feature = "pixels")]

use tidal_kit::{
    Brush, BrushResult, Button, Error, Event, MouseKind, MousePixels, PixelError, PixelRect,
    PixelSurface, PixelTraceOptions, Rect, Result, Tidal, TracePlot,
};

#[test]
fn projected_points_hit_the_original_brush_bucket() -> Result<()> {
    let mut ui = Tidal::new(10, 4)?;
    let lane = Rect::new(2, 1, 7, 2);
    let mut brush = Brush::default();
    for pitch in [5, 8] {
        let area = Rect::new(3, 1, lane.w * pitch, 12);
        let mut image = PixelSurface::new(area.x + area.w, area.y + area.h)?;
        for n in [1, 5, 9, 74] {
            let samples: Vec<_> = (0..n).map(|i| (i % 7) as f32).collect();
            let cells = brush.draw(&mut ui, lane, &samples, Default::default())?;
            let options = PixelTraceOptions {
                columns: cells.area.w,
                ..Default::default()
            };
            let plot = image
                .canvas()
                .trace(area, &samples, cells.extent().unwrap(), options)?;
            for (i, &value) in samples.iter().enumerate() {
                let (x, y) = plot.point(i, value).unwrap();
                let pixel = MousePixels {
                    x: lane.x * pitch + (x as u32 - area.x),
                    y: lane.y * 6 + (y as u32 - area.y),
                    cell_width: pitch,
                    cell_height: 6,
                };
                let press = Event::Mouse {
                    button: Button::Left,
                    kind: MouseKind::Press,
                    x: pixel.x / pitch,
                    y: pixel.y / 6,
                    mods: Default::default(),
                };
                assert_eq!(
                    brush.handle_with_pixels(press, Some(pixel))?,
                    BrushResult::Preview
                );
                assert!(brush.range().unwrap().contains(&i));
                brush.cancel()?;
            }
        }
    }
    Ok(())
}

#[test]
fn clips_strokes_without_changing_the_projection() -> Result<()> {
    let mut image = PixelSurface::new(17, 15)?;
    let bg = 0x102030;
    image.canvas().clear(bg)?;
    let area = Rect::new(2, 1, 13, 13);
    let clip = PixelRect::new(7., 0., 3., 15.);
    let plot = image.canvas().with_clip(clip, |c| {
        c.trace(area, &[-2., 2.], (-1., 1.), Default::default())
    })?;
    assert_eq!(plot.point(0, -2.), None);
    assert_eq!(image.color_at(8, 7), Some(0x69e1e5));
    for y in 0..15 {
        for x in 0..17 {
            if !(7..10).contains(&x) || !(1..14).contains(&y) {
                assert_eq!(image.color_at(x, y), Some(bg));
            }
        }
    }
    drop(image);
    assert_eq!(plot.point(0, -1.), Some((2.5, 13.5)));
    assert_eq!(plot.point(1, 1.), Some((14.5, 1.5)));
    assert_eq!(plot.point(2, 0.), None);
    assert_eq!(plot.point(usize::MAX, 0.), None);
    Ok(())
}

#[test]
fn gaps_survive_compression_and_transparent_strokes() -> Result<()> {
    let mut image = PixelSurface::new(1, 9)?;
    let area = Rect::new(0, 0, 1, 9);
    let data = [0., f32::NAN, 8., f32::INFINITY, 4.];
    let mut options = PixelTraceOptions {
        color: 0xff0000,
        thickness: 1.,
        ..Default::default()
    };
    let plot = image.canvas().trace(area, &data, (0., 8.), options)?;
    for y in 0..9 {
        assert_eq!(
            image.color_at(0, y),
            Some(if y % 4 == 0 { options.color } else { 0 })
        );
    }
    assert_eq!(plot.point(1, f32::NAN), None);
    assert_eq!(plot.point(3, f32::INFINITY), None);
    let before = image.rgb().to_vec();
    options.alpha = 0;
    image.canvas().trace(area, &[0., 8.], (0., 8.), options)?;
    image
        .canvas()
        .trace(area, &[], (0., 8.), Default::default())?;
    assert_eq!(image.rgb(), before);
    Ok(())
}

#[test]
fn invalid_trace_does_not_paint() -> Result<()> {
    let mut image = PixelSurface::new(3, 3)?;
    let area = Rect::new(0, 0, 3, 3);
    let opts = PixelTraceOptions::default();
    let mut canvas = image.canvas();
    let err = Err(Error::Pixels(PixelError::Draw));
    for bad in [
        Rect::default(),
        Rect::new(8191, 0, 2, 1),
        Rect::new(u32::MAX, 1, 1, 1),
    ] {
        assert_eq!(canvas.trace(bad, &[0.], (0., 0.), opts), err);
    }
    for bad in [(1., 0.), (0., f32::INFINITY), (f32::NAN, 1.)] {
        assert_eq!(canvas.trace(area, &[0.], bad, opts), err);
    }
    for bad in [
        PixelTraceOptions {
            columns: 8193,
            ..opts
        },
        PixelTraceOptions {
            color: 0x1000000,
            ..opts
        },
        PixelTraceOptions {
            thickness: f32::NAN,
            ..opts
        },
        PixelTraceOptions {
            thickness: 17.,
            ..opts
        },
        PixelTraceOptions {
            thickness: 0.,
            ..opts
        },
    ] {
        assert_eq!(canvas.trace(area, &[0.], (0., 0.), bad), err);
    }
    let oversized = vec![0.; TracePlot::MAX_SAMPLES + 1];
    assert_eq!(canvas.trace(area, &oversized, (0., 0.), opts), err);
    assert_eq!(image.rgb(), &[0; 27]);
    Ok(())
}
