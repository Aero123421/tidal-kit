#![cfg(feature = "pixels")]

use tidal_kit::{Error, ImageViewport, PixelError, PixelRect, PixelSurface, Result, Sampling};

const INVALID: Error = Error::Pixels(PixelError::Viewport);

#[test]
fn fit_and_pointer_zoom_use_continuous_pixel_centers() -> Result<()> {
    let mut view = ImageViewport::new((8, 4), (16, 16))?;
    assert_eq!(view.source_size(), (8, 4));
    assert_eq!(view.target_size(), (16, 16));
    assert_eq!(view.center(), (4., 2.));
    assert_eq!((view.zoom(), view.scale()), (1., 2.));
    assert_eq!(view.pixel_at(0., 4.)?, Some((0, 0)));
    assert_eq!(view.pixel_at(15.5, 11.5)?, Some((7, 3)));
    for (x, y) in [(1., 3.5), (8., 12.), (-0.5, 8.), (16., 8.)] {
        assert_eq!(view.pixel_at(x, y)?, None);
    }
    assert_eq!(view.unproject(0., 0.)?, (0., -2.));
    assert_eq!(view.project(-1., -1.)?, (-2., 2.));

    let fitted = view;
    let p = view.unproject(4.5, 8.5)?;
    view.zoom_at(4., 4.5, 8.5)?;
    assert_eq!(view.unproject(4.5, 8.5)?, p);
    assert_eq!(view.project(p.0, p.1)?, (4.5, 8.5));
    view.move_to(4., 2.)?;
    view.drag(2., -1.)?;
    assert_eq!(view.center(), (3.75, 2.125));
    view.resize(22, 18)?;
    assert_eq!(view.target_size(), (22, 18));
    assert_eq!((view.zoom(), view.scale()), (4., 11.));
    assert_eq!(view.center(), (3.75, 2.125));
    let local = view.project(3.1, 2.8)?;
    let point = view.unproject(local.0, local.1)?;
    assert!((point.0 - 3.1).abs() < 1e-12 && (point.1 - 2.8).abs() < 1e-12);
    view.reset()?;
    assert_eq!(view, ImageViewport::new((8, 4), (22, 18))?);
    assert_eq!(fitted.target_size(), (16, 16));
    Ok(())
}

#[test]
fn invalid_geometry_is_distinct_from_a_miss_and_preserves_the_view() -> Result<()> {
    for size in [(0, 1), (1, 8193), (u32::MAX, 1)] {
        assert_eq!(ImageViewport::new(size, (1, 1)), Err(INVALID));
    }
    let mut v = ImageViewport::new((8192, 8192), (65535, 65535))?;
    v.zoom_at(10000., 0., 0.)?;
    assert_eq!(v.zoom(), 8192.);
    v.zoom_at(-1., 0., 0.)?;
    assert_eq!(v.zoom(), 1.);
    let original = v;
    for size in [(1, 0), (65536, 1), (1, u32::MAX)] {
        assert_eq!(v.resize(size.0, size.1), Err(INVALID));
        assert_eq!(v, original);
    }
    for bad in [f64::NAN, f64::INFINITY, -1_048_577., 1_048_577.] {
        assert_eq!(v.zoom_at(bad, 0., 0.), Err(INVALID));
        assert_eq!(v.zoom_at(2., 0., bad), Err(INVALID));
        assert_eq!(v.move_to(bad, 0.), Err(INVALID));
        assert_eq!(v.drag(1., bad), Err(INVALID));
        assert_eq!(v.project(bad, 1.), Err(INVALID));
        assert_eq!(v.unproject(1., bad), Err(INVALID));
        assert_eq!(v.pixel_at(bad, 1.), Err(INVALID));
        assert_eq!(v, original);
    }
    assert_eq!(v.pixel_at(-1_048_576., 0.)?, None);
    Ok(())
}

#[test]
fn nearest_matches_hits_inside_a_clip_at_a_negative_origin() -> Result<()> {
    let mut src = PixelSurface::new(5, 3)?;
    for (i, b) in src.rgb_mut().iter_mut().enumerate() {
        *b = i as u8 + 1;
    }
    let v = src.viewport(11, 12)?;
    let mut dst = PixelSurface::new(12, 14)?;
    dst.canvas()
        .with_clip(PixelRect::new(1., 2., 8., 10.), |c| {
            c.draw_view(&src, &v, (-1, 1), Sampling::Nearest, 255)
        })?;
    for y in 0..14 {
        for x in 0..12 {
            let hit = v.pixel_at(x as f64 + 1.5, y as f64 - 0.5)?;
            let expected: &[u8] = match hit {
                Some((sx, sy)) if (1..9).contains(&x) && (2..12).contains(&y) => {
                    &src.rgb()[((sy * 5 + sx) * 3) as usize..][..3]
                }
                _ => &[0; 3],
            };
            assert_eq!(&dst.rgb()[3 * (y * 12 + x)..][..3], expected, "({x},{y})");
        }
    }
    Ok(())
}

#[test]
fn automatic_sampling_averages_when_shrinking_and_preserves_texels_when_enlarging() -> Result<()> {
    let mut src = PixelSurface::new(2, 1)?;
    src.rgb_mut()[3..].fill(255);
    let mut dst = PixelSurface::new(4, 2)?;
    let mut view = src.viewport(4, 2)?;
    dst.canvas()
        .draw_view(&src, &view, (0, 0), Sampling::Auto, 255)?;
    assert_eq!(&dst.rgb()[..6], &[0; 6]);
    assert_eq!(&dst.rgb()[6..12], &[255; 6]);
    dst.canvas()
        .draw_view(&src, &view, (0, 0), Sampling::Linear, 255)?;
    assert_eq!(
        &dst.rgb()[..12],
        &[0, 0, 0, 64, 64, 64, 191, 191, 191, 255, 255, 255]
    );

    dst.canvas().clear(0)?;
    view.resize(1, 1)?;
    let mut c = dst.canvas();
    c.draw_view(&src, &view, (0, 0), Sampling::default(), 255)?;
    c.draw_view(&src, &view, (1, 0), Sampling::Nearest, 255)?;
    c.draw_view(&src, &view, (2, 0), Sampling::Nearest, 128)?;
    c.draw_view(&src, &view, (3, 0), Sampling::Nearest, 0)?;
    assert_eq!(
        &dst.rgb()[..12],
        &[128, 128, 128, 255, 255, 255, 128, 128, 128, 0, 0, 0]
    );
    Ok(())
}

#[test]
fn source_replacement_and_rejected_draws_are_atomic() -> Result<()> {
    let mut source = PixelSurface::new(3, 2)?;
    let view = source.viewport(3, 2)?;
    let mut dst = PixelSurface::new(3, 2)?;
    dst.canvas().clear(0xffffff)?;
    for at in [(i32::MIN, 0), (0, 1_048_577)] {
        assert_eq!(
            dst.canvas()
                .draw_view(&source, &view, at, Sampling::Auto, 255),
            Err(INVALID)
        );
    }
    dst.canvas()
        .draw_view(&source, &view, (1_048_576, 0), Sampling::Auto, 255)?;
    source.resize(2, 3)?;
    assert_eq!(
        dst.canvas()
            .draw_view(&source, &view, (0, 0), Sampling::Auto, 255),
        Err(INVALID)
    );
    assert_eq!(dst.rgb(), &[255; 18]);
    drop(source);
    let other = PixelSurface::new(3, 2)?;
    dst.canvas()
        .draw_view(&other, &view, (0, 0), Sampling::Auto, 255)?;
    assert_eq!(dst.rgb(), &[0; 18]);
    Ok(())
}
