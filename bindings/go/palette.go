//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

import (
	"errors"
	"math"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"
	"unsafe"
)

// PaletteCommand describes a searchable command. Shortcut is a display hint.
// A nonempty DisabledReason keeps the command searchable but prevents dispatch.
type PaletteCommand struct {
	Title          string
	Aliases        []string
	Shortcut       string
	DisabledReason string
}

// CommandKind describes how the palette reacted to one event.
type CommandKind uint32

const (
	CommandIgnored   CommandKind = C.TIDAL_COMMAND_IGNORED
	CommandChanged   CommandKind = C.TIDAL_COMMAND_CHANGED
	CommandCancelled CommandKind = C.TIDAL_COMMAND_CANCELLED
	CommandRejected  CommandKind = C.TIDAL_COMMAND_REJECTED
	CommandChosen    CommandKind = C.TIDAL_COMMAND_CHOSEN
	CommandDisabled  CommandKind = C.TIDAL_COMMAND_DISABLED
)

// CommandResult.Index is the original zero-based registry index for
// CommandChosen and CommandDisabled only. Dispatch only on CommandChosen.
type CommandResult struct {
	Kind  CommandKind
	Index int
}

// ErrPaletteClosed reports use of a closed or uninitialized CommandPalette.
var ErrPaletteClosed = errors.New("tidal: closed command palette")

// CommandPalette owns a native copy of a command registry. Copies share one
// lock and lifetime. Call Close after use and coordinate frames on one goroutine.
type CommandPalette struct{ state *paletteState }

type paletteState struct {
	mu   sync.Mutex
	ptr  *C.tidal_palette
	size int
}

// Pack the native registry only after validating all fields and bounds.
func encodeCommands(commands []PaletteCommand) ([]byte, error) {
	if len(commands) > 8192 {
		return nil, ErrRange
	}
	size, aliases := len(commands), 0 // One extra NUL per record.
	add := func(field string) bool {
		if len(field) >= MaxText-size || !utf8.ValidString(field) || strings.IndexFunc(field, unicode.IsControl) >= 0 {
			return false
		}
		size += len(field) + 1
		return true
	}
	for _, cmd := range commands {
		if len(cmd.Aliases) > 65536-aliases || cmd.Title == "" || !add(cmd.Title) || !add(cmd.Shortcut) || !add(cmd.DisabledReason) {
			return nil, ErrRange
		}
		aliases += len(cmd.Aliases)
		for _, alias := range cmd.Aliases {
			if alias == "" || !add(alias) {
				return nil, ErrRange
			}
		}
	}
	buf := make([]byte, size)
	at := 0
	for _, cmd := range commands {
		at += copy(buf[at:], cmd.Title) + 1
		at += copy(buf[at:], cmd.Shortcut) + 1
		at += copy(buf[at:], cmd.DisabledReason) + 1
		for _, alias := range cmd.Aliases {
			at += copy(buf[at:], alias) + 1
		}
		at++
	}
	return buf, nil
}

// NewCommandPalette copies up to 8192 commands and 65536 aliases in total.
// The encoded limit is 1 MiB including separators. Titles and aliases must
// be nonempty. All fields must be UTF-8 without C0, DEL or C1 controls.
func NewCommandPalette(commands []PaletteCommand) (*CommandPalette, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	buf, err := encodeCommands(commands)
	if err != nil {
		return nil, err
	}
	ptr := C.tidal_palette_create((*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(buf))), C.uint32_t(len(buf)))
	if ptr == nil {
		return nil, ErrMemory
	}
	return &CommandPalette{state: &paletteState{ptr: ptr, size: len(commands)}}, nil
}

func (p *CommandPalette) acquire() (*paletteState, error) {
	if p == nil || p.state == nil {
		return nil, ErrPaletteClosed
	}
	st := p.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrPaletteClosed
	}
	return st, nil
}

// Close releases the registry once across all copies.
func (p *CommandPalette) Close() error {
	st, err := p.acquire()
	if err == nil {
		C.tidal_palette_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// Reset clears the query, selection and any pending paste.
func (p *CommandPalette) Reset() error {
	st, err := p.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_palette_reset(st.ptr)
	return nil
}

// Count reports how many commands match the query.
func (p *CommandPalette) Count() (int, error) {
	st, err := p.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_palette_count(st.ptr)
	if n > C.uint32_t(st.size) {
		return 0, ErrABI
	}
	return int(n), nil
}

// selected requires the palette lock. The native index is one-based.
func (st *paletteState) selected() (int, bool, error) {
	n := C.tidal_palette_selected(st.ptr)
	if n == 0 {
		return 0, false, nil
	}
	if n > C.uint32_t(st.size) {
		return 0, false, ErrABI
	}
	return int(n) - 1, true, nil
}

// Selected previews the original zero-based command index, including disabled
// commands. ok is false when there are no matches.
func (p *CommandPalette) Selected() (index int, ok bool, err error) {
	st, err := p.acquire()
	if err != nil {
		return 0, false, err
	}
	defer st.mu.Unlock()
	return st.selected()
}

// Query returns a Go-owned copy of the current UTF-8 search text.
func (p *CommandPalette) Query() (string, error) {
	st, err := p.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	var buf [1024]byte
	n := C.tidal_palette_query(st.ptr, (*C.uint8_t)(unsafe.Pointer(&buf[0])), C.uint32_t(len(buf)))
	if n > C.uint32_t(len(buf)) || !utf8.Valid(buf[:n]) {
		return "", ErrABI
	}
	return string(buf[:n]), nil
}

// Handle routes one event. Pass paste events in order. Rejected input blocks
// Enter until the user edits, navigates or resets. No command is executed.
func (p *CommandPalette) Handle(e Event) (CommandResult, error) {
	raw, err := encodeEvent(e)
	if err != nil {
		return CommandResult{}, err
	}
	st, err := p.acquire()
	if err != nil {
		return CommandResult{}, err
	}
	defer st.mu.Unlock()
	n := C.tidal_palette_event(st.ptr, &raw[0])
	if n == math.MaxUint32 {
		return CommandResult{}, ErrRange
	}
	if n > C.TIDAL_COMMAND_DISABLED {
		return CommandResult{}, ErrABI
	}
	result := CommandResult{Kind: CommandKind(n)}
	if result.Kind == CommandChosen || result.Kind == CommandDisabled {
		i, ok, err := st.selected()
		if err != nil || !ok {
			return CommandResult{}, ErrABI
		}
		result.Index = i
	}
	return result, nil
}

// Draw paints the active palette and refreshes its pointer hit region.
func (p *CommandPalette) Draw(s *Surface, area Rect, theme Theme) error {
	if !area.valid() || !theme.valid() {
		return ErrRange
	}
	ps, err := p.acquire()
	if err != nil {
		return err
	}
	defer ps.mu.Unlock()
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	r, t := area.native(), theme.native()
	if C.tidal_palette_draw(ps.ptr, st.ptr, &r, &t) != 1 {
		return ErrRange
	}
	return nil
}
