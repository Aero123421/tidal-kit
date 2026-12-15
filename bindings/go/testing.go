//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"strconv"
	"strings"
	"time"
)

// SnapshotSize is the requested preview grid in terminal cells.
type SnapshotSize struct{ Width, Height int }

// ParseSnapshot extracts one --snapshot [WIDTH HEIGHT] from flag arguments,
// returning nil for the size if absent. Bare --snapshot uses the given defaults.
// Sizes must be 1..256 columns by 1..128 rows. Other flags retain their order.
func ParseSnapshot(args []string, width, height int) (*SnapshotSize, []string, error) {
	var size *SnapshotSize
	var rest []string
	for len(args) > 0 {
		arg := args[0]
		args = args[1:]
		if arg != "--snapshot" {
			rest = append(rest, arg)
			continue
		}
		if size != nil {
			return nil, nil, ErrRange
		}
		if len(args) > 0 && !strings.HasPrefix(args[0], "--") {
			if len(args) < 2 {
				return nil, nil, ErrRange
			}
			w, errW := strconv.ParseUint(args[0], 10, 16)
			h, errH := strconv.ParseUint(args[1], 10, 16)
			if errW != nil || errH != nil {
				return nil, nil, ErrRange
			}
			width, height = int(w), int(h)
			args = args[2:]
		}
		if width < 1 || width > 256 || height < 1 || height > 128 {
			return nil, nil, ErrRange
		}
		size = &SnapshotSize{width, height}
	}
	return size, rest, nil
}

// TestScreen drives an App on an RGB grid without a terminal or wall clock.
// Copies share one session. Use it from one goroutine, outside app callbacks.
// Draw borrows the Surface only for the callback, as in Run.
type TestScreen struct{ *testSession }

type testFrame struct {
	info      FrameInfo
	remaining time.Duration
}

type testSession struct {
	app                        App
	ui                         *Surface
	parser                     Parser
	mouse                      mouseInput
	ticker                     appTicker
	waker                      appWaker
	interval, remaining        time.Duration
	redrawInterval, redrawWait time.Duration
	elapsed                    time.Duration
	frame                      testFrame
	inlineRows, physicalHeight int
	focused, redraw, finished  bool
	quitOnCtrlC                bool
	focusedInput, pasting      bool
	pressed                    uint8
}

// NewTestScreen uses physical terminal dimensions. InlineRows caps the grid
// height and requires Mouse to be false, as in Run. No terminal is opened.
// ImageProtocol and SixelCell are validated as in Run. Images always use cells.
// ControllingTTY only affects validation. Defer Close on success.
func NewTestScreen(app App, width, height int, options Options) (*TestScreen, error) {
	rows := options.Terminal.InlineRows
	ticker, waker, ms, err := options.callbacks(app)
	if err != nil {
		return nil, err
	}
	fps, err := maxRedrawFPS(app)
	if err != nil {
		return nil, err
	}
	if _, err := options.Terminal.imageSettings(app); err != nil {
		return nil, err
	}
	mouse, err := options.mouseInput(app)
	if err != nil {
		return nil, err
	}
	quit := quitOnCtrlC(app)
	focusedOnly := focusedInput(app)
	ui, err := New(width, testHeight(height, rows))
	if err != nil {
		return nil, err
	}
	s := &TestScreen{&testSession{
		app: app, ui: ui, mouse: mouse, ticker: ticker, waker: waker, interval: time.Duration(ms) * time.Millisecond,
		inlineRows: rows, physicalHeight: height, redrawInterval: frameInterval(fps),
		focused: true, redraw: true, quitOnCtrlC: quit, focusedInput: focusedOnly,
	}}
	if rows > 0 {
		s.parser.resetInline()
	}
	return s, nil
}

// Leave invalid axes for New or Resize to reject before allocating. The
// cell budget applies to the actual grid, which may be much shorter.
func testHeight(height, rows int) int {
	if rows > 0 && height > rows && height <= MaxAxis {
		return rows
	}
	return height
}

func (s *TestScreen) closed() bool {
	return s == nil || s.testSession == nil || s.ui == nil
}

// Close releases the native grid once across all aliases.
func (s *TestScreen) Close() error {
	if s.closed() {
		return nil
	}
	ui := s.ui
	*s.testSession = testSession{}
	return ui.Close()
}

// Finished reports whether the screen has quit, failed or closed.
func (s *TestScreen) Finished() bool {
	return s.closed() || s.finished
}

func (s *TestScreen) accept(action Action) error {
	switch action {
	case Ignore:
	case Redraw:
		s.redraw = true
	case Quit:
		s.finished = true
	default:
		s.finished = true
		return ErrRange
	}
	return nil
}

// Dispatch delivers one normalized event. By default Ctrl+C quits before App.Event.
// With FocusedInput enabled, unowned drag and paste continuations are
// ignored as in Run. Dispatch and Feed use cell coordinates only.
func (s *TestScreen) Dispatch(e Event) (Action, error) {
	// A manually dispatched focus change can interrupt a report between reads.
	if !s.Finished() && e.Kind == Focus && s.focused != e.Focused {
		// Older libraries ignore retireFocus, so keep the pointer action.
		s.parser.RetirePointer()
		if s.focusedInput {
			s.parser.retireFocus()
		}
	}
	return s.dispatch(e, MousePixels{})
}

