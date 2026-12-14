//! Shared widget colors and interaction styles for custom controls.
use crate::{check_abi, ffi, Error, Result, Style, Theme};
use std::ops::{BitOr, BitOrAssign};

/// Starting palettes for [Theme::preset].
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum ThemePreset {
    #[default]
    Default,
    Dusk,
    HighContrastDark,
    HighContrastLight,
    Paper,
    Harbor,
}

/// Semantic role of a cell in a control.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DesignRole {
    Text,
    Muted,
    Accent,
    Border,
    Surface,
    Control,
    Keycap,
    Selection,
    Progress,
}

/// Combine flags with `|`. The default is idle.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct DesignState(u32);

impl DesignState {
    pub const HOVERED: Self = Self(1);
    pub const SELECTED: Self = Self(2);
    pub const FOCUSED: Self = Self(4);
    pub const PRESSED: Self = Self(8);
    pub const DISABLED: Self = Self(16);
}

impl BitOr for DesignState {
    type Output = Self;
    fn bitor(self, rhs: Self) -> Self {
        Self(self.0 | rhs.0)
    }
}

impl BitOrAssign for DesignState {
    fn bitor_assign(&mut self, rhs: Self) {
        self.0 |= rhs.0;
    }
}

impl Theme {
    /// Load an editable palette once and reuse it for drawing.
    pub fn preset(preset: ThemePreset) -> Result<Self> {
        check_abi()?;
        let mut theme = Self::default();
        // SAFETY: the exclusive C-layout output lives through the call.
        if unsafe { ffi::tidal_theme_preset(preset as u32, &mut theme) } == 1 {
            Ok(theme)
        } else {
            Err(Error::InvalidTheme)
        }
    }

    /// Resolve colors and monochrome attributes. Disabled takes precedence
    /// over pressed, then focused. Colors must fit in 24 bits.
    pub fn style(self, role: DesignRole, state: DesignState) -> Result<Style> {
        check_abi()?;
        let mut style = Style::default();
        // SAFETY: the two C-layout values are disjoint and no pointer is retained.
        if unsafe { ffi::tidal_design_style(&self, role as u32, state.0, &mut style) } == 1 {
            Ok(style)
        } else {
            Err(Error::InvalidTheme)
        }
    }
}
