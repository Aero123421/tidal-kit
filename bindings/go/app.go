//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Each paste byte arrives separately. Avoid boxing opaque handles on Go 1.20.
// The native call accepts a null waker for an ordinary blocking wait.
static uint32_t go_app_next(void *session, uint32_t redraw, uint32_t out[6], void *waker) {
    return tidal_app_next_with_waker(session, redraw, out, waker);
}

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
static int tidal_go_standard_tty(void) {
    DWORD mode;
    return GetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), &mode) &&
           GetConsoleMode(GetStdHandle(STD_OUTPUT_HANDLE), &mode);
}
#else
#include <unistd.h>
static int tidal_go_standard_tty(void) {
    return isatty(STDIN_FILENO) && isatty(STDOUT_FILENO);
}
#endif
*/
import "C"

import (
	"context"
	"errors"
	"math"
	"os"
	"os/signal"
	"runtime"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
	"unicode/utf8"
	"unsafe"
)

var (
	ErrTerminalUnsupported = errors.New("tidal: InlineRows requires Linux or macOS")
	ErrTerminalUnavailable = errors.New("tidal: could not open terminal (need exclusive TTY input and output)")
	ErrTerminalIO          = errors.New("tidal: terminal I/O or restoration failed")
)

// Action tells Run what to do after an input event, tick or wake.
type Action uint8

const (
	Ignore Action = iota
	Redraw
	Quit
)

// App methods run serially on the calling goroutine. Draw paints the entire
// surface. Run owns it, including resizing, presenting, and closing it.
// With Options.Mouse, implement MouseOptions() MouseOptions to opt into hover
// or pixel reporting. If implemented, MouseEvent(Event, MousePixels) Action
// receives mouse events in place of Event, even on cell-only terminals.
// Implement ImageProtocol() ImageProtocol to opt into embedded image panes.
// With ImagesSixel, optionally implement SixelCell() (width, height int)
// to supply a known terminal cell size in pixels.
//
// By default Ctrl+C quits before Event. Implement QuitOnCtrlC() bool and
// return false to receive it as a key. Provide another way to quit. Run,
// RunContext and NewTestScreen read this setting once per session.
//
// Return true from an optional FocusedInput() bool method to suppress input
// between terminal focus loss and regain. The setting is read once at startup.
// Focus events, Wake and the default Ctrl+C exit still work. Cancel pending
// gestures on focus loss. Terminals without focus reports cannot gate input.
//
// Optional MaxRedrawFPS() int limits draws after the first frame to 1..240
// per second. Zero keeps redraws immediate. Run and NewTestScreen read it
// once at startup. Input, ticks, wakes and quit still run between draws.
// Resize and focus changes bypass the limit. It does not schedule frames.
type App interface {
	Draw(*Surface) error
	Event(Event) Action
}

// ImageProtocol controls how Run presents images drawn with Surface.DrawRGB.
// An optional ImageProtocol() ImageProtocol method on the App selects the
// protocol once at startup. The default is ImagesCells. ImagesKitty and
// ImagesSixel require full-screen standard input and output. Use them
// only when the terminal supports the chosen protocol.
//
// ImagesSixel uses the measured grid on Linux and macOS. To override missing
// or inaccurate measurements, implement SixelCell() (width, height int).
// This method is read once at startup. Both dimensions must be 1..256 pixels,
// and ImageProtocol must return ImagesSixel, or Run returns ErrRange. An
// explicit size also works on compatible Windows consoles. Restart with
// updated dimensions after changing the font or zoom.
type ImageProtocol uint32

const (
	ImagesCells ImageProtocol = C.TIDAL_IMAGES_CELLS // Always use terminal cells.
	ImagesAuto  ImageProtocol = C.TIDAL_IMAGES_AUTO  // Allow graphics on a local Kitty or Ghostty terminal.
	ImagesKitty ImageProtocol = C.TIDAL_IMAGES_KITTY // Request Kitty graphics explicitly.
	ImagesSixel ImageProtocol = C.TIDAL_IMAGES_SIXEL // Request SIXEL with measured or explicit cell dimensions.
)

// MousePixelMode controls optional subcell input. All modes preserve
// zero-based cell coordinates in Event and fall back to cells automatically.
type MousePixelMode uint32

