use tidal_kit::{
    arrange, flow, Align, Axis, Button, Error, Event, Flow, FlowItem, Key, Modifiers, MouseKind,
    MultiPickResult, MultiPicker, PickResult, Picker, Rect, Result, TerminalOptions, Theme, Tidal,
    Track::*, TrackSpec,
};

fn key(k: Key) -> Event {
    Event::Key {
        key: k,
        mods: Default::default(),
    }
}

#[test]
fn arrange_preserves_track_indices_across_resizes() -> Result<()> {
    let tracks = [
        TrackSpec {
            min: 12,
            max: 16,
            priority: 1,
            ..Default::default()
        },
        TrackSpec {
            min: 24,
            ..Default::default()
        },
        TrackSpec {
            priority: 2,
            ..TrackSpec::fixed(10)
        },
    ];
    let layout = |w| arrange(Rect::new(3, 5, w, 8), Axis::Columns, 2, &tracks);
    let wide = layout(66)?;
    assert!(wide.fits);
    assert_eq!((wide.shown, wide.gap, wide.spare), (3, 2, 0));
    assert_eq!(
        wide.rects,
        [
            Rect::new(3, 5, 16, 8),
            Rect::new(21, 5, 36, 8),
            Rect::new(59, 5, 10, 8)
        ]
    );
    let compact = layout(35)?;
    assert_eq!((compact.shown, compact.gap), (2, 1));
    assert_eq!(
        compact.rects,
        [
            Rect::default(),
            Rect::new(3, 5, 24, 8),
            Rect::new(28, 5, 10, 8)
        ]
    );
    let single = layout(33)?;
    assert_eq!((single.shown, single.gap, single.rects[1].w), (1, 0, 33));
    let tiny = layout(23)?;
    assert!(!tiny.fits);
    assert_eq!((tiny.shown, tiny.gap, tiny.spare), (0, 0, 23));
    assert_eq!(tiny.rects, [Rect::default(); 3]);
    Ok(())
}

#[test]
fn arrange_rows_and_bounds_are_checked_without_a_grid() -> Result<()> {
    let bounds = Rect::new(2, 3, 5, 9);
    let unit = TrackSpec::default();
    let rows = arrange(
        bounds,
        Axis::Rows,
        1,
        &[unit, TrackSpec { weight: 2, ..unit }],
    )?;
    assert_eq!(rows.rects, [Rect::new(2, 3, 5, 3), Rect::new(2, 7, 5, 5)]);
    let capped = arrange(bounds, Axis::Rows, 1, &[TrackSpec::fixed(2); 2])?;
    assert_eq!(capped.spare, 4);
    for spec in [
        TrackSpec {
            min: 2,
            max: 1,
            ..unit
        },
        TrackSpec { min: 8193, ..unit },
        TrackSpec {
            weight: 65536,
            ..unit
        },
        TrackSpec {
            priority: 256,
            ..unit
        },
    ] {
        assert_eq!(
            arrange(bounds, Axis::Columns, 0, &[spec]),
            Err(Error::InvalidLayout)
        );
    }
    assert_eq!(
        arrange(bounds, Axis::Rows, 0, &[]),
        Err(Error::InvalidLayout)
    );
    assert_eq!(
        arrange(bounds, Axis::Rows, 0, &[unit; 65]),
        Err(Error::InvalidLayout)
    );
    assert!(arrange(Rect::new(8192, 0, 1, 1), Axis::Rows, 0, &[unit]).is_err());
    assert!(arrange(bounds, Axis::Rows, 8193, &[unit]).is_err());
    Ok(())
}

fn flow_metrics(layout: &Flow) -> (u32, u32, u32, u32) {
    (layout.height, layout.lines, layout.shown, layout.row_gap)
}

#[test]
fn flow_rewraps_controls_and_hits_only_their_visible_cells() -> Result<()> {
    let items = [6, 5, 6, 10].map(|width| FlowItem::new(width, 1));
    let layout = |w, h| flow(Rect::new(2, 3, w, h), 1, 2, Align::Center, &items);
    let wide = layout(30, 5)?;
    assert_eq!(flow_metrics(&wide), (1, 1, 4, 0));
    assert_eq!(
        wide.rects,
        [
            Rect::new(2, 3, 6, 1),
            Rect::new(9, 3, 5, 1),
            Rect::new(15, 3, 6, 1),
            Rect::new(22, 3, 10, 1)
        ]
    );
    let wrapped = layout(17, 3)?;
    assert_eq!(flow_metrics(&wrapped), (3, 2, 4, 1));
    assert_eq!(
        wrapped.rects,
        [
            Rect::new(4, 3, 6, 1),
            Rect::new(11, 3, 5, 1),
            Rect::new(2, 5, 6, 1),
            Rect::new(9, 5, 10, 1)
        ]
    );
    assert_eq!(wrapped.hit(4, 3), Some(0));
    assert_eq!(wrapped.hit(10, 3), None);
    assert_eq!(wrapped.hit(9, 4), None);
    assert_eq!(wrapped.hit(18, 5), Some(3));
    assert_eq!(wrapped.hit(19, 5), None);

    let clipped = layout(17, 1)?;
    assert_eq!(flow_metrics(&clipped), (1, 1, 2, 0));
    assert_eq!(clipped.rects[..2], wrapped.rects[..2]);
    assert_eq!(clipped.rects[2..], [Rect::default(); 2]);
    assert_eq!(clipped.hit(18, 5), None);
    Ok(())
}

