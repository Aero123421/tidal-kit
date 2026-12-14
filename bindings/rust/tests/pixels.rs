#![cfg(feature = "pixels")]

use std::panic::{catch_unwind, AssertUnwindSafe};
use tidal_kit::{
    Error, ImageOptions, PixelCanvas, PixelError, PixelFont, PixelRect, PixelSurface, PngOptions,
    Result, TextMetrics, Tidal,
};

#[test]
fn pixel_surface_draws_into_a_local_canvas() -> Result<()> {
    use tidal_kit::{ImageFit, Mode, Rect, Style};

    let mut p = PixelSurface::new(2, 1)?;
    p.rgb_mut()[3..].fill(255);
    let mut ui = Tidal::new(4, 1)?;
    ui.fill(ui.area(), '.', Style::default());
    ui.set_mode(Mode::Mono)?;
    let opts = ImageOptions {
        fit: ImageFit::Stretch,
        ..Default::default()
    };
    let area = ui.area();
    p.draw_to_canvas(&mut ui.view(Rect::new(1, 0, 2, 1)), area, opts)?;
    assert_eq!(ui.snapshot()?, ". @.");
    Ok(())
}

#[test]
fn rgb_resize_and_cell_output() -> Result<()> {
    for (w, h) in [(0, 1), (1, 8193), (4096, 2049), (u32::MAX, u32::MAX)] {
        assert!(matches!(
            PixelSurface::new(w, h),
            Err(Error::Pixels(PixelError::InvalidSize))
        ));
    }
    let mut image = PixelSurface::new(2, 2)?;
    assert_eq!(image.rgb(), &[0; 12]);
    image.rgb_mut()[..3].fill(255);
    assert_eq!(image.color_at(0, 0), Some(0xffffff));
    assert_eq!(image.color_at(1, 1), Some(0));
    assert_eq!(image.color_at(2, 0), None);
    assert_eq!(image.color_at(u32::MAX, 1), None);
    image.resize(2, 2)?;
    assert_eq!(
        image.resize(0, 0),
        Err(Error::Pixels(PixelError::InvalidSize))
    );
    assert_eq!(&image.rgb()[..3], &[255; 3]);
    let mut ui = Tidal::new(1, 1)?;
    let area = ui.area();
    image.draw_to(&mut ui, area, ImageOptions::default())?;
    let frame = ui.render()?.to_vec();
    assert!(!frame.is_empty());
    ui.draw_rgb(area, image.rgb(), 2, 2, ImageOptions::default())?;
    assert!(ui.render()?.is_empty());
    image.resize(1, 3)?;
    assert_eq!(image.color_at(0, 0), Some(0));
    assert_eq!(image.color_at(1, 1), None);
    assert_eq!((image.width(), image.height()), (1, 3));
    assert_eq!(image.rgb(), &[0; 9]);
    Ok(())
}

#[test]
fn clip_restored_after_nesting_failure_and_unwind() -> Result<()> {
    let mut image = PixelSurface::new(3, 1)?;
    let a = PixelRect::new(0., 0., 2., 1.);
    let b = PixelRect::new(1., 0., 2., 1.);
    image.canvas().with_clip(a, |c| {
        c.clear(0xff0000)?;
        c.with_clip(b, |nested| nested.clear(0x00ff00))
    })?;
    assert_eq!(image.rgb(), &[255, 0, 0, 0, 255, 0, 0, 0, 0]);

    fn nested(c: &mut PixelCanvas<'_>, n: u32) -> Result<()> {
        if n == 0 {
            return Ok(());
        }
        c.with_clip(PixelRect::new(0., 0., 1., 1.), |next| nested(next, n - 1))
    }
    nested(&mut image.canvas(), 32)?;
    assert_eq!(
        nested(&mut image.canvas(), 33),
        Err(Error::Pixels(PixelError::Clip))
    );
    assert!(catch_unwind(AssertUnwindSafe(|| {
        let _: Result<()> = image.canvas().with_clip(a, |_| panic!("stop painting"));
    }))
    .is_err());
    image.canvas().clear(0xffffff)?;
    assert_eq!(image.rgb(), &[255; 9]);
    image.resize(2, 2)?;
    Ok(())
}

