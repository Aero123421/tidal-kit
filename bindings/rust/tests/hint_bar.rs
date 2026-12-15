use tidal_kit::{
    key_caption, measure_hint_bar, Align, Attrs, DesignRole, DesignState, Error, Event, Hint,
    HintBarLayout, HintBarOptions, HintVariant, Key, Modifiers, Rect, Result, Shortcut, Shortcuts,
    Style, Theme, ThemePreset, Tidal, MAX_TEXT_BYTES,
};

#[test]
fn shortcut_activation_tracks_the_declared_scope_not_visible_slots() -> Result<()> {
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    enum Action {
        Save,
        Next,
    }
    let ctrl = Modifiers {
        ctrl: true,
        ..Default::default()
    };
    let keys = Shortcuts::new(&[
        Shortcut::new(Action::Save, Key::Enter, "保存する")
            .caption("改行")
            .compact("保存")
            .priority(1),
        Shortcut::reminder("↑↓", "Move"),
        Shortcut::new(Action::Next, Key::Character('Y'), "Next").keyboard_only(),
        Shortcut::new(Action::Save, Key::Character('s'), "Save").modifiers(ctrl),
        Shortcut::new(Action::Next, Key::Character('s'), "Skip").disabled(true),
    ])?;
    let hints = keys.hints();
    assert_eq!(hints[3].key, "Ctrl+s");
    assert_eq!(keys.disabled(), &[4]);
    let options = HintBarOptions {
        disabled: keys.disabled(),
        ..Default::default()
    };
    let bar = measure_hint_bar(80, 1, &hints, options)?;
    for (i, slot) in bar.slots().iter().enumerate() {
        let index = bar.hit(slot.key.x, slot.key.y);
        assert_eq!(index, (i != 4).then_some(i));
        assert_eq!(
            index.and_then(|j| keys.action_at(j)),
            matches!(i, 0 | 3).then_some(Action::Save)
        );
    }
    assert_eq!(keys.action_at(4), None);
    assert_eq!(keys.action_at(usize::MAX), None);
    let narrow = measure_hint_bar(9, 1, &hints, options)?;
    assert_eq!(narrow.shown, 1);
    assert!(narrow.slots()[0].compact);
    let plain = |key| Event::Key {
        key,
        mods: Modifiers::default(),
    };
    assert_eq!(keys.match_unhandled(plain(Key::Enter)), Some(Action::Save));
    let next = plain(Key::Character('Y'));
    assert_eq!(keys.match_unhandled(next), Some(Action::Next));
    assert_eq!(
        keys.match_unhandled(Event::Key {
            key: Key::Character('s'),
            mods: ctrl
        }),
        Some(Action::Save)
    );
    for event in [
        plain(Key::Character('y')),
        plain(Key::Character('s')),
        Event::Key {
            key: Key::Character('Y'),
            mods: ctrl,
        },
        Event::Focus(true),
        Event::PasteBegin,
        Event::PasteByte(b'Y'),
        Event::PasteEnd,
        Event::Unknown([1, 0, b'Y' as u32, 0, 0, 0]),
    ] {
        assert_eq!(keys.match_unhandled(event), None);
    }
    let modal = Shortcuts::new(&[Shortcut::new(Action::Save, Key::Character('Y'), "Yes")])?;
    assert_eq!(modal.match_unhandled(next), Some(Action::Save));
    Ok(())
}

#[test]
fn shortcuts_validate_the_entire_scope_before_use() -> Result<()> {
    let all = Modifiers {
        ctrl: true,
        alt: true,
        shift: true,
    };
    assert_eq!(
        key_caption(Key::Backspace, all)?,
        "Ctrl+Alt+Shift+Backspace"
    );
    let plain = Modifiers::default();
    assert_eq!(key_caption(Key::Character('海'), plain)?, "海");
    assert_eq!(key_caption(Key::Character(' '), plain)?, "Space");
    assert_eq!(key_caption(Key::Function(12), plain)?, "F12");
    let reject = |entries: &[Shortcut<'_, u8>]| {
        assert!(matches!(Shortcuts::new(entries), Err(Error::InvalidHints)));
    };
    let save = Shortcut::new(0, Key::Enter, "Save");
    reject(&[]);
    reject(&[save.disabled(true), save.caption("OK")]);
    for key in [
        Key::Character('\0'),
        Key::Character('\u{200b}'),
        Key::Function(0),
        Key::Function(13),
    ] {
        reject(&[Shortcut::new(0, key, "Save").caption("ok")]);
    }
    for bad in ["", "  ", "\u{200b}", "a\nb", "a\0b"] {
        reject(&[save.caption(bad)]);
        reject(&[Shortcut::reminder(bad, "Move")]);
    }
    reject(&[Shortcut::reminder("?", "Help").modifiers(all)]);
    let large = "a".repeat(MAX_TEXT_BYTES - 1);
    let entry = Shortcut::new(0, Key::Character('a'), &large);
    Shortcuts::new(&[entry])?;
    reject(&[entry.compact("x")]);
    let mut entries = [Shortcut::reminder("?", "Help"); 65];
    entries[63] = save.disabled(true);
    let keys = Shortcuts::new(&entries[..64])?;
    assert_eq!(keys.disabled(), &[63]);
    assert_eq!(keys.hints().len(), 64);
    reject(&entries);
    Ok(())
}