const (
	MouseCells      MousePixelMode = 0                         // No pixel negotiation.
	MousePixelsAuto MousePixelMode = C.TIDAL_MOUSE_PIXELS_AUTO // Probe a local Kitty session.
	MousePixelsZero MousePixelMode = C.TIDAL_MOUSE_PIXELS_ZERO // Probe a known zero-based terminal.
	MousePixelsOne  MousePixelMode = C.TIDAL_MOUSE_PIXELS_ONE  // Probe a known one-based terminal.
)

// MouseOptions is read once at startup from an optional MouseOptions() MouseOptions
// method on an App. Nonzero settings require Options.Mouse and a full screen.
type MouseOptions struct {
	// Hover requests unpressed moves (MouseNone, Move).
	Hover bool
	// Pixels requires MouseEvent(Event, MousePixels) Action. Exact samples
	// need a confirmed pixel mode and an integral cell grid on Linux or macOS.
	Pixels MousePixelMode
}

type appMouse interface {
	MouseEvent(Event, MousePixels) Action
}

type mouseInput struct {
	handler appMouse
	flags   C.uint32_t
}

func (o Options) mouseInput(app App) (mouseInput, error) {
	var m mouseInput
	m.handler, _ = app.(appMouse)
	source, ok := app.(interface{ MouseOptions() MouseOptions })
	if !ok {
		return m, nil
	}
	opts := source.MouseOptions()
	if !o.Mouse && opts != (MouseOptions{}) {
		return mouseInput{}, ErrRange
	}
	switch opts.Pixels {
	case MouseCells:
	case MousePixelsAuto, MousePixelsZero, MousePixelsOne:
		if m.handler == nil {
			return mouseInput{}, ErrRange
		}
		m.flags = C.uint32_t(opts.Pixels)
	default:
		return mouseInput{}, ErrRange
	}
	if opts.Hover {
		m.flags |= C.TIDAL_MOUSE_HOVER
	}
	return m, nil
}

func (m mouseInput) wantsPixels() bool {
	return m.flags&^C.TIDAL_MOUSE_HOVER != 0
}

func (m mouseInput) dispatch(app App, e Event, p MousePixels) Action {
	if e.Kind == Mouse && m.handler != nil {
		return m.handler.MouseEvent(e, p)
	}
	return app.Event(e)
}

// StandardTTY reports whether both standard input and standard output are
// terminals. It does not check foreground ownership or open a session.
// To keep a prompt separate from redirected streams, use
// TerminalOptions{ControllingTTY: !StandardTTY()}.
func StandardTTY() bool { return C.tidal_go_standard_tty() != 0 }

// TerminalOptions selects how a session uses the terminal. The zero value
// requires interactive stdin and stdout. TestScreen can emulate all modes.
type TerminalOptions struct {
	// ControllingTTY leaves stdin and stdout available for pipelines. It uses
	// /dev/tty on Linux and macOS or the attached console on Windows.
	ControllingTTY bool
	// InlineRows reserves up to this many rows on the current screen,
	// starting on a fresh blank line. Zero uses the alternate screen.
	// On Windows a nonzero value returns ErrTerminalUnsupported.
	InlineRows int
}

// Validate real terminal access separately so headless tests stay portable.
func (o TerminalOptions) checkPlatform() error {
	if runtime.GOOS == "windows" && o.InlineRows != 0 {
		return ErrTerminalUnsupported
	}
	return nil
}

func (o TerminalOptions) flags() C.uint32_t {
	if o.ControllingTTY {
		return C.TIDAL_CONTROLLING_TTY
	}
	return 0
}

type imageSettings struct {
	protocol              ImageProtocol
	cellWidth, cellHeight int
}