#[test]
fn flow_skips_hidden_items_and_clips_a_tall_oversize_item() -> Result<()> {
    let items = [(0, 1), (3, 2), (2, 0), (4, 1), (15, 3), (1, 1)].map(|(w, h)| FlowItem::new(w, h));
    let layout = |h| flow(Rect::new(5, 2, 10, h), 1, 2, Align::Right, &items);
    let blank = Rect::default();
    let short = layout(4)?;
    assert_eq!(flow_metrics(&short), (4, 2, 3, 0));
    assert_eq!(
        short.rects,
        [
            blank,
            Rect::new(7, 2, 3, 2),
            blank,
            Rect::new(11, 2, 4, 1),
            Rect::new(5, 4, 10, 2),
            blank
        ]
    );
    assert_eq!(short.hit(0, 0), None);
    assert_eq!(short.hit(7, 3), Some(1));
    assert_eq!(short.hit(11, 3), None);
    assert_eq!(short.hit(14, 5), Some(4));
    assert_eq!(short.hit(5, 6), None);
    let tall = layout(10)?;
    assert_eq!(flow_metrics(&tall), (10, 3, 4, 2));
    assert_eq!(tall.rects[..4], short.rects[..4]);
    assert_eq!(
        tall.rects[4..],
        [Rect::new(5, 6, 10, 3), Rect::new(14, 11, 1, 1)]
    );
    Ok(())
}

#[test]
fn flow_distinguishes_empty_layouts_from_invalid_inputs() -> Result<()> {
    let item = FlowItem::new(1, 1);
    let bounds = Rect::new(8191, 8191, 1, 1);
    let layout = |area, items: &[FlowItem]| flow(area, 8192, 8192, Align::Left, items);
    let full = layout(bounds, &[FlowItem::new(8192, 8192); 64])?;
    assert_eq!(full.rects.len(), 64);
    assert_eq!(full.rects[0], bounds);
    assert_eq!(full.shown, 1);
    assert_eq!(full.hit(u32::MAX, u32::MAX), None);
    for (area, size) in [
        (Rect::new(0, 0, 0, 1), item),
        (Rect::new(0, 0, 1, 0), item),
        (bounds, FlowItem::new(0, 1)),
    ] {
        let empty = layout(area, &[size])?;
        assert_eq!(flow_metrics(&empty), (0, 0, 0, 0));
        assert_eq!(empty.rects, [Rect::default()]);
    }
    for result in [
        layout(bounds, &[]),
        layout(bounds, &[item; 65]),
        layout(Rect::new(8192, 0, 1, 1), &[item]),
        layout(Rect::new(0, 8192, 1, 1), &[item]),
        layout(bounds, &[item, FlowItem::new(8193, 1)]),
        layout(bounds, &[item, FlowItem::new(1, 8193)]),
        flow(bounds, 8193, 0, Align::Left, &[item]),
        flow(bounds, 0, 8193, Align::Left, &[item]),
    ] {
        assert_eq!(result, Err(Error::InvalidLayout));
    }
    Ok(())
}

#[test]
fn layout_clips_absolute_child_rectangles() -> Result<()> {
    let mut ui = Tidal::new(40, 12)?;
    let theme = Theme::default();
    let [top, body, foot] = ui.rows(ui.area(), 0, [Fixed(1), Flex(1), Fixed(1)])?;
    assert_eq!(foot, Rect::new(0, 11, 40, 1));
    ui.label(top, "Projects", Align::Center, theme)?;
    let [nav, detail] = ui.columns(body, 1, [Percent(40), Flex(1)])?;
    assert_eq!(nav, Rect::new(0, 1, 15, 10));
    let inside = ui.titled_panel(detail, "Details", theme)?;
    assert_eq!(inside, Rect::new(17, 2, 22, 8));
    assert!(ui.markdown(inside, "# New\n\n選択", 0, theme)? > 0);
    assert_eq!(ui.paragraph(nav, "line\nline", theme)?, 2);
    ui.button(foot, "Enter", true, theme)?;
    let image = ui.snapshot()?;
    assert!(image.contains("選択") && image.contains("Projects") && image.contains("Enter"));
    assert!(image.lines().all(|line| tidal_kit::measure(line) == Ok(40)));
    let [a, b] = ui.columns(
        Rect::new(30, 10, u32::MAX, u32::MAX),
        0,
        [Fixed(3), Flex(1)],
    )?;
    assert_eq!(a, Rect::new(30, 10, 3, 2));
    assert_eq!(b, Rect::new(33, 10, 7, 2));
    assert_eq!(ui.rows(body, 0, [Percent(101)]), Err(Error::InvalidLayout));
    assert_eq!(ui.rows(body, 0, [Flex(1); 65]), Err(Error::InvalidLayout));
    assert_eq!(ui.rows(body, 0, []), Err(Error::InvalidLayout));
    assert_eq!(ui.snapshot()?, image);
    Ok(())
}