#[test]
fn presets_and_states_resolve_complete_styles() -> Result<()> {
    for (preset, theme) in [
        (ThemePreset::Default, Theme::default()),
        (ThemePreset::Dusk, Theme::DUSK),
        (ThemePreset::HighContrastLight, Theme::HIGH_CONTRAST_LIGHT),
        (ThemePreset::HighContrastDark, Theme::HIGH_CONTRAST_DARK),
    ] {
        assert_eq!(Theme::preset(preset)?, theme);
    }
    for preset in [ThemePreset::Paper, ThemePreset::Harbor] {
        let mut theme = Theme::preset(preset)?;
        assert_ne!(theme, Theme::default());
        theme.accent = 0x334455;
        let cap = |state| theme.style(DesignRole::Keycap, state);
        assert_eq!(
            cap(DesignState::default())?,
            Style::new(theme.accent, theme.selected).with(Attrs::BOLD)
        );
        let mut active = DesignState::HOVERED | DesignState::FOCUSED;
        assert!(cap(DesignState::HOVERED)?.attrs.contains(Attrs::UNDERLINE));
        assert_eq!(cap(active)?, cap(DesignState::FOCUSED)?);
        active |= DesignState::PRESSED;
        assert_eq!(cap(active)?, cap(DesignState::PRESSED)?);
        assert!(cap(active)?.attrs.contains(Attrs::UNDERLINE));
        active |= DesignState::DISABLED | DesignState::SELECTED;
        assert_eq!(cap(active)?, cap(DesignState::DISABLED)?);
        theme.edge = 0x1000000;
        assert_eq!(
            theme.style(DesignRole::Border, DesignState::default()),
            Err(Error::InvalidTheme)
        );
    }
    Ok(())
}

#[test]
fn unicode_layout_matches_nested_drawing_and_hit_testing() -> Result<()> {
    let mut ui = Tidal::new(50, 8)?;
    let items = [
        Hint::new("👩‍💻", "Code"),
        Hint::new("e\u{301}", "編集"),
        Hint::new("海", "保存"),
    ];
    for variant in [
        HintVariant::Minimal,
        HintVariant::Keycaps,
        HintVariant::Segmented,
        HintVariant::Floating,
        HintVariant::Toolbar,
    ] {
        let options = HintBarOptions {
            variant,
            alignment: Align::Center,
            theme: Theme::preset(ThemePreset::Paper)?,
            separator: Some("·"),
            ..Default::default()
        };
        let active = HintBarOptions {
            hovered: Some(0),
            focused: Some(1),
            selected: Some(2),
            pressed: Some(2),
            disabled: &[1],
            ..options
        };
        ui.fill(ui.area(), '.', Style::default());
        let mut pane = ui.view(Rect::new(1, 1, 46, 6));
        let area = Rect::new(2, 1, u32::MAX, u32::MAX);
        let idle = pane.hint_bar(area, &items, options)?;
        let layout = pane.hint_bar(area, &items, active)?;
        assert_eq!(layout, measure_hint_bar(44, 5, &items, active)?);
        assert_eq!((layout.variant, layout.shown), (variant, 3));
        assert_eq!(layout.frame, idle.frame);
        for (i, slot) in layout.slots().iter().enumerate() {
            assert_eq!(slot.bounds, idle.slots()[i].bounds);
            assert_eq!(slot.disabled, i == 1);
            assert_eq!(slot.key.w, [2, 1, 2][i]);
            assert_eq!(slot.label.w, 4);
            let cell = pane
                .cell_at(area.x + slot.key.x, area.y + slot.key.y)
                .unwrap();
            assert_eq!(cell.text(), items[i].key);
            let expected = (i != 1).then_some(i);
            for x in slot.bounds.x..slot.bounds.x + slot.bounds.w {
                assert_eq!(layout.hit(x, slot.bounds.y), expected);
            }
            if i > 0 {
                assert_eq!(slot.separator.w, 1);
                assert_eq!(layout.hit(slot.separator.x, slot.separator.y), None);
            }
        }
        assert_eq!(layout.hit(u32::MAX, u32::MAX), None);
        assert_eq!(pane.cell_at(area.x - 1, area.y).unwrap().text(), ".");
        assert_eq!(
            pane.cell_at(area.x, area.y + layout.frame.h)
                .unwrap()
                .text(),
            "."
        );
    }
    Ok(())
}

