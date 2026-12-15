//! Bounded, single-line input.
use super::{
    check_abi, ffi, size,
    widgets::{copy_editor_text, drawn},
    DesignState, DesignSystem, Error, Event, Rect, Result, Theme, Tidal,
};
use std::{ffi::c_void, ops::Range, ptr::NonNull};

/// Outcome of routing one event to a [Field].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FieldResult {
    /// No visible change. Paste bytes stay pending until [Event::PasteEnd].
    Ignored,
    /// Cursor or selection input. The text did not change.
    Moved,
    /// Read the committed text now to update dependent results.
    Edited,
    /// Show a warning. The value is unchanged and Enter cannot submit it.
    Rejected,
    /// Enter on an accepted value. Only this outcome requests submission.
    Submitted,
    /// Escape. The field keeps its value and clears rejection.
    Cancelled,
}

impl FieldResult {
    fn decode(result: u32) -> Result<Self> {
        match result {
            0 => Ok(Self::Ignored),
            1 => Ok(Self::Moved),
            2 => Ok(Self::Edited),
            3 => Ok(Self::Rejected),
            4 => Ok(Self::Submitted),
            5 => Ok(Self::Cancelled),
            _ => Err(Error::Field),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FieldState {
    /// UTF-8 byte offset of the caret. For screen cells see [Tidal::text_cursor].
    pub cursor: usize,
    /// Half-open byte range in the value. Empty at the caret without a selection.
    pub selection: Range<usize>,
    /// A rejected edit blocks submission until a successful edit, set or Escape.
    pub rejected: bool,
}

/// A single-line editor with UTF-8 selection, mouse dragging and atomic paste.
/// Keep one per input, send it events and draw it on each frame. Use
/// [crate::TextArea] for multiple lines.
///
/// ```
/// use tidal_kit::{Event, Field, FieldResult, Key};
/// let mut field = Field::new("海", 64)?;
/// let enter = Event::Key { key: Key::Enter, mods: Default::default() };
/// assert_eq!(field.insert("bad\ninput")?, FieldResult::Rejected);
/// assert_eq!(field.handle(enter)?, FieldResult::Rejected);
/// assert_eq!(field.insert("辺")?, FieldResult::Edited);
/// assert_eq!(field.handle(enter)?, FieldResult::Submitted);
/// assert_eq!(field.text()?, "海辺");
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct Field {
    handle: NonNull<c_void>,
}

impl Drop for Field {
    fn drop(&mut self) {
        // SAFETY: the field exclusively owns this native allocation.
        unsafe { ffi::tidal_field_destroy(self.handle.as_ptr()) }
    }
}

impl Field {
    pub const MAX_BYTES: usize = 65_536;

    /// Start with the caret at the end. Capacity is 1..=65,536 UTF-8 bytes.
    /// Tabs, line breaks, terminal controls and directional overrides are rejected.
    pub fn new(text: &str, max_bytes: usize) -> Result<Self> {
        check_abi()?;
        if !(1..=Self::MAX_BYTES).contains(&max_bytes) || text.len() > max_bytes {
            return Err(Error::Field);
        }
        // SAFETY: the bounded text is copied during the call. A non-null
        // pointer transfers ownership to the returned field.
        let handle = NonNull::new(unsafe {
            ffi::tidal_field_create(text.as_ptr(), text.len() as u32, max_bytes as u32)
        })
        .ok_or(Error::Field)?;
        Ok(Self { handle })
    }

    // Forward oversize edits for the native rejection latch, even when
    // the original length does not fit u32. One byte over the limit suffices.
    fn input_len(length: usize) -> u32 {
        length.min(Self::MAX_BYTES + 1) as u32
    }

    /// Replace the value and move to the end. Failure keeps the previous
    /// text and selection, and marks the field rejected.
    pub fn set(&mut self, text: &str) -> Result<()> {
        // SAFETY: exclusive handle. The input length is bounded by the slice.
        let ok = unsafe {
            ffi::tidal_field_set(
                self.handle.as_ptr(),
                text.as_ptr(),
                Self::input_len(text.len()),
            )
        };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::Field)
        }
    }

    /// Insert a whole string or clipboard byte slice, replacing any selection.
    /// Empty input is ignored. Invalid or oversized input returns
    /// [FieldResult::Rejected] without inserting a partial value.
    pub fn insert(&mut self, text: impl AsRef<[u8]>) -> Result<FieldResult> {
        let bytes = text.as_ref();
        // SAFETY: the field exclusively owns its storage. The native routine
        // reads at most the borrowed slice length and retains no pointer.
        FieldResult::decode(unsafe {
            ffi::tidal_field_insert(
                self.handle.as_ptr(),
                bytes.as_ptr(),
                Self::input_len(bytes.len()),
            )
        })
    }

    /// Select a half-open UTF-8 byte range in either direction. The second
    /// offset is the caret. Ranges expand to whole [graphemes](crate::graphemes) and equal
    /// offsets snap left. Offsets past the end or inside a scalar return
    /// [Error::Field] without changes. Success ends a drag, rejects any
    /// pending paste and leaves earlier rejections in effect.
    pub fn select_bytes(&mut self, anchor: usize, cursor: usize) -> Result<()> {
        let anchor = u32::try_from(anchor).map_err(|_| Error::Field)?;
        let cursor = u32::try_from(cursor).map_err(|_| Error::Field)?;
        // SAFETY: exclusive field and checked offsets validated against the native text.
        match unsafe { ffi::tidal_field_select(self.handle.as_ptr(), anchor, cursor) } {
            1 => Ok(()),
            _ => Err(Error::Field),
        }
    }

    /// Copy just the selection in text order. Empty if nothing is selected.
    pub fn selected_text(&self) -> Result<String> {
        copy_editor_text(Self::MAX_BYTES, Error::Field, |buf| {
            // SAFETY: live field and at most 64 KiB of writable storage, never retained.
            unsafe {
                ffi::tidal_field_selected(self.handle.as_ptr(), buf.as_mut_ptr(), buf.len() as u32)
            }
        })
    }

    fn read(&self, buffer: &mut [u8]) -> u32 {
        let capacity = buffer.len().min(Self::MAX_BYTES) as u32;
        // SAFETY: the native reader writes at most capacity bytes and
        // returns the required length even if the output is too small.
        unsafe { ffi::tidal_field_text(self.handle.as_ptr(), buffer.as_mut_ptr(), capacity) }
    }

    /// Check whether Enter could submit this value, without copying it.
    /// Pending paste and unresolved rejection both block submission.
    pub fn can_submit(&self) -> bool {
        // SAFETY: this query only reads the live field.
        unsafe { ffi::tidal_field_can_submit(self.handle.as_ptr()) == 1 }
    }

    /// Edit token local to this live field. Successful edits and assignments
    /// advance it, even when returning to an earlier value. Movement, selection
    /// and rejected edits leave it unchanged.
    ///
    /// Keep the field on the UI thread. Send a worker the token and owned
    /// value. Before using its reply, also check [Self::can_submit] because
    /// a pending paste or rejection can block submission at the same revision.
    ///
    /// ```
    /// use tidal_kit::Field;
    /// fn validate(token: u64, value: String) -> (u64, bool) {
    ///     (token, value.ends_with(".csv"))
    /// }
    /// let mut file = Field::new("a.csv", 64)?;
    /// if let Some(value) = file.submission()? {
    ///     let token = file.revision();
    ///     file.set("a.txt")?; // User edits while validation is running.
    ///     let (checked, valid) = validate(token, value); // Delayed reply.
    ///     let status = (file.revision() == checked && file.can_submit()).then_some(valid);
    ///     assert_eq!(status, None);
    /// }
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn revision(&self) -> u64 {
        // SAFETY: the native query only reads this live field.
        unsafe { ffi::tidal_field_revision(self.handle.as_ptr()) }
    }

    /// Read the accepted value for an external action such as Save.
    /// An accepted empty value is `Some(String::new())`. Returns `None` if
    /// submission is blocked. This never sends a key or changes the editor.
    ///
    /// ```
    /// use tidal_kit::{Event, Field};
    /// let mut name = Field::new("draft", 40)?;
    /// name.handle(Event::PasteBegin)?;
    /// assert_eq!(name.submission()?, None);
    /// name.cancel_paste();
    /// assert_eq!(name.submission()?, None);
    /// name.set("report")?;
    /// assert_eq!(name.submission()?.as_deref(), Some("report"));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn submission(&self) -> Result<Option<String>> {
        self.can_submit().then(|| self.text()).transpose()
    }