#[test]
fn paste_identity_capture_and_resize() -> Result<()> {
    let mut p = Picker::new(&[String::from("Build"), "日本語".into(), "日本語".into()])?;
    let mut ui = Tidal::new(34, 8)?;
    assert_eq!(p.handle(Event::PasteBegin), PickResult::Ignored);
    for &b in "日".as_bytes() {
        p.handle(Event::PasteByte(b));
    }
    assert_eq!(p.query(), "");
    assert_eq!(p.handle(Event::PasteEnd), PickResult::Changed);
    assert_eq!(p.query(), "日");
    assert_eq!(p.count(), 2);
    let draw = |p: &mut Picker, ui: &mut Tidal| {
        let area = ui.titled_panel(ui.area(), "Filter", Theme::default())?;
        p.draw(ui, area, true, Theme::default())
    };
    draw(&mut p, &mut ui)?;
    assert_eq!(p.selected(), Some(1));
    assert_eq!(
        p.handle(Event::Mouse {
            button: Button::Left,
            kind: MouseKind::Press,
            x: 4,
            y: 3,
            mods: Default::default()
        }),
        PickResult::Changed
    );
    assert_eq!(p.selected(), Some(2));
    for (w, h) in [(1, 1), (3, 1), (4, 2), (34, 8)] {
        ui.resize(w, h)?;
        draw(&mut p, &mut ui)?;
        assert_eq!(p.selected(), Some(2));
    }
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Chosen(2));
    assert_eq!(p.handle(key(Key::Escape)), PickResult::Cancelled);
    assert_eq!(
        p.handle(Event::Unknown([1, 1, 0, 0, 0, 0])),
        PickResult::Ignored
    );
    assert_eq!(p.handle(key(Key::Function(0))), PickResult::Ignored);
    p.reset();
    assert_eq!(p.count(), 3);
    assert_eq!(p.query(), "");
    assert_eq!(p.selected(), Some(0));
    Ok(())
}

#[test]
fn rejected_paste_is_atomic_and_large_lists_have_stable_indices() -> Result<()> {
    let mut items = Vec::new();
    for i in 0..100_000 {
        items.push(format!("job-{i:05}"));
    }
    let mut p = Picker::new(&items)?;
    drop(items);
    assert_eq!(p.count(), 100_000);
    p.handle(Event::PasteBegin);
    for b in b"99999" {
        p.handle(Event::PasteByte(*b));
    }
    assert_eq!(p.handle(Event::PasteEnd), PickResult::Changed);
    assert_eq!(p.selected(), Some(99_999));
    for invalid in [vec![0xff], vec![b'x'; 1025], vec![b'\n']] {
        p.handle(Event::PasteBegin);
        for b in invalid {
            p.handle(Event::PasteByte(b));
        }
        assert_eq!(p.handle(Event::PasteEnd), PickResult::Rejected);
        assert_eq!(p.handle(key(Key::Enter)), PickResult::Rejected);
        assert_eq!(p.query(), "99999");
        assert_eq!(p.selected(), Some(99_999));
    }
    Ok(())
}