// DispatchMouse delivers a mouse event and an optional zero-based pixel
// sample. A nonzero sample requires a configured pixel mode, must fit the
// cell named by e and must use values in 0..65535 with positive cell sizes.
// Invalid input returns Ignore and ErrRange.
func (s *TestScreen) DispatchMouse(e Event, p MousePixels) (Action, error) {
	if !s.Finished() {
		if _, err := encodeEvent(e); e.Kind != Mouse || err != nil {
			return Ignore, ErrRange
		}
		if p != (MousePixels{}) && (!s.mouse.wantsPixels() || !p.matches(e)) {
			return Ignore, ErrRange
		}
	}
	return s.dispatch(e, p)
}

// Mirror the live session for manually interleaved reports. A focus loss
// cancels incomplete gestures, even if their last events arrive after regain.
func (s *TestScreen) acceptsInput(e Event) bool {
	if !s.focused {
		return false
	}
	switch e.Kind {
	case PasteBegin:
		s.pasting = true
	case PasteByte:
		return s.pasting
	case PasteEnd:
		wasPasting := s.pasting
		s.pasting = false
		return wasPasting
	case Mouse:
		if e.Button == MouseNone && (e.Action == Release || e.Action == Move) {
			held := s.pressed != 0
			s.pressed = 0
			return e.Action == Move || held
		}
		if e.Button <= MouseRight {
			bit := uint8(1) << e.Button
			switch e.Action {
			case Press:
				s.pressed |= bit
			case Release:
				held := s.pressed&bit != 0
				s.pressed &^= bit
				return held
			case Move:
				return s.pressed&bit != 0
			}
		}
	}
	return true
}

func (s *TestScreen) dispatch(e Event, p MousePixels) (Action, error) {
	if s.closed() {
		return Quit, ErrClosed
	}
	if s.finished {
		return Quit, nil
	}
	// An outer host can enable the mouse, but inline rows have no window origin.
	if e.Kind == Mouse && s.inlineRows != 0 {
		return Ignore, nil
	}
	if s.quitOnCtrlC && e.Kind == Key && e.Code == Char && e.Rune == 'c' && e.Mods == Ctrl {
		s.finished = true
		return Quit, nil
	}
	if e.Kind == Focus {
		if s.focused != e.Focused {
			s.redrawWait = 0
		}
		s.focused, s.redraw = e.Focused, true
		if !e.Focused {
			s.remaining = 0
			s.pasting, s.pressed = false, 0
		} else if err := s.ui.Invalidate(); err != nil {
			s.finished = true
			return Quit, err
		}
	} else if s.focusedInput && !s.acceptsInput(e) {
		return Ignore, nil
	}
	action := s.mouse.dispatch(s.app, e, p)
	if err := s.accept(action); err != nil {
		return Quit, err
	}
	return action, nil
}

// Wake delivers one notification synchronously, even without focus. It
// returns Ignore for an app without Wake. The screen never reads Options.Wake.
func (s *TestScreen) Wake() (Action, error) {
	if s.closed() {
		return Quit, ErrClosed
	}
	if s.finished {
		return Quit, nil
	}
	if s.waker == nil {
		return Ignore, nil
	}
	action := s.waker.Wake()
	if err := s.accept(action); err != nil {
		return Quit, err
	}
	return action, nil
}

// Feed decodes one terminal read synchronously. A split paste opener follows
// its original focus owner. If that owner changed, the paste and an adjacent
// Enter in the same read as its closing delimiter are discarded.
// In full-screen mode a discarded left click also drops adjacent plain
// Enter keys in that read. Inline screens ignore only the mouse report.
func (s *TestScreen) Feed(data []byte) error {
	return s.decode(data, false)
}

// Timeout resolves pending input such as a lone Escape without advancing time.
func (s *TestScreen) Timeout() error {
	return s.decode(nil, true)
}

func (s *TestScreen) decode(data []byte, timeout bool) error {
	if s.closed() {
		return ErrClosed
	}
	var err error
	emit := func(e Event) {
		if !s.finished {
			_, err = s.dispatch(e, MousePixels{})
		}
	}
	if timeout {
		s.parser.Timeout(emit)
	} else {
		if readErr := s.parser.feedRead(s.ui, data, emit); err == nil {
			err = readErr
		}
	}
	return err
}

// Paste delivers raw data between paste events, bypassing the parser.
func (s *TestScreen) Paste(data []byte) error {
	if action, err := s.Dispatch(Event{Kind: PasteBegin}); action == Quit {
		return err
	}
	for _, b := range data {
		if action, err := s.Dispatch(Event{Kind: PasteByte, Byte: b}); action == Quit {
			return err
		}
	}
	_, err := s.Dispatch(Event{Kind: PasteEnd})
	return err
}