#[test]
fn composite_mask_and_validation() -> Result<()> {
    let mut image = PixelSurface::new(2, 1)?;
    let dest = PixelRect::new(0., 0., 2., 1.);
    image.canvas().composite(&[10, 20, 30], (1, 1), dest, 255)?;
    assert_eq!(image.rgb(), &[10, 20, 30, 10, 20, 30]);
    let mut c = image.canvas();
    c.clear(0)?;
    c.mask(&[12, 255, 128], (3, 1), (-1, 0), 0xffffff, 255)?;
    assert_eq!(
        c.mask(&[], (1, 1), (0, 0), 0, 255),
        Err(Error::Pixels(PixelError::InvalidData))
    );
    assert_eq!(
        c.composite(&[0; 4], (1, 1), dest, 255),
        Err(Error::Pixels(PixelError::InvalidData))
    );
    assert_eq!(
        c.composite(&[], (u32::MAX, 1), dest, 255),
        Err(Error::Pixels(PixelError::InvalidSize))
    );
    assert_eq!(image.rgb(), &[255, 255, 255, 128, 128, 128]);
    Ok(())
}

#[test]
fn shapes_colors_and_font_advance() -> Result<()> {
    let mut image = PixelSurface::new(100, 40)?;
    let mut c = image.canvas();
    let card = PixelRect::new(4., 4., 92., 32.).rounded(6.);
    c.pixel(-1, 2, 0xff00ff, 255)?;
    c.gradient(card, 0x203040, 0x112233, 255)?;
    c.shadow(card, 2., 0, 128)?;
    c.glow(25., 10., 8., 0xff0000, 128)?;
    c.glass(card, 3, 0xffffff, 20)?;
    c.border(card, 1., 0xffffff, 200)?;
    c.rect(PixelRect::new(10., 10., 20., 20.), 0, 200)?;
    c.circle(20., 20., 8., 0x00ff00, 255)?;
    c.line((20., 20.), (80., 20.), 2., 0x22ccff, 255)?;
    let font = PixelFont {
        size: 18.,
        bold: true,
        tracking: 0.5,
    };
    let advance = c.text(30., 10., "Café", font, 0xffffff, 255)?;
    assert!(advance > 0.);
    assert_eq!(font.measure("Café")?, advance);
    assert_eq!(
        PixelFont::new(0.).measure("abc"),
        Err(Error::Pixels(PixelError::Text))
    );
    assert_eq!(
        font.measure(&"é".repeat(2049)),
        Err(Error::Pixels(PixelError::Text))
    );
    for result in [
        c.clear(0x1000000),
        c.glass(card, 257, 0, 0),
        c.circle(f32::NAN, 0., 0., 0, 0),
    ] {
        assert_eq!(result, Err(Error::Pixels(PixelError::Draw)));
    }
    assert!(image.rgb().iter().any(|&v| v > 0));
    Ok(())
}

// TKA1. One 3 × 2 coverage mask for 海 at size 16, bearing (-1, 2), advance 8.25.
const ATLAS: &[u8] = b"TKA1\0\0\x01\0\
    \x77\x6d\0\0\x1c\0\0\0\x03\0\x02\0\xff\xff\x02\0\x10\x02\x10\0\
    \xff\x80\0\0\x40\xff";

