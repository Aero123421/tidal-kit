use tidal_kit::{contrast_ratio, Attrs, ButtonState, DiffView, Mode, Result, Theme, Tidal};

fn check_high_contrast_text(ui: &Tidal) {
    for y in 0..ui.height() {
        for x in 0..ui.width() {
            let cell = ui.cell_at(x, y).unwrap();
            // Exclude whitespace and decorative box drawing.
            if cell.text().chars().any(|c| c.is_ascii_graphic()) {
                let style = cell.style;
                let ratio = contrast_ratio(style.fg, style.bg, ui.mode()).unwrap();
                assert!(
                    ratio >= 7.0,
                    "{cell:?} at ({x}, {y}) in {:?}: {ratio}",
                    ui.mode()
                );
            }
        }
    }
}

#[test]
fn high_contrast_presets_keep_code_and_diff_text_readable() -> Result<()> {
    let mut ui = Tidal::new(80, 10)?;
    let area = ui.area();
    let markdown = "Inline `code`\n\n```rust\nfn main() { println!(\"Hi!\"); } // Test\n```";
    let mut patch = DiffView::new("@@ -1 +1 @@\n-old task\n+new task\n")?;
    for theme in [Theme::HIGH_CONTRAST_LIGHT, Theme::HIGH_CONTRAST_DARK] {
        for mode in [Mode::Rgb, Mode::Indexed] {
            ui.set_mode(mode)?;
            ui.clear(theme.bg);
            ui.markdown(area, markdown, 0, theme)?;
            let text = ui.snapshot()?;
            assert!(text.contains("code") && text.contains("Hi!") && text.contains("// Test"));
            check_high_contrast_text(&ui);
            ui.clear(theme.bg);
            patch.draw(&mut ui, area, theme)?;
            let text = ui.snapshot()?;
            assert!(text.contains("old task") && text.contains("new task"));
            check_high_contrast_text(&ui);
        }
    }
    Ok(())
}

#[test]
fn palette_respects_both_rendering_modes_and_keeps_the_background() -> Result<()> {
    let standard = Theme::from_colors(0, 0xffffff, 0xffcc44, false)?;
    assert_eq!((standard.fg, standard.accent), (0xffffff, 0xffcc44));
    for (bg, high) in [(0x101321, false), (0xffffff, true), (0, true)] {
        // Text and accent start with no contrast, so both need correction.
        let theme = Theme::from_colors(bg, bg, bg, high)?;
        assert_eq!(theme.bg, bg);
        if high {
            let mut ui = Tidal::new(8, 1)?;
            ui.button_state(ui.area(), "Apply", ButtonState::Disabled, theme)?;
            let style = ui.cell_at(4, 0).unwrap().style;
            assert_eq!(style.fg, theme.muted);
            assert!(!style.attrs.contains(Attrs::DIM));
        }
        let minimum = if high { 7.0 } else { 4.5 };
        for mode in [Mode::Rgb, Mode::Indexed] {
            let ratio = |fg, bg| contrast_ratio(fg, bg, mode).unwrap();
            for text in [theme.fg, theme.muted, theme.accent] {
                for surface in [theme.bg, theme.selected] {
                    assert!(ratio(text, surface) >= minimum, "{theme:?} in {mode:?}");
                }
            }
            assert!(ratio(theme.accent, theme.edge) >= 3.0);
            if high {
                assert!(ratio(theme.edge, theme.bg) >= 3.0);
            }
        }
    }
    Ok(())
}

#[test]
fn infeasible_contrast_and_invalid_rgb_are_errors() {
    use tidal_kit::Error;
    let invalid = Err(Error::InvalidTheme);
    assert_eq!(Theme::from_colors(0x808080, 0, 0xffffff, true), invalid);
    assert_eq!(Theme::from_colors(u32::MAX, 0, 0, false), invalid);
    assert_eq!(Theme::from_colors(0, 0x1000000, 0, false), invalid);
    assert_eq!(Theme::from_colors(0, 0, 0x1000000, true), invalid);
}