// Resize takes physical dimensions. A changed grid starts blank. When only
// the physical height changes, the inline prompt may move, so the next draw
// repaints the existing grid in full. With a matching native library,
// resizing also retires partial mouse presses and moves from Feed.
// Keys, paste data and releases of active drags still arrive.
func (s *TestScreen) Resize(width, height int) error {
	if s.closed() {
		return ErrClosed
	}
	w, h := s.ui.Size()
	rows := testHeight(height, s.inlineRows)
	if width != w || rows != h {
		if err := s.ui.Resize(width, rows); err != nil {
			return err
		}
	} else if height != s.physicalHeight {
		if err := s.ui.Invalidate(); err != nil {
			return err
		}
	} else {
		return nil
	}
	s.parser.RetirePointer()
	s.physicalHeight = height
	s.redrawWait = 0
	s.redraw = true
	return nil
}

// SetMode selects the output mode and requests a redraw.
// Test screens start in RGB regardless of the environment. Use Mono to
// exercise the same cell image fallback as a terminal with NO_COLOR.
func (s *TestScreen) SetMode(mode Mode) error {
	if s.closed() {
		return ErrClosed
	}
	if err := s.ui.SetMode(mode); err != nil {
		return err
	}
	s.redraw = true
	return nil
}

// SetReducedMotion changes the next draw's preference and requests a redraw
// when it changes. Test screens start with motion enabled, independent of
// environment variables.
func (s *TestScreen) SetReducedMotion(reduced bool) error {
	if s.closed() {
		return ErrClosed
	}
	if s.frame.info.ReducedMotion != reduced {
		s.frame.info.ReducedMotion = reduced
		s.redraw = true
	}
	return nil
}

// Publish a virtual frame only for the callback, including across aliases.
// Never hold the surface lock while running user code.
func (s *TestScreen) draw() error {
	st, err := s.ui.acquire()
	if err != nil {
		return err
	}
	s.frame.info.Seconds = s.elapsed.Seconds()
	s.frame.info.Focused = s.focused
	s.frame.remaining = 0
	st.testFrame = &s.frame
	st.mu.Unlock()
	defer func() {
		st.mu.Lock()
		st.testFrame = nil
		st.mu.Unlock()
	}()
	return s.app.Draw(s.ui)
}

// Step advances by elapsed time, running at most one tick and then one draw.
// The virtual frame clock starts at zero. It advances even while unfocused.
// A pending RequestFrame also triggers a draw once its interval has elapsed.
// MaxRedrawFPS defers pending draws until the minimum interval has elapsed
// since the preceding draw. The first frame, resizes and focus changes
// bypass this wait.
// The byte count measures the Surface.Render diff, excluding inline terminal
// positioning. A draw may produce zero bytes. Draw and render errors stop the app.
func (s *TestScreen) Step(elapsed time.Duration) (bytes int, drew bool, err error) {
	if s.closed() {
		return 0, false, ErrClosed
	}
	if elapsed < 0 {
		return 0, false, ErrRange
	}
	if s.finished {
		return 0, false, nil
	}
	if elapsed > math.MaxInt64-s.elapsed {
		s.elapsed = math.MaxInt64
	} else {
		s.elapsed += elapsed
	}
	if s.frame.remaining > 0 {
		s.frame.remaining -= elapsed
		if s.frame.remaining <= 0 {
			s.redraw = true
		}
	}
	if s.focused && s.interval > 0 {
		s.remaining -= elapsed
		if s.remaining <= 0 {
			s.remaining = s.interval
			if err := s.accept(s.ticker.Tick()); err != nil {
				return 0, false, err
			}
		}
	}
	if s.redrawWait > 0 {
		s.redrawWait -= elapsed
	}
	if s.finished || !s.redraw || s.redrawWait > 0 {
		return 0, false, nil
	}
	s.redraw = false
	s.redrawWait = s.redrawInterval
	if err := s.draw(); err != nil {
		s.finished = true
		return 0, false, err
	}
	n, err := s.ui.commit(false, nil)
	if err != nil {
		s.finished = true
		return 0, false, err
	}
	return n, true, nil
}

// Snapshot returns the current grid as plain text, including trailing spaces.
func (s *TestScreen) Snapshot() (string, error) {
	if s.closed() {
		return "", ErrClosed
	}
	return s.ui.Snapshot()
}

// SnapshotSVG exports the current grid as in Surface.SnapshotSVG.
// Call Step first to include a pending redraw.
func (s *TestScreen) SnapshotSVG(options SVGOptions) (string, error) {
	if s.closed() {
		return "", ErrClosed
	}
	return s.ui.SnapshotSVG(options)
}

// CellAt inspects the current grid without triggering a draw or copying a
// snapshot. Call Step first to see the result of a pending redraw.
func (s *TestScreen) CellAt(x, y int) (Cell, bool, error) {
	if s.closed() {
		return Cell{}, false, ErrClosed
	}
	return s.ui.CellAt(x, y)
}

// TextCursor returns the requested text input position in the current grid.
func (s *TestScreen) TextCursor() (x, y int, ok bool, err error) {
	if s.closed() {
		return 0, 0, false, ErrClosed
	}
	return s.ui.TextCursor()
}