#[test]
fn atlas_metrics_follow_the_surface_and_drawn_masks() -> Result<()> {
    let mut image = PixelSurface::new(1, 1)?;
    let font = PixelFont::new(16.);
    let original = image.metrics("海", font)?;
    assert_eq!((original.fallback, original.missing), (0, 1));
    let mut bytes = ATLAS.to_vec();
    image.set_atlas(&bytes)?;
    bytes.fill(0);
    for bad in [&[][..], &bytes, &ATLAS[..33], &vec![0; (16 << 20) + 1]] {
        assert_eq!(image.set_atlas(bad), Err(Error::Pixels(PixelError::Atlas)));
    }
    image.load_png_exact(PNG, 0)?;
    image.resize(64, 24)?;
    let expected = TextMetrics {
        advance: 8.25,
        baseline: 16. * 0.864,
        left: -1.,
        top: 2.,
        right: 2.,
        bottom: 4.,
        fallback: 1,
        missing: 0,
    };
    assert_eq!(image.metrics("海", font)?, expected);
    assert_eq!(
        image.metrics("海", PixelFont { bold: true, ..font })?,
        expected
    );
    assert_eq!(image.metrics("海", PixelFont::new(16.5))?.missing, 1);
    assert_eq!(PixelSurface::new(1, 1)?.metrics("海", font)?, original);
    assert_eq!(font.measure("海")?, original.advance);
    let mixed = image.metrics("A海月", font)?;
    assert_eq!((mixed.fallback, mixed.missing), (1, 1));
    assert_eq!(
        image.canvas().text(0., 0., "A海月", font, 0, 0)?,
        mixed.advance
    );

    image
        .canvas()
        .with_clip(PixelRect::new(0., 0., 2., 4.), |c| {
            assert_eq!(c.metrics("海", font)?, expected);
            assert_eq!(c.text(1., 0., "海", font, 0xffffff, 255)?, expected.advance);
            Ok(())
        })?;
    assert_eq!(image.color_at(0, 2), Some(0xffffff));
    assert_eq!(image.color_at(1, 2), Some(0x808080));
    assert_eq!(image.color_at(2, 3), Some(0)); // clipped
    image.clear_atlas()?;
    assert_eq!(image.metrics("海", font)?, original);
    assert_eq!(image.color_at(0, 2), Some(0xffffff));
    Ok(())
}

#[test]
fn metrics_observe_byte_limits_and_separate_ink_from_advance() -> Result<()> {
    let image = PixelSurface::new(1, 1)?;
    let font = PixelFont::new(16.);
    let spaces = image.metrics("   ", font)?;
    assert!(spaces.advance > 0.);
    assert_eq!(
        (spaces.left, spaces.top, spaces.right, spaces.bottom),
        (0., 0., 0., 0.)
    );
    let tight = PixelFont {
        tracking: -64.,
        ..font
    };
    assert_eq!(image.metrics("AV", tight)?.advance, 0.);
    let limit = "é".repeat(2048);
    assert_eq!(image.metrics(&limit, font)?.advance, font.measure(&limit)?);
    for result in [
        image.metrics(&(limit + "a"), font),
        image.metrics("A", PixelFont::new(f32::NAN)),
        image.metrics(
            "A",
            PixelFont {
                tracking: 65.,
                ..font
            },
        ),
    ] {
        assert_eq!(result, Err(Error::Pixels(PixelError::Text)));
    }
    Ok(())
}

#[test]
fn png_export_round_trips_and_can_be_kept_across_output_reuse() -> Result<()> {
    let rgb = [255, 0, 7, 0, 255, 15, 19, 0, 255, 41, 42, 43];
    let mut image = PixelSurface::new(2, 2)?;
    image.rgb_mut().copy_from_slice(&rgb);
    let snapshot = image.encode_png()?.to_vec();
    assert!(snapshot.starts_with(b"\x89PNG\r\n\x1a\n"));
    assert_eq!(&snapshot[24..29], &[8, 2, 0, 0, 0]); // RGB8, non-interlaced
    assert_eq!(image.rgb(), rgb);
    image.kitty(1, 1, 1)?;
    assert_eq!(image.encode_png()?, snapshot);
    image.resize(1, 1)?;
    assert_ne!(image.encode_png()?, snapshot);
    drop(image);

    let mut decoded = PixelSurface::new(1, 1)?;
    decoded.load_png_exact(&snapshot, 0)?;
    assert_eq!((decoded.width(), decoded.height()), (2, 2));
    assert_eq!(decoded.rgb(), rgb);
    Ok(())
}