func (o TerminalOptions) imageSettings(app App) (imageSettings, error) {
	var images imageSettings
	if source, ok := app.(interface{ ImageProtocol() ImageProtocol }); ok {
		images.protocol = source.ImageProtocol()
	}
	forced := images.protocol == ImagesKitty || images.protocol == ImagesSixel
	if images.protocol > ImagesSixel || forced && (o.InlineRows != 0 || o.ControllingTTY) {
		return imageSettings{}, ErrRange
	}
	if source, ok := app.(interface{ SixelCell() (int, int) }); ok {
		if images.protocol != ImagesSixel {
			return imageSettings{}, ErrRange
		}
		w, h := source.SixelCell()
		if w < 1 || w > 256 || h < 1 || h > 256 {
			return imageSettings{}, ErrRange
		}
		images.cellWidth, images.cellHeight = w, h
	}
	return images, nil
}

// Options defaults to an event-driven app with no mouse reporting.
type Options struct {
	Terminal TerminalOptions
	Mouse    bool
	// TickInterval enables Tick() Action before the first frame and periodically
	// while focused. Positive durations round up to whole milliseconds.
	TickInterval time.Duration
	// Wake enables app.Wake() Action on the Run goroutine, even without
	// focus. Publish state before signaling. Multiple signals may coalesce.
	// Closing the channel disables notifications without quitting the app.
	Wake <-chan struct{}
}

func maxRedrawFPS(app App) (int, error) {
	source, ok := app.(interface{ MaxRedrawFPS() int })
	if !ok {
		return 0, nil
	}
	fps := source.MaxRedrawFPS()
	if fps < 0 || fps > 240 {
		return 0, ErrRange
	}
	return fps, nil
}

func focusedInput(app App) bool {
	source, ok := app.(interface{ FocusedInput() bool })
	return ok && source.FocusedInput()
}

func quitOnCtrlC(app App) bool {
	source, ok := app.(interface{ QuitOnCtrlC() bool })
	return !ok || source.QuitOnCtrlC()
}

type appTicker interface{ Tick() Action }
type appWaker interface{ Wake() Action }

func (o Options) callbacks(app App) (appTicker, appWaker, uint32, error) {
	ticker, hasTick := app.(appTicker)
	waker, hasWake := app.(appWaker)
	interval := o.TickInterval
	rows := o.Terminal.InlineRows
	if app == nil || rows < 0 || rows > MaxAxis || (rows != 0 && o.Mouse) ||
		interval < 0 || interval > time.Duration(math.MaxUint32)*time.Millisecond ||
		(interval > 0 && !hasTick) || (o.Wake != nil && !hasWake) {
		return nil, nil, 0, ErrRange
	}
	return ticker, waker, uint32((interval + time.Millisecond - 1) / time.Millisecond), nil
}

// One bridge per interruptible session. Only the Run goroutine calls the app.
// pending synchronizes the Go sender and receiver even when signals coalesce.
type wakeBridge struct {
	ptr     *C.tidal_waker
	pending atomic.Bool
	stop    chan struct{}
	done    chan struct{}
	err     error
}

func startWakeBridge(session *C.tidal_app, cancel, wake <-chan struct{}) (*wakeBridge, error) {
	ptr := C.tidal_waker_create()
	if ptr == nil {
		return nil, ErrTerminalIO
	}
	b := &wakeBridge{ptr: ptr, stop: make(chan struct{}), done: make(chan struct{})}
	go b.forward(session, cancel, wake)
	return b, nil
}

// Join before releasing the native handle, even on early return or panic.
func (b *wakeBridge) finish(err *error) {
	close(b.stop)
	<-b.done
	C.tidal_waker_destroy(b.ptr)
	*err = addSessionError(*err, b.err)
}

// Keep cancellation and terminal failures distinguishable with errors.Is.
// A stalled frame and its cleanup can both report the same I/O failure.
func addSessionError(err, extra error) error {
	if extra == nil || errors.Is(err, extra) {
		return err
	}
	if err == nil {
		return extra
	}
	return errors.Join(err, extra)
}

func (b *wakeBridge) forward(session *C.tidal_app, cancel, wake <-chan struct{}) {
	defer close(b.done)
	for cancel != nil || wake != nil {
		select {
		case <-b.stop:
			return
		case <-cancel:
			// Stop a blocked frame write. Pickers own their session and
			// observe the cancellation waker directly during presentation.
			if session != nil {
				C.tidal_app_request_stop(session)
			}
			// Always interrupt the wait, even if an app wake is already queued.
			if C.tidal_waker_notify(b.ptr) != 1 {
				b.err = ErrTerminalIO
			}
			return
		case _, ok := <-wake:
			if !ok {
				wake = nil
				continue
			}
			if !b.pending.Swap(true) && C.tidal_waker_notify(b.ptr) != 1 {
				b.err = ErrTerminalIO
				return
			}
		}
	}
}

