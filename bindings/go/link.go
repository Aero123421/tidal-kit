//go:build cgo && (linux || darwin)

package tidal

// Full SDK builds select shared linking by default. The project generator
// replaces this file with a direct link to the packaged static archive.

/*
#cgo CFLAGS: -I${SRCDIR} -I${SRCDIR}/../../include
#cgo tidal_static LDFLAGS: -L${SRCDIR}
#cgo LDFLAGS: -L${SRCDIR}/../../zig-out/lib
#cgo linux,amd64 LDFLAGS: -L${SRCDIR}/../../dist/linux-x64/lib
#cgo linux,arm64 LDFLAGS: -L${SRCDIR}/../../dist/linux-arm64/lib
#cgo darwin,arm64 LDFLAGS: -L${SRCDIR}/../../dist/macos-arm64/lib
#cgo !tidal_static LDFLAGS: -ltidal
#cgo tidal_static LDFLAGS: -ltidal_static
#cgo tidal_pixels,!tidal_static LDFLAGS: -ltidal_pixels
#cgo tidal_pixels,tidal_static LDFLAGS: -ltidal_pixels_static
*/
import "C"