#[test]
fn kitty_encodes_exact_bytes_without_implicit_io() -> Result<()> {
    let mut image = PixelSurface::new(1, 1)?;
    image.rgb_mut().copy_from_slice(&[1, 2, 3]);
    assert_eq!(
        image.kitty(42, 2, 1)?,
        b"\x1b_Ga=T,f=24,s=1,v=1,i=42,c=2,r=1,C=1,q=2,m=0;AQID\x1b\\"
    );
    assert_eq!(image.remove_kitty(42)?, b"\x1b_Ga=d,d=I,i=42,q=2;\x1b\\");
    assert_eq!(image.kitty(0, 1, 1), Err(Error::Pixels(PixelError::Kitty)));
    assert_eq!(image.kitty(1, 0, 1), Err(Error::Pixels(PixelError::Kitty)));
    assert_eq!(image.remove_kitty(0), Err(Error::Pixels(PixelError::Kitty)));
    Ok(())
}

// A 2 × 1 RGBA PNG with one red pixel and one transparent pixel.
const PNG: &[u8] = &[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 1, 8, 6, 0,
    0, 0, 244, 34, 127, 138, 0, 0, 0, 15, 73, 68, 65, 84, 120, 156, 99, 248, 207, 192, 0, 68, 12,
    12, 0, 12, 252, 1, 255, 92, 253, 20, 149, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
];
// Checksummed chunk prefixes for early decoder rejection.
const TALL: &[u8] = &[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 32, 1, 8, 6, 0,
    0, 0, 59, 159, 70, 22,
];
const DEPTH_16: &[u8] = &[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 1, 16, 6, 0,
    0, 0, 164, 178, 163, 201,
];
const ANIMATED: &[u8] = &[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 1, 8, 6, 0,
    0, 0, 244, 34, 127, 138, 0, 0, 0, 8, 97, 99, 84, 76, 0, 0, 0, 2, 0, 0, 0, 0, 243, 141, 147,
    112,
];

#[test]
fn png_preserves_image_on_error_and_replaces_on_success() -> Result<()> {
    let mut image = PixelSurface::from_png(PNG, PngOptions::default())?;
    assert_eq!(image.rgb(), &[255, 0, 0, 255, 255, 255]);
    let options = PngOptions {
        background: 0x001122,
        ..Default::default()
    };
    for (bytes, opts, reason) in [
        (&[][..], options, PixelError::PngInvalid),
        (
            PNG,
            PngOptions {
                max_width: 0,
                ..options
            },
            PixelError::PngInvalidOptions,
        ),
        (TALL, options, PixelError::PngTooLarge),
        // With allow_tall the decoder reads past the header and sees truncation.
        (
            TALL,
            PngOptions {
                allow_tall: true,
                ..options
            },
            PixelError::PngInvalid,
        ),
        (DEPTH_16, options, PixelError::PngUnsupported),
        (ANIMATED, options, PixelError::PngAnimated),
    ] {
        assert_eq!(image.load_png(bytes, opts), Err(Error::Pixels(reason)));
        assert_eq!(image.rgb(), &[255, 0, 0, 255, 255, 255]);
    }
    image.resize(4, 4)?;
    image.load_png(PNG, options)?;
    assert_eq!((image.width(), image.height()), (2, 1));
    image.resize(4, 4)?;
    image.load_png_exact(PNG, 0x001122)?;
    assert_eq!((image.width(), image.height()), (2, 1));
    assert_eq!(
        image.load_png_exact(TALL, 0),
        Err(Error::Pixels(PixelError::PngTooLarge))
    );
    assert_eq!(image.rgb(), &[255, 0, 0, 0, 17, 34]);
    Ok(())
}