#[test]
fn fallback_wrap_and_optional_strings_use_cell_widths() -> Result<()> {
    let items = [
        Hint::new("A", "Help"),
        Hint {
            key: "海",
            label: "保存",
            compact: Some(""),
            priority: 1,
        },
    ];
    for variant in [HintVariant::Floating, HintVariant::Toolbar] {
        let options = HintBarOptions {
            variant,
            ..Default::default()
        };
        let layout = measure_hint_bar(2, 1, &items, options)?;
        assert_eq!(layout.variant, HintVariant::Keycaps);
        assert_eq!(layout.shown, 1);
        assert!(layout.slots()[0].bounds.is_empty());
        assert!(layout.slots()[1].compact);
        assert_eq!(layout.slots()[1].label_text(items[1]), "");
        assert_eq!(layout.hit(1, 0), Some(1));
        assert_eq!(layout.hit(2, 0), None);
    }

    let options = HintBarOptions {
        variant: HintVariant::Segmented,
        padding: Some(0),
        wrap: true,
        ..Default::default()
    };
    let wrapped = measure_hint_bar(6, 2, &items, options)?;
    assert_eq!(wrapped.shown, 2);
    assert_eq!(wrapped.hit(0, 0), Some(0));
    assert_eq!(wrapped.hit(0, 1), Some(1));
    assert_eq!(wrapped.hit(0, 2), None);
    let wide = measure_hint_bar(40, 1, &items, options)?;
    assert!(!wide.slots()[1].separator.is_empty());
    let plain = measure_hint_bar(
        40,
        1,
        &items,
        HintBarOptions {
            gap: 0,
            separator: Some(""),
            ..options
        },
    )?;
    assert_eq!((plain.gap, plain.padding), (2, 0));
    assert!(plain.slots()[1].separator.is_empty());
    assert_eq!(plain.slots()[1].label_text(items[1]), "保存");
    Ok(())
}

#[test]
fn high_bits_and_style_overrides_survive_the_ffi() -> Result<()> {
    let mut ui = Tidal::new(256, 1)?;
    let items = [Hint::new("k", "L"); HintBarLayout::MAX_ITEMS];
    let key = Style::new(0, 0);
    let label = Style::new(0x667788, 0x112233).with(Attrs::ITALIC);
    let divider = Style::new(0xabcdef, 0x112233).with(Attrs::STRIKE);
    let surface = Style::new(0x445566, 0x112233);
    let options = HintBarOptions {
        key: Some(key),
        label: Some(label),
        surface: Some(surface),
        divider: Some(divider),
        separator: Some("|"),
        gap: 1,
        disabled: &[0, 31, 32, 63],
        ..Default::default()
    };
    let layout = ui.hint_bar(ui.area(), &items, options)?;
    assert_eq!(layout.shown, items.len());
    for (i, slot) in layout.slots().iter().enumerate() {
        assert_eq!(slot.disabled, options.disabled.contains(&i));
    }
    let slot = layout.slots()[2];
    assert_eq!(ui.cell_at(slot.key.x, 0).unwrap().style, key);
    assert_eq!(ui.cell_at(slot.label.x, 0).unwrap().style, label);
    assert_eq!(ui.cell_at(slot.separator.x, 0).unwrap().style, divider);
    assert_eq!(ui.cell_at(255, 0).unwrap().style, surface);
    Ok(())
}