// Run owns the selected terminal until Quit, EOF or an error. Ctrl+C quits
// by default. Run restores the terminal on return or panic and installs no
// process signal handlers.
func Run(app App, options Options) error {
	return RunContext(context.Background(), app, options)
}

func cliContext() (context.Context, context.CancelFunc) {
	return signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
}

// RunCLI runs a standalone command with scoped process signal handling.
// Interrupt, SIGTERM and SIGHUP cancel the session as in RunContext.
// Signal notification stops before return, including on setup errors.
// An isolated Ctrl+C after 500 ms of silence during an unfinished paste
// exits normally, even when QuitOnCtrlC returns false. Ordinary pasted
// Ctrl+C remains paste data. Requires a matching native library with
// TIDAL_INTERRUPT_PASTE. For embedded hosts use RunContext.
func RunCLI(app App, options Options) error {
	ctx, stop := cliContext()
	defer stop()
	return runContext(ctx, app, options, C.TIDAL_INTERRUPT_PASTE)
}

// RunContext is Run with cancellation. The returned error matches ctx.Err()
// on cancellation and may also match ErrTerminalIO if cleanup fails.
// Cancellation interrupts input waits and, on Linux and macOS, stalled
// terminal output. Callbacks and file reads must return on their own.
// If Draw cancels the context, its frame is discarded.
// A cancellable context or a Wake channel uses one helper goroutine, joined
// before RunContext returns.
func RunContext(ctx context.Context, app App, options Options) error {
	return runContext(ctx, app, options, 0)
}

func runContext(ctx context.Context, app App, options Options, flags C.uint32_t) (err error) {
	if ctx == nil {
		return ErrRange
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	term := options.Terminal
	ticker, waker, ms, err := options.callbacks(app)
	if err != nil {
		return err
	}
	fps, err := maxRedrawFPS(app)
	if err != nil {
		return err
	}
	images, err := term.imageSettings(app)
	if err != nil {
		return err
	}
	input, err := options.mouseInput(app)
	if err != nil {
		return err
	}
	if err := term.checkPlatform(); err != nil {
		return err
	}
	flags |= term.flags() | input.flags | C.uint32_t(fps)<<C.TIDAL_MAX_REDRAW_FPS_SHIFT
	if focusedInput(app) {
		flags |= C.TIDAL_FOCUSED_INPUT
	}
	if !quitOnCtrlC(app) {
		flags |= C.TIDAL_HANDLE_CTRL_C
	}
	ui, err := New(1, 1)
	if err != nil {
		return err
	}
	defer ui.Close()
	if err := ui.SetMode(TerminalMode()); err != nil {
		return err
	}
	var mouse C.uint32_t
	if options.Mouse {
		mouse = 1
	}
	session := C.tidal_app_open_ex(mouse, C.uint32_t(ms), flags, C.uint32_t(term.InlineRows))
	if session == nil {
		return addSessionError(ErrTerminalUnavailable, ctx.Err())
	}
	defer func() {
		if C.tidal_app_close(session) != 1 {
			err = addSessionError(err, ErrTerminalIO)
		}
		err = addSessionError(err, ctx.Err())
	}()

	var bridge *wakeBridge
	if cancel := ctx.Done(); cancel != nil || options.Wake != nil {
		bridge, err = startWakeBridge(session, cancel, options.Wake)
		if err != nil {
			return err
		}
		// Join the only other user of session before tidal_app_close.
		defer bridge.finish(&err)
	}

	var raw [6]C.uint32_t
	var redraw C.uint32_t
	for {
		var step C.uint32_t
		if bridge == nil {
			step = C.go_app_next(unsafe.Pointer(session), redraw, &raw[0], nil)
		} else {
			if err := ctx.Err(); err != nil {
				return err
			}
			step = C.go_app_next(unsafe.Pointer(session), redraw, &raw[0], unsafe.Pointer(bridge.ptr))
			if step == math.MaxUint32 {
				return ErrTerminalIO
			}
			if err := ctx.Err(); err != nil {
				return err
			}
		}
		action := Ignore
		switch step {
		case C.TIDAL_DONE:
			return nil
		case C.TIDAL_EVENT:
			e := decodeEvent(decodeWords(&raw))
			var pixels MousePixels
			// Reuse the event buffer only after decoding its six words.
			if e.Kind == Mouse && input.wantsPixels() && C.tidal_app_mouse_pixels(session, &raw[0]) == 1 {
				v := decodeWords(&raw)
				pixels = MousePixels{int(v[0]), int(v[1]), int(v[2]), int(v[3])}
			}
			action = input.dispatch(app, e, pixels)
		case C.TIDAL_TICK:
			action = ticker.Tick()
		case C.TIDAL_WAKE:
			if bridge != nil && bridge.pending.Swap(false) {
				action = waker.Wake()
			}
		case C.TIDAL_DRAW:
			size := decodeWords(&raw)
			if err := ui.Resize(int(size[0]), int(size[1])); err != nil {
				return err
			}
			if err := ui.prepareFrame(session, images); err != nil {
				return err
			}
			if err := ui.drawAndPresent(ctx, app, session); err != nil {
				return err
			}
		default:
			return ErrTerminalIO
		}
		switch action {
		case Ignore:
			redraw = 0
		case Redraw:
			redraw = 1
		case Quit:
			return ctx.Err()
		default:
			return ErrRange
		}
	}
}

func (s *Surface) prepareFrame(session *C.tidal_app, images imageSettings) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	var ok C.uint32_t
	if images.cellWidth != 0 {
		ok = C.tidal_app_prepare_sixel_frame(session, st.ptr, C.uint32_t(images.cellWidth), C.uint32_t(images.cellHeight))
	} else {
		ok = C.tidal_app_prepare_frame(session, st.ptr, C.uint32_t(images.protocol))
	}
	if ok != 1 {
		return ErrTerminalIO
	}
	return nil
}

