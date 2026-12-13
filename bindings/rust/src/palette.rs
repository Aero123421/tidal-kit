//! Command search with host-owned dispatch.
use super::{check_abi, ffi, widgets::drawn, Error, Event, Rect, Result, Theme, Tidal};
use std::{ffi::c_void, marker::PhantomData, ptr::NonNull, rc::Rc};

/// One registry entry. All text is copied by [CommandPalette::new].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Command<'a> {
    /// Nonempty display text. Titles need not be unique.
    pub title: &'a str,
    /// Additional nonempty search terms.
    pub aliases: &'a [&'a str],
    /// Display hint only. Bind shortcuts in your app.
    pub shortcut: &'a str,
    /// A nonempty reason keeps the command visible but prevents activation.
    pub disabled: Option<&'a str>,
}

impl<'a> Command<'a> {
    /// An enabled command with no aliases or shortcut.
    pub const fn new(title: &'a str) -> Self {
        Self {
            title,
            aliases: &[],
            shortcut: "",
            disabled: None,
        }
    }

    fn fields(&self) -> impl Iterator<Item = &'a str> + '_ {
        [self.title, self.shortcut, self.disabled.unwrap_or("")]
            .into_iter()
            .chain(self.aliases.iter().copied())
    }
}

/// Result of routing input to a [CommandPalette].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CommandResult {
    Ignored,
    Changed,
    Cancelled,
    /// An invalid edit or event cannot confirm the previous selection.
    Rejected,
    /// Enter on an unavailable command. The index is for feedback only.
    Disabled(usize),
    /// The only dispatch request. Index in the original, unfiltered registry.
    Chosen(usize),
}

/// A searchable command registry that never executes actions itself.
///
/// ```
/// use tidal_kit::{Command, CommandPalette, CommandResult, Event, Key};
/// let commands = [
///     Command::new("Close"),
///     Command { aliases: &["reload"], shortcut: "F5", ..Command::new("Refresh") },
/// ];
/// let mut menu = CommandPalette::new(&commands)?;
/// let key = |key| Event::Key { key, mods: Default::default() };
/// for c in "reload".chars() {
///     menu.handle(key(Key::Character(c)));
/// }
/// assert_eq!(menu.handle(key(Key::Enter)), CommandResult::Chosen(1));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct CommandPalette {
    handle: NonNull<c_void>,
    _owner: PhantomData<Rc<()>>,
}

impl Drop for CommandPalette {
    fn drop(&mut self) {
        // SAFETY: this palette exclusively owns the live native handle.
        unsafe { ffi::tidal_palette_destroy(self.handle.as_ptr()) }
    }
}

impl CommandPalette {
    /// Copy up to 8,192 commands, 65,536 aliases and 1 MiB including separators.
    /// Fields cannot contain control characters. An empty registry is valid.
    pub fn new(commands: &[Command<'_>]) -> Result<Self> {
        check_abi()?;
        let records = pack(commands)?;
        // SAFETY: the bounded registry is copied before the function returns.
        let handle = NonNull::new(unsafe {
            ffi::tidal_palette_create(records.as_ptr(), records.len() as u32)
        })
        .ok_or(Error::Allocation)?;
        Ok(Self {
            handle,
            _owner: PhantomData,
        })
    }

    /// Forward the full paste sequence and mouse events in terminal coordinates.
    /// Only [CommandResult::Chosen] asks the host to execute a command.
    pub fn handle(&mut self, event: Event) -> CommandResult {
        use CommandResult::*;
        let Some(words) = event.words() else {
            return Ignored;
        };
        let raw = words.map(u32::to_le);
        // SAFETY: exclusive handle and six aligned words valid for the call.
        match unsafe { ffi::tidal_palette_event(self.handle.as_ptr(), raw.as_ptr()) } {
            0 => Ignored,
            1 => Changed,
            2 => Cancelled,
            4 => self.selected().map_or(Rejected, Chosen),
            5 => self.selected().map_or(Rejected, Disabled),
            _ => Rejected,
        }
    }

    /// Paint the active palette and record the hit area for mouse selection.
    pub fn draw(&mut self, ui: &mut Tidal, area: Rect, theme: Theme) -> Result<()> {
        // SAFETY: live, distinct handles and borrowed geometry, retained only by value.
        drawn(unsafe {
            ffi::tidal_palette_draw(self.handle.as_ptr(), ui.ctx.as_ptr(), &area, &theme)
        })
    }

    /// Zero-based preview index in the original registry, including disabled entries.
    pub fn selected(&self) -> Option<usize> {
        // SAFETY: read-only query on a live handle.
        unsafe { ffi::tidal_palette_selected(self.handle.as_ptr()) }
            .checked_sub(1)
            .map(|i| i as usize)
    }

    /// Number of matches, including disabled commands.
    pub fn count(&self) -> usize {
        // SAFETY: read-only query on a live handle.
        unsafe { ffi::tidal_palette_count(self.handle.as_ptr()) as usize }
    }

    /// Committed search text, excluding any paste in progress.
    pub fn query(&self) -> String {
        let mut bytes = [0u8; 1024];
        // SAFETY: the native query fits this buffer. No pointers are retained.
        let len = unsafe {
            ffi::tidal_palette_query(self.handle.as_ptr(), bytes.as_mut_ptr(), bytes.len() as u32)
        };
        String::from_utf8_lossy(&bytes[..len as usize]).into_owned()
    }

    /// Clear the query, discard pending paste and return to the first entry.
    pub fn reset(&mut self) {
        // SAFETY: unique access to a live palette.
        unsafe { ffi::tidal_palette_reset(self.handle.as_ptr()) }
    }
}

// Validate lengths before allocating. Each field and record has one NUL terminator.
fn pack(commands: &[Command<'_>]) -> Result<Vec<u8>> {
    if commands.len() > 8192 {
        return Err(Error::InvalidCommands);
    }
    let mut len = commands.len();
    let mut aliases = 0;
    for command in commands {
        if command.title.is_empty()
            || command.disabled == Some("")
            || command.aliases.len() > 65536 - aliases
            || command.aliases.iter().any(|alias| alias.is_empty())
        {
            return Err(Error::InvalidCommands);
        }
        aliases += command.aliases.len();
        for field in command.fields() {
            if field.len() >= (1 << 20) - len || field.chars().any(char::is_control) {
                return Err(Error::InvalidCommands);
            }
            len += field.len() + 1;
        }
    }
    let mut records = Vec::new();
    records
        .try_reserve_exact(len)
        .map_err(|_| Error::Allocation)?;
    for command in commands {
        for field in command.fields() {
            records.extend_from_slice(field.as_bytes());
            records.push(0);
        }
        records.push(0);
    }
    Ok(records)
}