#[test]
fn primary_and_trailing_keep_original_indices_and_resolve_background() -> Result<()> {
    let mut ui = Tidal::new(40, 1)?;
    let items = [
        Hint::new("S", "Save"),
        Hint::new("F1", "Help"),
        Hint::new("Esc", "Quit"),
    ];
    let options = HintBarOptions {
        alignment: Align::Center,
        primary: Some(0),
        trailing: Some(1),
        padding: Some(1),
        surface: Some(Style::new(0x123456, 0x789abc).with(Attrs::REVERSE)),
        ..Default::default()
    };
    let layout = ui.hint_bar(ui.area(), &items, options)?;
    assert_eq!(layout, measure_hint_bar(40, 1, &items, options)?);
    assert_eq!(layout.background, 0x123456);
    let first = layout.slots()[0];
    assert_eq!(first.bounds.x, 0);
    assert_eq!(first.key.x, 1);
    assert_eq!(first.cap, first.key);
    assert_eq!(first.bounds.w, first.label.x + first.label.w + 1);
    for x in [first.key.x, first.label.x] {
        let style = ui.cell_at(x, 0).unwrap().style;
        assert_eq!(style.fg, options.theme.accent);
        assert!(style.attrs.contains(Attrs::BOLD));
    }
    assert_eq!(layout.hit(0, 0), Some(0));
    assert_eq!(layout.hit(12, 0), None);
    assert_eq!(layout.hit(39, 0), Some(2));
    assert_eq!(
        layout.slots()[1].bounds.x + layout.slots()[1].bounds.w + layout.gap,
        layout.slots()[2].bounds.x
    );
    Ok(())
}

#[test]
fn keep_gap_preserves_spacing_and_original_indices() -> Result<()> {
    let mut ui = Tidal::new(5, 1)?;
    let mut items = [Hint::new("A", ""), Hint::new("B", ""), Hint::new("Q", "")];
    items[2].priority = 1;
    let soft = measure_hint_bar(5, 1, &items, HintBarOptions::default())?;
    assert_eq!((soft.shown, soft.gap), (3, 1));
    let key = Style::new(0x458df0, 0);
    for (gap, expected) in [(0, 2), (3, 3)] {
        let options = HintBarOptions {
            keep_gap: true,
            gap,
            key: Some(key),
            ..Default::default()
        };
        let cells = ui.hint_bar(ui.area(), &items, options)?;
        assert_eq!(cells, measure_hint_bar(5, 1, &items, options)?);
        assert_eq!((cells.shown, cells.gap), (2, expected));
        assert_eq!(cells.slots()[1].bounds.w, 0);
        assert_eq!(cells.hit(expected, 0), None);
        assert_eq!(cells.hit(expected + 1, 0), Some(2));
        assert_eq!(ui.cell_at(expected + 1, 0).unwrap().style, key);
        #[cfg(feature = "pixels")]
        {
            let mut image = tidal_kit::PixelSurface::new(50, 24)?;
            let pixels = image
                .hint_bar(Rect::new(0, 0, 50, 24), 10, 24, &items, options)?
                .unwrap();
            assert_eq!(pixels.cells, cells);
            let x = (expected + 1) * 10;
            assert_eq!(pixels.hit(x - 1, 0), None);
            assert_eq!(pixels.hit(x, 0), Some(2));
        }
    }
    Ok(())
}

#[test]
fn reserved_columns_hold_positions_without_extending_targets() -> Result<()> {
    let mut ui = Tidal::new(12, 1)?;
    let options = HintBarOptions {
        reserve: &[4],
        ..Default::default()
    };
    let items = [Hint::new("A", ""), Hint::new("B", "")];
    let layout = ui.hint_bar(ui.area(), &items, options)?;
    assert_eq!(layout, measure_hint_bar(12, 1, &items, options)?);
    assert_eq!(layout.slots()[0].bounds.w, 1);
    assert_eq!(layout.slots()[1].key.x, 6);
    assert_eq!(layout.hit(3, 0), None);
    assert_eq!(layout.hit(6, 0), Some(1));
    assert_eq!(ui.cell_at(6, 0).unwrap().text(), "B");
    let natural = HintBarOptions {
        reserve: &[0],
        ..options
    };
    assert_eq!(
        measure_hint_bar(12, 1, &items, natural)?.slots()[1].key.x,
        3
    );
    assert_eq!(
        measure_hint_bar(4, 1, &items, options)?,
        measure_hint_bar(4, 1, &items, natural)?
    );
    for label in ["Play", "Pause"] {
        let items = [Hint::new("P", label), Hint::new("N", "Next")];
        let options = HintBarOptions {
            reserve: &[7],
            ..options
        };
        let cells = measure_hint_bar(20, 1, &items, options)?;
        assert_eq!(cells.slots()[1].bounds.x, 9);
        #[cfg(feature = "pixels")]
        {
            let mut image = tidal_kit::PixelSurface::new(200, 24)?;
            let pixels = image
                .hint_bar(Rect::new(0, 0, 200, 24), 10, 24, &items, options)?
                .unwrap();
            assert_eq!(pixels.cells, cells);
            assert_eq!(pixels.hit(90, 0), Some(1));
        }
    }
    Ok(())
}