func (s *Surface) drawAndPresent(ctx context.Context, app App, session *C.tidal_app) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := app.Draw(s); err != nil {
		return err
	}
	// Skip a frame that became obsolete during Draw.
	if err := ctx.Err(); err != nil {
		return err
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_app_present(session, st.ptr) != 1 {
		return ErrTerminalIO
	}
	return nil
}

// Pick opens a searchable list in the terminal. The returned index is
// zero-based in the original list. Esc, Ctrl+C or EOF returns ok=false.
// Provide 1..16384 UTF-8 labels, up to 1 MiB including one separator per label.
func Pick(labels []string) (index int, ok bool, err error) {
	return PickWithOptions(labels, TerminalOptions{})
}

// PickWithOptions opens a terminal picker with explicit I/O options. A
// controlling TTY keeps application data separate from terminal traffic.
func PickWithOptions(labels []string, term TerminalOptions) (index int, ok bool, err error) {
	return PickContext(context.Background(), labels, term)
}

// PickCLI is PickWithOptions for a standalone command. It scopes signal
// handling and enables stalled-paste recovery as in RunCLI. Interrupting a
// stalled paste dismisses the prompt with ok=false and a nil error.
func PickCLI(labels []string, term TerminalOptions) (index int, ok bool, err error) {
	ctx, stop := cliContext()
	defer stop()
	return pickOne(ctx, labels, term, C.TIDAL_INTERRUPT_PASTE)
}

// PickContext is PickWithOptions with cancellation. A cancelled context
// interrupts an input wait and returns ok=false with ctx.Err(). Terminal
// errors can accompany cancellation, so use errors.Is. On Linux and macOS
// cancellation also interrupts stalled output. Esc, Ctrl+C and EOF return
// ok=false and a nil error if cleanup succeeds. No signal handlers are installed.
func PickContext(ctx context.Context, labels []string, term TerminalOptions) (index int, ok bool, err error) {
	return pickOne(ctx, labels, term, 0)
}

func pickOne(ctx context.Context, labels []string, term TerminalOptions, flags C.uint32_t) (index int, ok bool, err error) {
	indices, err := pickContext(ctx, labels, term, false, flags)
	if len(indices) == 0 {
		return 0, false, err
	}
	return int(indices[0]), true, nil
}

