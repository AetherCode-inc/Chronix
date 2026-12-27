//go:build tools

package steambridge

// Keep gomobile's binding package in the module graph so the native bridge
// can be regenerated reproducibly by Android CI.
import _ "golang.org/x/mobile/bind"