#[test]
fn styled_picker_keeps_hit_geometry_and_query() -> Result<()> {
    use tidal_kit::{Attrs, DesignPart, DesignState, DesignSystem, StylePatch, ThemePreset};
    let mut ui = Tidal::new(40, 8)?;
    let area = Rect::new(3, 1, 32, 6);
    let mut p = Picker::new(&["hidden", "東京", "東京 docs"])?;
    let sys = DesignSystem {
        theme: Some(Theme::preset(ThemePreset::Paper)?),
        styles: &[
            (
                DesignPart::Field,
                StylePatch {
                    fg: Some(0x203785),
                    ..Default::default()
                },
            ),
            (
                DesignPart::Row,
                StylePatch {
                    bg: Some(0xeceeff),
                    ..Default::default()
                },
            ),
            (
                DesignPart::Body,
                StylePatch {
                    add: Attrs::ITALIC,
                    ..Default::default()
                },
            ),
        ],
        ..Default::default()
    };
    p.handle(key(Key::Character('東')));
    p.draw_styled(&mut ui, area, DesignState::FOCUSED, &sys)?;
    let mut marker = sys.style(
        DesignPart::Marker,
        DesignState::SELECTED | DesignState::FOCUSED,
    )?;
    marker.bg = 0xeceeff;
    assert_eq!(ui.cell_at(3, 1).unwrap().style.fg, 0x203785);
    assert_eq!(ui.cell_at(3, 2).unwrap().style, marker);
    let label = ui.cell_at(5, 2).unwrap();
    assert_eq!(label.text(), "東");
    assert!(label.style.attrs.contains(Attrs::ITALIC));
    assert_eq!(ui.cell_at(33, 2).unwrap().style.bg, marker.bg);
    assert!(ui.text_cursor().is_some());
    let before = ui.snapshot()?;
    for state in [
        DesignState::SELECTED,
        DesignState::HOVERED,
        DesignState::PRESSED,
    ] {
        assert!(p
            .draw_styled(&mut ui, Rect::new(0, 0, 10, 4), state, &sys)
            .is_err());
    }
    assert!(p
        .draw_styled(
            &mut ui,
            Rect::new(8192, 0, 1, 1),
            DesignState::default(),
            &sys
        )
        .is_err());
    assert_eq!(ui.snapshot()?, before);
    assert_eq!(
        p.handle(Event::Mouse {
            button: Button::Left,
            kind: MouseKind::Press,
            x: 5,
            y: 3,
            mods: Modifiers::default(),
        }),
        PickResult::Changed
    );
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Chosen(2));
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(p.query(), "東");
    Ok(())
}

#[test]
fn styled_checklist_disabled_paint_preserves_checks_and_does_not_block_input() -> Result<()> {
    use tidal_kit::{DesignPart, DesignState, DesignSystem, StylePatch};
    let mut ui = Tidal::new(30, 6)?;
    let area = Rect::new(0, 0, 50, 8);
    let mut p = MultiPicker::new(&["docs", "build", "build"])?;
    p.set_checked(0, true)?;
    p.handle(key(Key::Character('b')));
    let sys = DesignSystem {
        styles: &[(
            DesignPart::Footer,
            StylePatch {
                fg: Some(0x203785),
                ..Default::default()
            },
        )],
        ..Default::default()
    };
    p.draw_styled(
        &mut ui,
        area,
        DesignState::FOCUSED | DesignState::DISABLED,
        &sys,
    )?;
    assert!(ui.text_cursor().is_none());
    assert_eq!(ui.cell_at(6, 1).unwrap().text(), "b");
    assert_eq!(ui.cell_at(0, 5).unwrap().style.fg, 0x203785);
    let disabled = ui.cell_at(0, 1);
    p.draw_styled(&mut ui, area, DesignState::DISABLED, &sys)?;
    assert_eq!(ui.cell_at(0, 1), disabled);
    assert_eq!(p.checked()?, [0]);
    assert_eq!(p.handle(key(Key::Function(2))), MultiPickResult::Changed);
    assert_eq!(p.checked()?, [0, 1]);
    p.draw_styled(
        &mut ui,
        area,
        DesignState::FOCUSED,
        &DesignSystem::default(),
    )?;
    assert!(ui.snapshot()?.contains("[x] build"));
    Ok(())
}

#[test]
fn checklist_keeps_original_indices_through_filtering() -> Result<()> {
    use MultiPickResult::*;
    let mut p = MultiPicker::new(&["海 1", "build", "海 1", "docs"])?;
    p.set_checked(3, true)?;
    p.set_checked(3, true)?;
    assert_eq!(p.handle(key(Key::Character('海'))), Changed);
    assert_eq!(p.handle(key(Key::Character(' '))), Changed);
    assert_eq!(p.query(), "海 ");
    assert_eq!(p.count(), 2);
    assert_eq!(p.handle(key(Key::Tab)), Changed);
    assert_eq!(p.selected(), Some(2));
    assert_eq!(p.checked()?, [0, 3]);
    let back = Event::Key {
        key: Key::Tab,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    };
    assert_eq!(p.handle(back), Changed);
    assert_eq!(p.selected(), Some(0));
    assert_eq!(p.checked()?, [0, 2, 3]);

    let toggle = Event::Key {
        key: Key::Character('t'),
        mods: Modifiers {
            ctrl: true,
            ..Default::default()
        },
    };
    assert_eq!(p.handle(toggle), Changed);
    assert_eq!(p.checked()?, [3]);
    p.set_checked(2, true)?;
    assert_eq!(p.handle(toggle), Changed);
    assert_eq!(p.checked()?, [0, 2, 3]);
    let mut out = [99; 4];
    assert_eq!(p.checked_into(&mut out[..2])?, 3);
    assert_eq!(out, [99; 4]);
    assert_eq!(p.checked_into(&mut out)?, 3);
    assert_eq!(out, [0, 2, 3, 99]);
    assert_eq!(p.handle(key(Key::Character('x'))), Changed);
    assert_eq!(p.selected(), None);
    assert_eq!(p.handle(key(Key::Enter)), Confirmed);
    assert_eq!(p.checked()?, [0, 2, 3]);
    p.reset();
    assert_eq!((p.count(), p.selected()), (4, Some(0)));
    assert!(p.query().is_empty() && p.checked()?.is_empty());
    assert_eq!(p.handle(key(Key::Enter)), Confirmed);
    assert_eq!(p.checked()?, [0]);
    Ok(())
}

