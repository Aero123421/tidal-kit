//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

// Full SDK builds select shared linking by default. The project generator
// replaces this file with a direct link to the packaged static archive.
// Prefer Windows SDK .lib files over any host .a files in zig-out when
// cross-building. An explicit CGO_LDFLAGS search directory comes first.

/*
#cgo CFLAGS: -I${SRCDIR} -I${SRCDIR}/../../include
#cgo tidal_static LDFLAGS: -L${SRCDIR}
#cgo windows,amd64 LDFLAGS: -L${SRCDIR}/../../dist/windows-x64/lib
#cgo LDFLAGS: -L${SRCDIR}/../../zig-out/lib
#cgo linux,amd64 LDFLAGS: -L${SRCDIR}/../../dist/linux-x64/lib
#cgo linux,arm64 LDFLAGS: -L${SRCDIR}/../../dist/linux-arm64/lib
#cgo darwin,arm64 LDFLAGS: -L${SRCDIR}/../../dist/macos-arm64/lib
#cgo !tidal_static LDFLAGS: -ltidal
#cgo tidal_static LDFLAGS: -ltidal_static
#cgo tidal_pixels,!tidal_static LDFLAGS: -ltidal_pixels
#cgo !windows,tidal_pixels,tidal_static LDFLAGS: -ltidal_pixels_static
#cgo windows,tidal_static LDFLAGS: -lntdll
*/
import "C"