#[test]
fn limits_reject_before_drawing() -> Result<()> {
    let mut ui = Tidal::new(40, 2)?;
    ui.fill(ui.area(), '.', Style::default());
    ui.render()?;
    let items = [Hint::new("A", "B"); 65];
    let options = HintBarOptions::default();
    for (w, h) in [(8193, 1), (1, 8193)] {
        assert_eq!(
            measure_hint_bar(w, h, &[], options),
            Err(Error::InvalidHints)
        );
    }
    for (w, h) in [(0, 1), (1, 0)] {
        assert_eq!(measure_hint_bar(w, h, &items[..1], options)?.shown, 0);
    }
    assert_eq!(
        ui.hint_bar(ui.area(), &items, options),
        Err(Error::InvalidHints)
    );
    let separator = "x".repeat(MAX_TEXT_BYTES - 1);
    for bad in [
        HintBarOptions {
            reserve: &[0, 0],
            ..options
        },
        HintBarOptions {
            reserve: &[8193],
            ..options
        },
        HintBarOptions {
            primary: Some(1),
            ..options
        },
        HintBarOptions {
            trailing: Some(usize::MAX),
            ..options
        },
        HintBarOptions {
            hovered: Some(1),
            ..options
        },
        HintBarOptions {
            focused: Some(1),
            ..options
        },
        HintBarOptions {
            selected: Some(usize::MAX),
            ..options
        },
        HintBarOptions {
            pressed: Some(usize::MAX),
            ..options
        },
        HintBarOptions {
            disabled: &[usize::MAX],
            ..options
        },
        HintBarOptions {
            gap: 8193,
            ..options
        },
        HintBarOptions {
            padding: Some(8193),
            ..options
        },
        HintBarOptions {
            padding: Some(u32::MAX),
            ..options
        },
        HintBarOptions {
            divider: Some(Style::new(0x1000000, 0)),
            ..options
        },
        HintBarOptions {
            theme: Theme {
                muted: u32::MAX,
                ..options.theme
            },
            ..options
        },
        HintBarOptions {
            separator: Some(&separator),
            ..options
        },
    ] {
        assert_eq!(
            ui.hint_bar(ui.area(), &items[..1], bad),
            Err(Error::InvalidHints)
        );
    }
    assert!(ui.render()?.is_empty());
    Ok(())
}

#[cfg(feature = "pixels")]
#[test]
fn pixel_clip_limits_hits_without_reflow() -> Result<()> {
    use tidal_kit::{PixelRect, PixelSurface};
    let mut image = PixelSurface::new(256, 128)?;
    let area = Rect::new(5, 3, 247, 122);
    let items = [
        Hint::new("W", "Write"),
        Hint::new("Esc", "Close"),
        Hint::new("R", "Read"),
    ];
    for variant in [
        HintVariant::Minimal,
        HintVariant::Keycaps,
        HintVariant::Segmented,
        HintVariant::Floating,
        HintVariant::Toolbar,
    ] {
        let options = HintBarOptions {
            variant,
            wrap: true,
            disabled: &[1],
            focused: Some(0),
            ..Default::default()
        };
        image.canvas().clear(0xff00ff)?;
        let layout = image
            .canvas()
            .with_clip(PixelRect::new(12., 0., 230., 128.), |canvas| {
                canvas.hint_bar(area, 10, 24, &items, options)
            })?
            .expect("built-in font");
        assert_eq!(layout.area, area);
        assert_eq!(layout.clip, Rect::new(12, 3, 230, 122));
        assert_eq!(layout.cells, measure_hint_bar(24, 5, &items, options)?);
        assert_eq!(layout.cells.shown, items.len());
        assert_eq!(
            layout.rect(Rect::new(1, 2, 3, 1)),
            Rect::new(15, 51, 30, 24)
        );
        for (i, slot) in layout.cells.slots().iter().enumerate() {
            let r = layout.rect(slot.bounds);
            assert_eq!(
                layout.hit(r.x + r.w / 2, r.y + r.h / 2),
                (i != 1).then_some(i)
            );
        }
        for y in 0..128 {
            for x in 0..256 {
                let inside =
                    (12..242).contains(&x) && (3..3 + layout.cells.frame.h * 24).contains(&y);
                let expected = if inside {
                    layout.cells.hit((x - area.x) / 10, (y - area.y) / 24)
                } else {
                    None
                };
                assert_eq!(layout.hit(x, y), expected);
                assert_eq!(image.color_at(x, y) != Some(0xff00ff), inside);
            }
        }
        assert_eq!(layout.hit(u32::MAX, u32::MAX), None);
    }
    Ok(())
}