#[test]
fn checklist_toggles_painted_rows_and_blocks_rejected_pastes() -> Result<()> {
    use MultiPickResult::*;
    let mut p = MultiPicker::new(&["first", "second"])?;
    let mut ui = Tidal::new(36, 8)?;
    let area = Rect::new(3, 1, 30, 5);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert!(ui.snapshot()?.contains("[ ] first"));
    let click = |shift| Event::Mouse {
        button: Button::Left,
        kind: MouseKind::Press,
        x: area.x + 2,
        y: area.y + 1,
        mods: Modifiers {
            shift,
            ..Default::default()
        },
    };
    assert_eq!(p.handle(click(false)), Changed);
    assert!(p.is_checked(0)? && !p.is_checked(1)?);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert!(ui.snapshot()?.contains("[x] first"));
    assert_eq!(p.handle(click(false)), Changed);
    assert!(!p.is_checked(0)?);
    assert_eq!(p.handle(key(Key::Function(2))), Changed);
    assert_eq!(p.selected(), Some(0));
    let extend = Event::Key {
        key: Key::Down,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    };
    assert_eq!(p.handle(extend), Changed);
    assert_eq!(p.checked()?, [0, 1]);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(p.handle(click(true)), Changed);
    assert_eq!(p.checked()?, [0]);
    p.reset();
    p.set_checked(1, true)?;
    p.handle(Event::PasteBegin);
    p.handle(Event::PasteByte(0xff));
    assert_eq!(p.handle(Event::PasteEnd), Rejected);
    assert_eq!(p.handle(key(Key::Enter)), Rejected);
    assert_eq!(p.checked()?, [1]);
    assert_eq!(p.handle(key(Key::Escape)), Cancelled);
    Ok(())
}

#[test]
fn checklist_and_terminal_picker_validate_boundaries() -> Result<()> {
    let mut empty = MultiPicker::new(&[] as &[&str])?;
    assert_eq!(empty.handle(key(Key::Enter)), MultiPickResult::Ignored);
    assert!(empty.checked()?.is_empty());
    assert!(matches!(
        MultiPicker::new(&["a\0b"]),
        Err(Error::InvalidLabels)
    ));
    let labels = vec![""; 131073];
    assert!(matches!(
        MultiPicker::new(&labels),
        Err(Error::InvalidLabels)
    ));
    let mut p = MultiPicker::new(&labels[..131072])?;
    p.set_checked(131071, true)?;
    for i in [131072, usize::MAX] {
        assert_eq!(p.is_checked(i), Err(Error::InvalidLabels));
        assert_eq!(p.set_checked(i, true), Err(Error::InvalidLabels));
    }
    assert_eq!(p.checked()?, [131071]);
    p.set_checked(131071, false)?;
    assert!(!p.is_checked(131071)?);
    assert_eq!(
        tidal_kit::pick_many(&labels[..0]),
        Err(Error::InvalidLabels)
    );
    assert_eq!(
        tidal_kit::pick_many(&labels[..16385]),
        Err(Error::InvalidLabels)
    );
    assert_eq!(
        tidal_kit::pick_many_standalone(&["a\0b"], Default::default()),
        Err(Error::InvalidLabels)
    );
    let term = TerminalOptions {
        inline_rows: 8193,
        ..Default::default()
    };
    assert_eq!(
        tidal_kit::pick_many_with_options(&["x"], term),
        Err(Error::InvalidTerminalOptions)
    );
    Ok(())
}

#[test]
fn validation_and_empty_results_are_deterministic() -> Result<()> {
    assert!(matches!(
        Picker::new(&["bad\0value"]),
        Err(Error::InvalidLabels)
    ));
    assert!(matches!(
        Picker::new(&vec![""; 131073]),
        Err(Error::InvalidLabels)
    ));
    let mut p = Picker::new(&[] as &[&str])?;
    assert_eq!(p.selected(), None);
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Ignored);
    let mut ui = Tidal::new(25, 4)?;
    p.draw(&mut ui, Rect::new(0, 0, 25, 4), false, Theme::default())?;
    assert!(ui.snapshot()?.contains("No matches"));
    assert_eq!(
        tidal_kit::pick_with_options(
            &["x"],
            TerminalOptions {
                inline_rows: 8193,
                ..TerminalOptions::default()
            }
        ),
        Err(Error::InvalidTerminalOptions)
    );
    Ok(())
}

