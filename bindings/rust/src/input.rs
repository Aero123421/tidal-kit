//! Decoder for terminal input, independent of terminal mode and I/O.
use super::{check_abi, ffi, Error, Result};
use std::mem::MaybeUninit;

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Modifiers {
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Character(char),
    Enter,
    Tab,
    Escape,
    Backspace,
    Up,
    Down,
    Left,
    Right,
    Home,
    End,
    PageUp,
    PageDown,
    Insert,
    Delete,
    Function(u8),
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum Button {
    Left,
    Middle,
    Right,
    None,
    WheelUp,
    WheelDown,
    WheelLeft,
    WheelRight,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum MouseKind {
    Press,
    Release,
    Move,
}

/// An absolute, zero-based pixel and the measured size of one terminal cell.
/// Native reports use 16-bit values, positive cell dimensions and coordinates
/// within the cell named by the corresponding [Event::Mouse].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MousePixels {
    pub x: u32,
    pub y: u32,
    pub cell_width: u32,
    pub cell_height: u32,
}

impl MousePixels {
    pub(super) fn matches(self, x: u32, y: u32) -> bool {
        (self.x | self.y | self.cell_width | self.cell_height) <= u16::MAX as u32
            && self.cell_width != 0
            && self.cell_height != 0
            && self.x / self.cell_width == x
            && self.y / self.cell_height == y
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    Key {
        key: Key,
        mods: Modifiers,
    },
    Mouse {
        button: Button,
        kind: MouseKind,
        x: u32,
        y: u32,
        mods: Modifiers,
    },
    Focus(bool),
    PasteBegin,
    /// Raw, untrusted paste content. Do not interpret as a keyboard shortcut.
    PasteByte(u8),
    PasteEnd,
    Unknown([u32; 6]),
}

impl Key {
    /// Native scalar key code and optional character for events and navigation.
    pub(crate) fn encode(self) -> Option<(u32, u32)> {
        Some(match self {
            Key::Character(c) => (0, c as u32),
            Key::Enter => (1, 0),
            Key::Tab => (2, 0),
            Key::Escape => (3, 0),
            Key::Backspace => (4, 0),
            Key::Up => (5, 0),
            Key::Down => (6, 0),
            Key::Left => (7, 0),
            Key::Right => (8, 0),
            Key::Home => (9, 0),
            Key::End => (10, 0),
            Key::PageUp => (11, 0),
            Key::PageDown => (12, 0),
            Key::Insert => (13, 0),
            Key::Delete => (14, 0),
            Key::Function(i @ 1..=12) => (14 + u32::from(i), 0),
            Key::Function(_) => return None,
        })
    }
}

impl Event {
    /// Fractional cell coordinates at the center of the reported pixel.
    /// Pass the pixels from this event's [crate::App::mouse_event] callback.
    /// Absent, invalid or mismatched reports fall back to the cell center.
    /// Returns `None` for other events.
    /// A release outside the window can lie beyond the grid.
    pub fn mouse_position(self, pixels: Option<MousePixels>) -> Option<(f64, f64)> {
        let Self::Mouse { x, y, .. } = self else {
            return None;
        };
        if let Some(p) = pixels.filter(|p| p.matches(x, y)) {
            return Some((
                (f64::from(p.x) + 0.5) / f64::from(p.cell_width),
                (f64::from(p.y) + 0.5) / f64::from(p.cell_height),
            ));
        }
        Some((f64::from(x) + 0.5, f64::from(y) + 0.5))
    }

    /// Encode only actual events. Unknown and invalid keys never become shortcuts.
    pub(crate) fn words(self) -> Option<[u32; 6]> {
        let bits = |m: Modifiers| (m.ctrl as u32) | ((m.alt as u32) << 1) | ((m.shift as u32) << 2);
        Some(match self {
            Self::Key { key, mods } => {
                let (code, cp) = key.encode()?;
                [1, code, cp, bits(mods), 0, 0]
            }
            Self::Mouse {
                button,
                kind,
                x,
                y,
                mods,
            } => [2, button as u32, kind as u32, bits(mods), x, y],
            Self::Focus(v) => [3, 0, v.into(), 0, 0, 0],
            Self::PasteBegin => [4, 0, 0, 0, 0, 0],
            Self::PasteByte(byte) => [5, 0, byte.into(), 0, 0, 0],
            Self::PasteEnd => [6, 0, 0, 0, 0, 0],
            Self::Unknown(_) => return None,
        })
    }

    pub(crate) fn decode(words: [u32; 6]) -> Self {
        let [tag, code, cp, m, x, y] = words;
        let mods = Modifiers {
            ctrl: m & 1 != 0,
            alt: m & 2 != 0,
            shift: m & 4 != 0,
        };
        match tag {
            1 => {
                let key = match code {
                    0 => Key::Character(char::from_u32(cp).unwrap_or(char::REPLACEMENT_CHARACTER)),
                    1 => Key::Enter,
                    2 => Key::Tab,
                    3 => Key::Escape,
                    4 => Key::Backspace,
                    5 => Key::Up,
                    6 => Key::Down,
                    7 => Key::Left,
                    8 => Key::Right,
                    9 => Key::Home,
                    10 => Key::End,
                    11 => Key::PageUp,
                    12 => Key::PageDown,
                    13 => Key::Insert,
                    14 => Key::Delete,
                    15..=26 => Key::Function((code - 14) as u8),
                    _ => return Self::Unknown(words),
                };
                Self::Key { key, mods }
            }
            2 => {
                let buttons = [
                    Button::Left,
                    Button::Middle,
                    Button::Right,
                    Button::None,
                    Button::WheelUp,
                    Button::WheelDown,
                    Button::WheelLeft,
                    Button::WheelRight,
                ];
                let kinds = [MouseKind::Press, MouseKind::Release, MouseKind::Move];
                if let (Some(&button), Some(&kind)) =
                    (buttons.get(code as usize), kinds.get(cp as usize))
                {
                    Self::Mouse {
                        button,
                        kind,
                        x,
                        y,
                        mods,
                    }
                } else {
                    Self::Unknown(words)
                }
            }
            3 => Self::Focus(cp != 0),
            4 => Self::PasteBegin,
            5 if cp <= 255 => Self::PasteByte(cp as u8),
            6 => Self::PasteEnd,
            _ => Self::Unknown(words),
        }
    }
}

/// Mutable state for a single byte stream. The caller sets a timeout to
/// distinguish a lone Escape from a sequence. No allocation after new().
pub struct Parser {
    // Native parser padding may contain uninitialized bytes. Rust never
    // inspects this opaque storage as a scalar or an event.
    storage: Vec<MaybeUninit<u8>>,
}
impl Parser {
    pub fn new() -> Result<Self> {
        check_abi()?;
        // SAFETY: the native library supplies the required byte length.
        let n = unsafe { ffi::tidal_parser_size() } as usize;
        if n == 0 {
            return Err(Error::Parser);
        }
        let mut storage = Vec::new();
        storage
            .try_reserve_exact(n)
            .map_err(|_| Error::Allocation)?;
        storage.resize_with(n, MaybeUninit::uninit);
        let mut p = Self { storage };
        p.reset()?;
        Ok(p)
    }
    /// Discard a partial sequence when closing or replacing the stream.
    pub fn reset(&mut self) -> Result<()> {
        // SAFETY: storage has the correct length and the ABI accepts byte alignment.
        let ok = unsafe { ffi::tidal_parser_reset(self.storage.as_mut_ptr().cast()) };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::Parser)
        }
    }
    // Ignore pointer reports before the parser associates a trailing Enter
    // with a stale click. Older ABI 1 libraries ignore this action.
    pub(super) fn set_inline_input(&mut self) {
        const TIDAL_INLINE_INPUT: u32 = 259;
        let _ = self.step(TIDAL_INLINE_INPUT);
    }
    pub(super) fn begin_read(&mut self, ui: &super::Tidal) {
        // SAFETY: both handles are live. The parser copies the input generations
        // without retaining the surface across application callbacks.
        let ok = unsafe {
            ffi::tidal_parser_begin_read(self.storage.as_mut_ptr().cast(), ui.ctx.as_ptr())
        };
        debug_assert_eq!(ok, 1);
    }
    pub(super) fn end_read(&mut self, ui: &super::Tidal) {
        // SAFETY: the same live parser and surface finish the read after dispatch.
        let ok = unsafe {
            ffi::tidal_parser_end_read(self.storage.as_mut_ptr().cast(), ui.ctx.as_ptr())
        };
        debug_assert_eq!(ok, 1);
    }
    /// After a resize or target change, ignore an incomplete mouse press or
    /// move and the drag and release belonging to a discarded press. An
    /// earlier valid press still gets its release. Keys, text and bracketed
    /// paste continue normally. Older ABI 1 libraries ignore this call.
    pub fn retire_pointer(&mut self) {
        const TIDAL_RETIRE_POINTER: u32 = 258;
        let _ = self.step(TIDAL_RETIRE_POINTER);
    }
    pub(super) fn retire_focus(&mut self) {
        const TIDAL_RETIRE_FOCUS: u32 = 260;
        let _ = self.step(TIDAL_RETIRE_FOCUS);
    }
    fn step(&mut self, action: u32) -> Option<Event> {
        let mut out = [0u32; 6];
        // SAFETY: storage is initialized by reset and never edited by Rust.
        // out is an aligned, disjoint, writable array of six u32 words.
        let ok = unsafe {
            ffi::tidal_parser_step(self.storage.as_mut_ptr().cast(), action, out.as_mut_ptr())
        };
        (ok == 1).then(|| Event::decode(out.map(u32::from_le)))
    }
    fn drain(&mut self, emit: &mut impl FnMut(Event)) {
        while let Some(e) = self.step(256) {
            emit(e);
        }
    }
    /// Feed any chunk size, including partial UTF-8 sequences.
    pub fn feed(&mut self, bytes: &[u8], mut emit: impl FnMut(Event)) {
        self.drain(&mut emit);
        for &b in bytes {
            if let Some(e) = self.step(u32::from(b)) {
                emit(e);
            }
            self.drain(&mut emit);
        }
    }
    /// Resolve incomplete input after an idle interval, typically 35 ms.
    pub fn timeout(&mut self, mut emit: impl FnMut(Event)) {
        self.drain(&mut emit);
        if let Some(e) = self.step(257) {
            emit(e);
        }
        self.drain(&mut emit);
    }
}