#[test]
fn gradient_stops_and_sampling() -> Result<()> {
    use tidal_kit::{Gradient, GradientKind::*, GradientSpread::*, GradientStop};
    let a = GradientStop {
        offset: 0.,
        color: 0xff0000,
        alpha: 0,
    };
    let b = GradientStop {
        offset: 1.,
        color: 0x00ff00,
        alpha: 255,
    };
    let make = |end, stops: &[GradientStop]| Gradient::new(Linear, Pad, (0., 0.), end, stops);
    assert_eq!(
        make((0., 0.), &[a, b]),
        Err(Error::Pixels(PixelError::Draw))
    );
    for invalid in [
        &[a][..],
        &[a; 17],
        &[b, a],
        &[
            GradientStop {
                color: 1 << 24,
                ..a
            },
            b,
        ],
        &[
            GradientStop {
                offset: f32::NAN,
                ..a
            },
            b,
        ],
    ] {
        assert_eq!(
            make((1., 0.), invalid),
            Err(Error::Pixels(PixelError::Draw))
        );
    }
    for (kind, spread, x, y) in [
        (Linear, Repeat, -1., 0.),
        (Radial, Reflect, 0., 3.),
        (Sweep, Pad, -1., 0.),
    ] {
        let fade = Gradient::new(kind, spread, (0., 0.), (2., 0.), &[a, b])?;
        assert_eq!(fade.sample(x, y)?, (0x00ff00, 128));
        assert_eq!(
            fade.sample(f32::NAN, y),
            Err(Error::Pixels(PixelError::Draw))
        );
    }
    Ok(())
}

#[test]
fn gradient_is_fixed_across_clipping_and_path_transforms() -> Result<()> {
    use tidal_kit::{
        FillRule, Gradient, GradientKind, GradientSpread, GradientStop, PathCommand as P,
        Transform, VectorPath,
    };
    let red = GradientStop {
        offset: 0.,
        color: 0xff0000,
        alpha: 255,
    };
    let blue = GradientStop {
        offset: 1.,
        color: 0x0000ff,
        alpha: 255,
    };
    let paint = Gradient::new(
        GradientKind::Linear,
        GradientSpread::Pad,
        (0.5, 0.),
        (4.5, 0.),
        &[
            red,
            GradientStop { offset: 0.5, ..red },
            GradientStop {
                offset: 0.5,
                ..blue
            },
            blue,
        ],
    )?;
    assert_eq!(paint.sample(2.5, 1.5)?, (blue.color, 255));
    let mut image = PixelSurface::new(6, 6)?;
    let r = PixelRect::new(0., 0., 6., 6.).rounded(1.);
    image
        .canvas()
        .with_clip(PixelRect::new(1., 0., 5., 6.), |c| {
            c.paint_rect(r, &paint, 255)
        })?;
    assert_eq!(image.color_at(0, 2), Some(0));
    assert_eq!(image.color_at(1, 2), Some(red.color));
    assert_eq!(image.color_at(2, 2), Some(blue.color));
    let path = VectorPath::new(&[
        P::move_to(0., 0.),
        P::line_to(4., 0.),
        P::line_to(4., 4.),
        P::line_to(0., 4.),
        P::close(),
    ])?;
    let m = Transform::IDENTITY.translate(1., 1.);
    image.canvas().clear(0)?;
    image
        .canvas()
        .fill_gradient(&path, m, FillRule::EvenOdd, &paint, 255)?;
    assert_eq!(image.color_at(2, 2), Some(blue.color));
    image.canvas().clear(0)?;
    image.canvas().stroke_gradient(&path, m, 2., &paint, 255)?;
    assert_eq!(image.color_at(2, 1), Some(blue.color));
    assert_eq!(image.color_at(2, 2), Some(0));
    let before = image.rgb().to_vec();
    assert_eq!(
        image.canvas().stroke_gradient(&path, m, 0., &paint, 255),
        Err(Error::Pixels(PixelError::Draw))
    );
    assert_eq!(
        image.canvas().paint_rect(r.rounded(-1.), &paint, 255),
        Err(Error::Pixels(PixelError::Draw))
    );
    assert_eq!(image.rgb(), before);
    Ok(())
}