#[test]
fn diverging_bars_group_hits_and_validate_selection() -> Result<()> {
    use tidal_kit::{Bar, BarOptions};
    let mut ui = Tidal::new(10, 10)?;
    let bars = [
        Bar {
            up: 10,
            down: 5,
            muted: false,
        },
        Bar {
            down: 2,
            ..Bar::default()
        },
        Bar {
            up: 1,
            down: 1,
            muted: true,
        },
        Bar::default(),
    ];
    let area = Rect::new(7, 1, 8, 20);
    let opts = BarOptions {
        selected: Some(1),
        logarithmic: true,
        monochrome: true,
    };
    let plot = ui.diverging_bars(area, &bars, opts)?;
    assert_eq!(plot.area, Rect::new(7, 1, 3, 9));
    assert_eq!((plot.count, plot.columns, plot.axis), (4, 3, 5));
    assert_eq!(plot.at(7, 5), Some(0..2));
    assert_eq!(plot.at(8, 1), Some(2..3));
    assert_eq!(plot.at(9, 9), Some(3..4));
    assert_eq!(plot.at(7, 0), None);
    assert_eq!(plot.band(1), Some(Rect::new(7, 1, 1, 9)));
    assert_eq!(plot.band(usize::MAX), None);
    let text = ui.snapshot()?;
    assert!(text.contains("◆x·") && text.contains('▀'));
    assert_eq!(ui.diverging_bars(area, &[], opts), Err(Error::InvalidBars));
    assert_eq!(ui.snapshot()?, text);
    assert_eq!(
        ui.diverging_bars(area, &[], BarOptions::default())?.columns,
        0
    );
    Ok(())
}

#[test]
fn word_keys_edit_fields_pickers_and_multiline_text() -> Result<()> {
    use tidal_kit::{EditResult, Field, FieldResult, TextArea};
    for ctrl in [true, false] {
        let word = |key, shift| Event::Key {
            key,
            mods: Modifiers {
                ctrl,
                alt: !ctrl,
                shift,
            },
        };
        let mut field = Field::new("file_42　東京", 32)?;
        assert_eq!(field.handle(word(Key::Left, false))?, FieldResult::Moved);
        assert_eq!(field.state()?.cursor, "file_42　".len());
        assert_eq!(field.handle(word(Key::Right, true))?, FieldResult::Moved);
        assert_eq!(&field.text()?[field.state()?.selection], "東京");
        assert_eq!(
            field.handle(word(Key::Backspace, false))?,
            FieldResult::Edited
        );
        assert_eq!(field.text()?, "file_42　");
        field.handle(key(Key::Home))?;
        assert_eq!(field.handle(word(Key::Delete, false))?, FieldResult::Edited);
        assert_eq!(field.text()?, "");

        let mut picker = Picker::new(&["東京 大阪", "東京 京都"])?;
        for ch in "東京 大阪".chars() {
            picker.handle(key(Key::Character(ch)));
        }
        assert_eq!(picker.count(), 1);
        assert_eq!(picker.handle(word(Key::Left, true)), PickResult::Changed);
        assert_eq!(picker.handle(word(Key::Delete, false)), PickResult::Changed);
        assert_eq!(picker.query(), "東京 ");
        assert_eq!(picker.count(), 2);
        assert_eq!(picker.handle(word(Key::Enter, false)), PickResult::Ignored);

        let mut area = TextArea::new("file_42.\r\ne\u{301}海", 32)?;
        assert_eq!(area.handle(word(Key::Left, true))?, EditResult::Moved);
        assert_eq!(&area.text()?[area.state()?.selection], "e\u{301}海");
        assert_eq!(area.handle(word(Key::Right, false))?, EditResult::Moved);
        assert_eq!(
            area.handle(word(Key::Backspace, false))?,
            EditResult::Edited
        );
        assert_eq!(area.text()?, "file_42.\r\n");
        assert_eq!(
            area.handle(word(Key::Backspace, false))?,
            EditResult::Edited
        );
        assert_eq!(area.text()?, "");
    }
    Ok(())
}

