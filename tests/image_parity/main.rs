use std::io::{self, Read, Write};
use tidal_kit::{
    FillRule::{EvenOdd, NonZero},
    Gradient, GradientKind, GradientSpread, GradientStop,
    ImageFit::*,
    ImageMode::*,
    ImageOptions, Mode, PathCommand as P, PixelFont, PixelRect, PixelSurface, PixelTraceOptions,
    Rect, Sampling, Tidal, Transform, VectorPath,
};

fn path_scene(out: &mut impl Write) -> Result<(), Box<dyn std::error::Error>> {
    let commands = [
        P::move_to(3., 3.),
        P::line_to(17., 3.),
        P::quadratic_to(23., 4., 19., 13.),
        P::cubic_to(17., 18., 2., 19., 3., 3.),
        P::close(),
        P::move_to(7., 7.),
        P::line_to(11., 7.),
        P::line_to(11., 10.),
        P::line_to(7., 10.),
        P::close(),
    ];
    let path = VectorPath::with_tolerance(&commands, 0.125)?;
    let t = Transform::IDENTITY.scale(1.5, 1.25).translate(4., 2.);
    let mut image = PixelSurface::new(48, 32)?;
    let mut p = image.canvas();
    p.clear(0x172330)?;
    p.fill_path(&path, t, EvenOdd, 0x64ced3, 178)?;
    p.stroke_path(&path, t, 1.75, 0xffdf97, 211)?;
    let b = path.stroke_bounds(t, 1.5)?.unwrap();
    assert!(b.min_y == 5. && b.contains(19., 5.));
    let n = path.nearest(19., 2.75, t)?.unwrap();
    assert_eq!(
        (n.x, n.y, n.distance, n.t, n.segment),
        (19., 5.75, 3., 0.5, 0)
    );
    let flip = Transform::IDENTITY.scale(2., -4.).translate(8., 12.);
    assert_eq!(flip.apply_vector(3., 5.)?, (6., -20.));
    assert_eq!(flip.inverse()?.try_apply(14., -8.)?, (3., 5.));
    out.write_all(&[
        image.width() as u8,
        image.height() as u8,
        path.contains(17., 12., t, EvenOdd)? as u8,
        path.contains(17., 12., t, NonZero)? as u8,
        path.contains_stroke(9., 6., t, 1.75)? as u8,
    ])?;
    out.write_all(image.rgb())?;

    let mut dest = PixelSurface::new(50, 26)?;
    let mut canvas = dest.canvas();
    canvas.clear(0x03172f)?;
    let mut view = image.viewport(20, 20)?;
    assert_eq!(view.pixel_at(2., 1.)?, None);
    assert_eq!(view.pixel_at(10., 10.)?, Some((24, 16)));
    canvas.draw_view(&image, &view, (1, 2), Sampling::Auto, 255)?;
    view.zoom_at(4., 10., 10.)?;
    view.drag(2.5, -1.25)?;
    view.resize(22, 18)?;
    assert_eq!(view.pixel_at(11., 9.)?, Some((22, 16)));
    canvas.draw_view(&image, &view, (24, 1), Sampling::Nearest, 221)?;
    canvas.with_clip(PixelRect::new(42., 15., 7., 9.), |c| {
        c.draw_view(&image, &view, (39, 13), Sampling::Linear, 197)
    })?;
    out.write_all(dest.rgb())?;

    let stop = |offset, color, alpha| GradientStop {
        offset,
        color,
        alpha,
    };
    let stops = [
        stop(0., 0x123456, 255),
        stop(0.5, 0xd34e73, 192),
        stop(0.5, 0x34dda0, 240),
        stop(1., 0xff0022, 0),
    ];
    let paint = |kind, spread| Gradient::new(kind, spread, (20., 14.), (28., 14.), &stops);
    let linear = paint(GradientKind::Linear, GradientSpread::Repeat)?;
    let radial = paint(GradientKind::Radial, GradientSpread::Reflect)?;
    let sweep = paint(GradientKind::Sweep, GradientSpread::Pad)?;
    for gradient in [&linear, &radial, &sweep] {
        for (x, y) in [(20., 14.), (24., 14.), (14., 14.), (20., 4.), (30., 14.)] {
            let (color, alpha) = gradient.sample(x, y)?;
            out.write_all(&color.to_be_bytes()[1..])?;
            out.write_all(&[alpha])?;
        }
    }
    let mut p = image.canvas();
    p.clear(0x0e1624)?;
    p.with_clip(PixelRect::new(10., 3., 29., 19.), |c| {
        c.paint_rect(PixelRect::new(2., 4., 34., 23.).rounded(7.), &linear, 205)?;
        c.fill_gradient(&path, t, NonZero, &radial, 183)?;
        c.stroke_gradient(&path, t, 2.25, &sweep, 229)
    })?;
    let curves = [
        P::arc(39., 23., 6., 6., 0., -std::f32::consts::FRAC_PI_2),
        P::line_to(39., 23.),
        P::close(),
        P::arc(35., 27., 10., 3., 0.25, 4.25),
        P::close(),
    ];
    let arcs = VectorPath::with_tolerance(&curves, 0.125)?;
    p.fill_gradient(&arcs, Transform::IDENTITY, EvenOdd, &sweep, 199)?;
    p.stroke_path(&arcs, Transform::IDENTITY, 1.25, 0xffda86, 231)?;
    out.write_all(image.rgb())?;
    out.write_all(image.encode_png()?)?;
    Ok(())
}