// PickMany opens a multi-select prompt with Pick's label limits and
// NewMultiPicker's keys. It returns original zero-based indices in input
// order. Esc, Ctrl+C and EOF return a nil slice and nil error.
func PickMany(labels []string) ([]uint32, error) {
	return PickManyWithOptions(labels, TerminalOptions{})
}

// PickManyWithOptions is PickMany with explicit terminal I/O options.
func PickManyWithOptions(labels []string, term TerminalOptions) ([]uint32, error) {
	return PickManyContext(context.Background(), labels, term)
}

// PickManyCLI is PickManyWithOptions with PickCLI's scoped signal handling
// and stalled-paste recovery. Dismissal discards any checked rows.
func PickManyCLI(labels []string, term TerminalOptions) ([]uint32, error) {
	ctx, stop := cliContext()
	defer stop()
	return pickContext(ctx, labels, term, true, C.TIDAL_INTERRUPT_PASTE)
}

// PickManyContext is PickManyWithOptions with PickContext's cancellation
// behavior. A cancelled context returns a nil slice and an error matching
// ctx.Err(), even if the user has already checked some labels.
func PickManyContext(ctx context.Context, labels []string, term TerminalOptions) ([]uint32, error) {
	return pickContext(ctx, labels, term, true, 0)
}

func pickContext(ctx context.Context, labels []string, term TerminalOptions, many bool, flags C.uint32_t) (indices []uint32, err error) {
	if ctx == nil {
		return nil, ErrRange
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if term.InlineRows < 0 || term.InlineRows > MaxAxis {
		return nil, ErrRange
	}
	if err := term.checkPlatform(); err != nil {
		return nil, err
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	if len(labels) == 0 {
		return nil, ErrRange
	}
	data, err := encodeLabels(labels, 16384, MaxText)
	if err != nil {
		return nil, err
	}
	mode := TerminalMode()
	var cancel *C.tidal_waker
	if done := ctx.Done(); done != nil {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		bridge, startErr := startWakeBridge(nil, done, nil)
		if startErr != nil {
			return nil, addSessionError(startErr, ctx.Err())
		}
		cancel = bridge.ptr
		defer func() {
			bridge.finish(&err)
			// Never publish a choice when cancellation raced with Enter.
			err = addSessionError(err, ctx.Err())
			if err != nil {
				indices = nil
			}
		}()
	}
	ptr, length := (*C.uint8_t)(unsafe.Pointer(&data[0])), C.uint32_t(len(data))
	flags |= term.flags()
	if many {
		out := make([]uint32, len(labels))
		n := C.tidal_pick_many(ptr, length, C.uint32_t(mode), flags, C.uint32_t(term.InlineRows),
			cancel, (*C.uint32_t)(unsafe.Pointer(&out[0])), C.uint32_t(len(out)))
		if n == 0 {
			return nil, nil
		}
		if n > C.uint32_t(len(out)) {
			return nil, ErrTerminalIO
		}
		return pickerIndices(out[:n:n], len(labels))
	}
	choice := C.tidal_pick_with_waker(ptr, length, C.uint32_t(mode), flags, C.uint32_t(term.InlineRows), cancel)
	if choice == 0 {
		return nil, nil
	}
	if choice > C.uint32_t(len(labels)) {
		return nil, ErrTerminalIO
	}
	return []uint32{uint32(choice) - 1}, nil
}

// Validate the entire input before allocating a single packed label buffer.
// Both native picker APIs include one NUL separator per label in the cap.
func encodeLabels(labels []string, maxLabels, maxBytes int) ([]byte, error) {
	if len(labels) > maxLabels {
		return nil, ErrRange
	}
	size := 0
	for _, label := range labels {
		if len(label) >= maxBytes-size || !utf8.ValidString(label) || strings.IndexByte(label, 0) != -1 {
			return nil, ErrRange
		}
		size += len(label) + 1
	}
	data := make([]byte, size)
	offset := 0
	for _, label := range labels {
		offset += copy(data[offset:], label) + 1
	}
	return data, nil
}