#[test]
fn fit_text_borrows_whole_clusters_and_reserves_only_on_overflow() -> Result<()> {
    use tidal_kit::{fit_text, fitted_width, measure, TextFit, MAX_TEXT_BYTES};

    for (text, limit, reserve, prefix, cells) in [
        ("", 0, true, "", 0),
        ("A", 0, false, "", 0),
        ("ab", 1, true, "", 0),
        ("abc", 2, false, "ab", 2),
        ("abc", 2, true, "a", 1),
        ("A海", 2, false, "A", 1),
        ("A海", 3, true, "A海", 3),
        ("e\u{301}👩‍💻!", 3, false, "e\u{301}👩‍💻", 3),
        ("A🇯🇵!", 3, true, "A", 1),
        ("A\r\nB", 2, false, "A", 1),
        ("A\0B", 2, false, "A\0", 2),
    ] {
        let fit = fit_text(text, limit, reserve)?;
        assert_eq!(
            fit,
            TextFit {
                prefix,
                cells,
                clipped: prefix != text
            }
        );
        assert_eq!(fit.prefix.as_ptr(), text.as_ptr());
        assert_eq!(measure(fit.prefix)?, fit.cells);
    }

    // The renderer can split a long cluster across multiple glyphs.
    let marks = format!("ab{}", "\u{301}".repeat(12));
    assert_eq!(fitted_width(&marks, 2)?, 2);
    assert_eq!(fit_text(&marks, 2, false)?.prefix, "a");
    assert_eq!(fit_text(&marks, u32::MAX, true)?.prefix, marks);
    let mut long = "x".repeat(MAX_TEXT_BYTES);
    assert_eq!(fit_text(&long, 2, true)?.prefix, "x");
    long.push('x');
    assert_eq!(fit_text(&long, 1, false), Err(Error::TextTooLong));
    Ok(())
}

#[test]
fn styled_labels_fit_whole_glyphs() -> Result<()> {
    use tidal_kit::{fitted_width, Attrs, Style};
    let mut ui = Tidal::new(8, 1)?;
    let style = Style::new(0x123456, 0xffeeee).with(Attrs::BOLD | Attrs::UNDERLINE);
    assert_eq!(fitted_width("A海", 2)?, 1);
    assert_eq!(fitted_width("e\u{301}👩‍💻", 3)?, 3);
    assert_eq!(fitted_width("海", 0)?, 0);
    ui.label_style(Rect::new(1, 0, 3, 1), "海岸", Align::Left, style)?;
    assert_eq!(ui.snapshot()?.trim(), "海…");
    assert_eq!(ui.cell_at(3, 0).unwrap().style, style);
    ui.label_style(ui.area(), "OK", Align::Right, style)?;
    assert_eq!(ui.cell_at(7, 0).unwrap().text(), "K");
    Ok(())
}

#[test]
fn checkbox_reserves_mark_and_leaves_other_rows_intact() -> Result<()> {
    use tidal_kit::{Attrs, ButtonState::*, Mode};
    let mut ui = Tidal::new(10, 2)?;
    ui.set_mode(Mode::Mono)?;
    let theme = Theme::HIGH_CONTRAST_LIGHT;
    ui.label(Rect::new(0, 1, 10, 1), "Next", Align::Left, theme)?;
    ui.checkbox(ui.area(), "通知", true, Pressed, theme)?;
    assert!(ui.snapshot()?.starts_with("[x] 通知"));
    assert!(ui
        .cell_at(1, 0)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::REVERSE | Attrs::UNDERLINE));
    ui.checkbox(ui.area(), "通知", false, Disabled, theme)?;
    assert!(ui.snapshot()?.starts_with("[ ] 通知"));
    let disabled = ui.cell_at(1, 0).unwrap().style;
    assert_eq!(disabled.fg, theme.muted);
    assert_eq!(disabled.attrs, Attrs::ITALIC);
    ui.checkbox(ui.area(), "通知", false, Disabled, Theme::default())?;
    assert_eq!(ui.cell_at(1, 0).unwrap().style.attrs, Attrs::DIM);
    for (w, checked, mark) in [(1, true, "x"), (2, false, "-")] {
        ui.checkbox(Rect::new(0, 0, w, 1), "通知", checked, Normal, theme)?;
        assert_eq!(ui.cell_at(0, 0).unwrap().text(), mark);
    }
    assert!(ui.snapshot()?.contains("Next"));
    Ok(())
}

#[test]
fn confirmation_explains_identical_previews_without_sending_enter() -> Result<()> {
    use tidal_kit::PickConfirmation::*;
    let mut p = Picker::new(&["Release", "Release"])?;
    assert_eq!(p.confirmation(), Current); // Headless use.
    let mut ui = Tidal::new(18, 1)?;
    let area = ui.area();
    p.draw(&mut ui, area, true, Theme::default())?;
    let before = ui.snapshot()?;
    p.handle(key(Key::Down));
    assert_eq!(p.confirmation(), Stale);
    assert!(!p.can_confirm());
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Ignored);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(ui.snapshot()?, before);
    assert_eq!(p.confirmation(), Current);
    assert!(p.can_confirm());
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Chosen(1));

    p.handle(Event::PasteBegin);
    p.handle(Event::PasteByte(b'z'));
    assert_eq!(p.confirmation(), PendingPaste);
    assert!(!p.can_confirm());
    p.handle(Event::PasteEnd);
    assert_eq!(p.confirmation(), NoMatches);
    p.handle(Event::PasteBegin);
    p.handle(Event::PasteByte(0));
    p.handle(Event::PasteEnd);
    assert_eq!(p.confirmation(), Rejected);

    let mut wide = Picker::new(&["海"])?;
    wide.draw(&mut ui, Rect::new(0, 0, 5, 1), true, Theme::default())?;
    assert_eq!(wide.confirmation(), TooSmall);
    ui.resize(1, 3)?;
    wide.draw(&mut ui, Rect::new(0, 0, 1, 3), true, Theme::default())?;
    assert_eq!(wide.confirmation(), Unreadable);
    for reason in [
        Invalid,
        PendingPaste,
        Rejected,
        TooSmall,
        Stale,
        NoMatches,
        Unreadable,
    ] {
        assert!(!reason.can_confirm());
    }
    Ok(())
}