fn trace_scene(out: &mut impl Write) -> Result<(), Box<dyn std::error::Error>> {
    let sparse = [0., 7., f32::NAN, 4., f32::INFINITY, -2., 9.];
    let mut dense = [1.; 97];
    dense[6] = 7.;
    dense[81] = 6.;
    dense[96] = 0.;
    dense[32..58].fill(f32::NAN);
    let mut image = PixelSurface::new(36, 27)?;
    let mut p = image.canvas();
    p.clear(0x07101f)?;
    let area = Rect::new(2, 1, 32, 11);
    let extent = (0., 7.);
    let invalid = PixelTraceOptions {
        thickness: 17.,
        ..Default::default()
    };
    assert!(p.trace(area, &sparse, extent, invalid).is_err());
    let normal = PixelTraceOptions {
        columns: 4,
        ..Default::default()
    };
    let top = p.trace(area, &sparse, extent, normal)?;
    let bottom = p.with_clip(PixelRect::new(2., 15., 25., 11.), |c| {
        c.trace(
            Rect::new(2, 15, 28, 11),
            &dense,
            extent,
            PixelTraceOptions {
                columns: 4,
                thickness: 2.25,
                color: 0xe68047,
                alpha: 183,
            },
        )
    })?;
    for (lane, values) in [(top, &sparse[..]), (bottom, &dense[..])] {
        for (i, &v) in values.iter().enumerate() {
            let pt = match lane.point(i, v) {
                Some((x, y)) => [(4. * x) as u8, (4. * y) as u8],
                None => [255, 255],
            };
            out.write_all(&pt)?;
        }
    }
    out.write_all(image.rgb())?;
    Ok(())
}

fn atlas_scene(out: &mut impl Write) -> Result<(), Box<dyn std::error::Error>> {
    let label = "海g月";
    let mut atlas = Vec::new();
    io::stdin().read_to_end(&mut atlas)?;
    let mut image = PixelSurface::new(48, 54)?;
    image.canvas().clear(0)?;
    image.set_atlas(&atlas)?;
    for (row, size) in [16., 15., 16.].into_iter().enumerate() {
        if row == 2 {
            image.clear_atlas()?;
        }
        let font = PixelFont {
            size,
            bold: true,
            tracking: 0.375,
        };
        let m = image.metrics(label, font)?;
        let advance = image
            .canvas()
            .text(2., (row * 18) as f32, label, font, 0xffffff, 255)?;
        assert_eq!(advance, m.advance);
        for value in [m.advance, m.baseline, m.left, m.top, m.right, m.bottom] {
            out.write_all(&value.to_le_bytes())?;
        }
        out.write_all(&m.fallback.to_le_bytes())?;
        out.write_all(&m.missing.to_le_bytes())?;
    }
    out.write_all(image.rgb())?;
    Ok(())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stdout().lock();
    path_scene(&mut out)?;
    trace_scene(&mut out)?;
    atlas_scene(&mut out)?;
    let mut image = PixelSurface::new(13, 7)?;
    let mut p = image.canvas();
    p.gradient(PixelRect::new(0., 0., 13., 7.), 0x123456, 0x341142, 255)?;
    p.with_clip(PixelRect::new(2., 1., 9., 5.), |c| {
        c.rect(PixelRect::new(0., 2., 8., 5.).rounded(2.), 0x20cf95, 170)?;
        c.line((1., 6.), (10., 0.), 1.5, 0xffcc66, 204)
    })?;
    p.circle(10., 4., 2., 0x759bff, 180)?;
    p.pixel(12, 0, 0xff0099, 255)?;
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
