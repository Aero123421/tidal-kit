//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

typedef struct { tidal_style style; uint32_t ok; } go_design_result;
static go_design_result go_design_style(tidal_theme theme, uint32_t role, uint32_t state) {
    go_design_result out = {0};
    out.ok = tidal_design_style(&theme, role, state, &out.style);
    return out;
}
*/
import "C"

// Preset identifies a built-in palette for ThemePreset.
type Preset uint32

const (
	PresetDefault           Preset = C.TIDAL_PRESET_DEFAULT
	PresetDusk              Preset = C.TIDAL_PRESET_DUSK
	PresetHighContrastDark  Preset = C.TIDAL_PRESET_HIGH_CONTRAST_DARK
	PresetHighContrastLight Preset = C.TIDAL_PRESET_HIGH_CONTRAST_LIGHT
	PresetPaper             Preset = C.TIDAL_PRESET_PAPER
	PresetHarbor            Preset = C.TIDAL_PRESET_HARBOR
)

// ThemePreset returns an editable copy of a built-in theme or ErrRange for an unknown preset.
func ThemePreset(preset Preset) (Theme, error) {
	var t C.tidal_theme
	if C.tidal_theme_preset(C.uint32_t(preset), &t) != 1 {
		return Theme{}, ErrRange
	}
	return themeFrom(t), nil
}

// DesignRole identifies the purpose of a cell style.
type DesignRole uint32

const (
	RoleText      DesignRole = C.TIDAL_ROLE_TEXT
	RoleMuted     DesignRole = C.TIDAL_ROLE_MUTED
	RoleAccent    DesignRole = C.TIDAL_ROLE_ACCENT
	RoleBorder    DesignRole = C.TIDAL_ROLE_BORDER
	RoleSurface   DesignRole = C.TIDAL_ROLE_SURFACE
	RoleControl   DesignRole = C.TIDAL_ROLE_CONTROL
	RoleKeycap    DesignRole = C.TIDAL_ROLE_KEYCAP
	RoleSelection DesignRole = C.TIDAL_ROLE_SELECTION
	RoleProgress  DesignRole = C.TIDAL_ROLE_PROGRESS
)

// DesignState combines interaction flags with |. Zero means at rest.
type DesignState uint32

const (
	StateHovered  DesignState = C.TIDAL_STATE_HOVERED
	StateSelected DesignState = C.TIDAL_STATE_SELECTED
	StateFocused  DesignState = C.TIDAL_STATE_FOCUSED
	StatePressed  DesignState = C.TIDAL_STATE_PRESSED
	StateDisabled DesignState = C.TIDAL_STATE_DISABLED
)

// DesignStyle resolves a role and interaction flags to colors and terminal
// attributes. Disabled takes precedence over pressed, then focused.
// Invalid colors, roles and flags return ErrRange.
func (t Theme) DesignStyle(role DesignRole, state DesignState) (Style, error) {
	out := C.go_design_style(t.native(), C.uint32_t(role), C.uint32_t(state))
	if out.ok != 1 {
		return Style{}, ErrRange
	}
	return Style{FG: Color(out.style.fg), BG: Color(out.style.bg), Attrs: Attrs(out.style.attrs)}, nil
}