#[test]
fn checklist_confirmation_includes_hidden_checks_without_toggling() -> Result<()> {
    use tidal_kit::{DesignState, DesignSystem, PickConfirmation::*};
    let mut p = MultiPicker::new(&["docs", "build"])?;
    assert_eq!(p.confirmation(), Current);
    assert!(p.can_confirm());
    assert!(p.checked()?.is_empty());
    p.set_checked(0, true)?;
    p.handle(key(Key::Character('z')));
    let mut ui = Tidal::new(24, 4)?;
    let area = ui.area();
    p.draw_styled(
        &mut ui,
        area,
        DesignState::DISABLED,
        &DesignSystem::default(),
    )?;
    assert_eq!(p.selected(), None);
    assert_eq!(p.confirmation(), Checked); // Disabled is paint-only.
    assert!(p.can_confirm());
    p.handle(Event::PasteBegin);
    assert_eq!(p.confirmation(), PendingPaste);
    assert!(!p.can_confirm());
    p.handle(Event::PasteEnd);
    assert_eq!(p.confirmation(), Checked);
    assert_eq!(p.handle(key(Key::Enter)), MultiPickResult::Confirmed);
    assert_eq!(p.checked()?, [0]);
    Ok(())
}

#[test]
fn checklist_review_is_opt_in_and_restores_filtered_search() -> Result<()> {
    use tidal_kit::{DesignState, DesignSystem, PickConfirmation};
    use MultiPickResult::*;
    let mut ui = Tidal::new(40, 6)?;
    let area = ui.area();
    let mut p = MultiPicker::new(&["docs", "build", "docs"])?;
    let review = key(Key::Function(3));
    let enter = key(Key::Enter);
    p.set_checked(2, true)?;
    p.set_checked(0, true)?;
    assert_eq!(p.handle(key(Key::Character('b'))), Changed);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(p.handle(review), Ignored);
    assert!(!p.reviewing());
    p.set_review_enabled(true)?;
    assert_eq!(p.handle(review), Changed);
    assert!(p.reviewing());
    assert_eq!(p.confirmation(), PickConfirmation::Stale);
    assert_eq!(p.handle(enter), Ignored);
    p.draw_styled(
        &mut ui,
        area,
        DesignState::FOCUSED,
        &DesignSystem::default(),
    )?;
    assert!(ui.snapshot()?.contains("Review"));
    assert_eq!((p.count(), p.selected()), (2, Some(0)));
    assert_eq!(p.handle(key(Key::Function(2))), Changed);
    assert_eq!(p.checked()?, [2]);
    assert_eq!(p.selected(), Some(0));
    assert_eq!(p.handle(key(Key::Escape)), Changed);
    assert!(!p.reviewing());
    assert_eq!(p.query(), "b");
    assert_eq!((p.count(), p.selected()), (1, Some(1)));
    assert_eq!(p.handle(enter), Ignored);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(p.handle(enter), Confirmed);
    assert_eq!(p.checked()?, [2]);
    Ok(())
}

#[test]
fn empty_review_never_confirms_the_highlighted_row() -> Result<()> {
    use MultiPickResult::*;
    let mut ui = Tidal::new(24, 6)?;
    let mut p = MultiPicker::new(&["docs"])?;
    let area = ui.area();
    let review = key(Key::Function(3));
    p.set_review_enabled(true)?;
    assert_eq!(p.handle(review), Ignored);
    p.set_checked(0, true)?;
    assert_eq!(p.handle(review), Changed);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(p.handle(key(Key::Function(2))), Changed);
    p.draw(&mut ui, area, true, Theme::default())?;
    assert!(!p.can_confirm());
    assert_eq!(p.handle(key(Key::Enter)), Ignored);
    assert!(p.checked()?.is_empty());
    p.set_checked(0, false)?;
    assert!(p.reviewing());
    p.set_checked(0, true)?;
    assert!(!p.reviewing());
    p.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(p.handle(review), Changed);
    p.set_review_enabled(false)?;
    assert!(!p.reviewing());
    assert_eq!(p.handle(key(Key::Enter)), Ignored);
    assert_eq!(p.checked()?, [0]);
    Ok(())
}