    /// Reject an unfinished paste if this field stops receiving events.
    /// A rejected paste blocks submission until an edit, set or Escape.
    /// Does nothing when no paste is pending.
    pub fn cancel_paste(&mut self) {
        // SAFETY: exclusive access to a live field.
        unsafe { ffi::tidal_field_cancel_paste(self.handle.as_ptr()) }
    }

    /// Copy the committed value, excluding any paste in progress.
    /// For actions that submit this field use [Self::submission].
    pub fn text(&self) -> Result<String> {
        copy_editor_text(Self::MAX_BYTES, Error::Field, |buf| self.read(buf))
    }

    /// Copy the value into reusable storage and borrow the filled prefix.
    /// A short buffer is untouched and returns [Error::Field].
    pub fn text_into<'a>(&self, buffer: &'a mut [u8]) -> Result<&'a str> {
        let n = self.read(buffer) as usize;
        if n > Self::MAX_BYTES {
            return Err(Error::Field);
        }
        let bytes = buffer.get(..n).ok_or(Error::Field)?;
        std::str::from_utf8(bytes).map_err(|_| Error::Field)
    }

    /// Inspect byte offsets and rejection without copying the value.
    pub fn state(&self) -> Result<FieldState> {
        let mut out = [0; 4];
        // SAFETY: a read-only query into four writable host-endian words.
        if unsafe { ffi::tidal_field_state(self.handle.as_ptr(), &mut out) } != 1 {
            return Err(Error::Field);
        }
        let [cursor, start, end, rejected] = out;
        Ok(FieldState {
            cursor: cursor as usize,
            selection: start as usize..end as usize,
            rejected: rejected != 0,
        })
    }

    /// Forward keys, the whole bracketed paste, focus events and absolute
    /// mouse input. For drag selection with a [crate::FocusRouter], register
    /// the field's region with [crate::FocusRegion::capture].
    pub fn handle(&mut self, event: Event) -> Result<FieldResult> {
        let Some(words) = event.words() else {
            return Ok(FieldResult::Ignored);
        };
        let words = words.map(u32::to_le);
        // SAFETY: a live exclusive handle and six aligned input words.
        FieldResult::decode(unsafe { ffi::tidal_field_event(self.handle.as_ptr(), &words) })
    }

    /// Paint the first row and record its hit area. The placeholder appears
    /// when empty. Check [FieldState::rejected] to show a separate warning.
    pub fn draw(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        placeholder: &str,
        focused: bool,
        theme: Theme,
    ) -> Result<()> {
        let len = size(placeholder)?;
        // SAFETY: both handles are live and exclusive. The native function
        // borrows the placeholder and repr(C) values only for this call.
        drawn(unsafe {
            ffi::tidal_field_draw(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                &area,
                placeholder.as_ptr(),
                len,
                focused.into(),
                &theme,
            )
        })
    }

    /// Paint the first row with a design system and update its hit area.
    /// Use the default state, [DesignState::FOCUSED] or [DesignState::DISABLED].
    /// Disabled wins over focus. The host must stop routing events to disabled fields.
    pub fn draw_styled(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        placeholder: &str,
        state: DesignState,
        system: &DesignSystem<'_>,
    ) -> Result<()> {
        let len = size(placeholder)?;
        system.with_system(|raw| {
            // SAFETY: both handles are exclusive. The placeholder, system and
            // style patches stay live for this synchronous call.
            drawn(unsafe {
                ffi::tidal_field_draw_styled(
                    self.handle.as_ptr(),
                    ui.ctx.as_ptr(),
                    &area,
                    placeholder.as_ptr(),
                    len,
                    raw,
                    state.bits(),
                )
            })
        })
    }
}