#[cfg(feature = "pixels")]
#[test]
fn pixel_fallback_and_rejection_are_atomic() -> Result<()> {
    use tidal_kit::PixelSurface;
    let mut image = PixelSurface::new(240, 24)?;
    image.rgb_mut().fill(77);
    let area = Rect::new(0, 0, 240, 24);
    let options = HintBarOptions::default();
    let items = [Hint::new("A", "Add"), Hint::new("S", "保存")];
    assert_eq!(image.hint_bar(area, 10, 24, &items, options)?, None);
    assert_eq!(image.hint_bar(area, 10, 4, &items[..1], options)?, None);
    for (bounds, cw, ch) in [
        (area, 0, 24),
        (area, 10, 0),
        (area, 8193, 24),
        (area, 10, u32::MAX),
        (Rect::new(u32::MAX, 0, 1, 1), 10, 24),
        (Rect::new(0, 8192, 1, 1), 10, 24),
    ] {
        assert_eq!(
            image.hint_bar(bounds, cw, ch, &items, options),
            Err(Error::InvalidHints)
        );
    }
    let large = "a".repeat(MAX_TEXT_BYTES);
    assert_eq!(
        image.hint_bar(area, 10, 24, &[Hint::new("a", &large)], options),
        Err(Error::InvalidHints)
    );
    assert_eq!(
        image.hint_bar(area, 10, 24, &[items[0]; 65], options),
        Err(Error::InvalidHints)
    );
    assert!(image.rgb().iter().all(|&b| b == 77));
    let hidden = image
        .hint_bar(Rect::new(0, 0, 9, 24), 10, 24, &items, options)?
        .unwrap();
    assert_eq!(hidden.cells.shown, 0);
    assert_eq!(hidden.hit(0, 0), None);
    Ok(())
}

#[cfg(feature = "pixels")]
#[test]
fn headless_presentation_preserves_cells_and_scratch() -> Result<()> {
    use tidal_kit::{Mode, PixelSurface};
    let mut scratch = PixelSurface::new(1, 1)?;
    scratch.rgb_mut().copy_from_slice(&[3, 4, 5]);
    let items = [Hint::new("A", "Add"), Hint::new("S", "保存")];
    let options = HintBarOptions {
        variant: HintVariant::Keycaps,
        disabled: &[1],
        ..Default::default()
    };
    for mode in [Mode::Rgb, Mode::Mono] {
        let mut ui = Tidal::new(28, 4)?;
        ui.set_mode(mode)?;
        ui.fill(ui.area(), '.', Style::default());
        let mut pane = ui.view(Rect::new(2, 1, 24, 3));
        let bar = Rect::new(1, 1, u32::MAX, u32::MAX);
        let layout = pane.present_hint_bar(bar, &items, options, &mut scratch)?;
        assert_eq!(layout, measure_hint_bar(23, 2, &items, options)?);
        assert_eq!(layout.shown, 2);
        assert_eq!(layout.frame.h, 1);
        assert_eq!(ui.cell_at(2, 2).unwrap().text(), ".");
        assert_eq!(ui.cell_at(26, 2).unwrap().text(), ".");
        assert_eq!(ui.cell_at(3, 3).unwrap().text(), ".");
        let snapshot = ui.snapshot()?;
        assert!(snapshot.contains("保存"));
        let bad = HintBarOptions {
            focused: Some(2),
            ..options
        };
        assert_eq!(
            ui.present_hint_bar(ui.area(), &items, bad, &mut scratch),
            Err(Error::InvalidHints)
        );
        let outside = Rect::new(u32::MAX, 1, u32::MAX, 1);
        assert_eq!(
            ui.present_hint_bar(outside, &items, options, &mut scratch)?
                .shown,
            0
        );
        assert_eq!(ui.snapshot()?, snapshot);
        assert_eq!(scratch.rgb(), &[3, 4, 5]);
    }
    Ok(())
}
