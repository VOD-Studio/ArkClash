// Package ruleset runs the Go original and the Rust port of `internal/ruleset/` side by side. Generated
// by rust-anything: import it in place of github.com/VOD-Studio/ArkClash/core/internal/ruleset. RUST_ANYTHING_MODE=old|shadow|new.
package ruleset

import (
	"encoding/json"
	"log"
	"os"
	"reflect"
	"sync/atomic"

	orig "github.com/VOD-Studio/ArkClash/core/internal/ruleset"
	port "rust-anything.local/ruleset_rs"
)

var mode = func() string {
	if os.Getenv("RUST_ANYTHING_UNIT_RULESET") == "original" {
		return "old"
	}
	if m := os.Getenv("RUST_ANYTHING_MODE"); m != "" {
		return m
	}
	return "shadow"
}()

// Calls and Mismatches count shadowed calls.
var Calls, Mismatches atomic.Int64

// convert moves a value between the original's and the wrapper's identical types.
func convert[T any](v any) T {
	var out T
	if text, err := json.Marshal(v); err == nil {
		_ = json.Unmarshal(text, &out)
	}
	return out
}

func compare(name string, expected, actual []any) {
	Calls.Add(1)
	if !reflect.DeepEqual(expected, actual) {
		if Mismatches.Add(1) <= 10 {
			log.Printf("[rust-anything] mismatch in %s: expected %v, got %v", name, expected, actual)
		}
	}
}

// ErrContent is the original's sentinel error.
var ErrContent = orig.ErrContent

type rustAnythingHeld struct{}

func (rustAnythingHeld) Write(p []byte) (int, error) { return len(p), nil }

func init() {
	if mode != "new" {
		port.RustAnythingStdout = rustAnythingHeld{}
	}
}

// ValidID shadows the original `ValidID`.
func ValidID(raArg0 string) bool {
	if mode == "new" {
		n0 := port.ValidID(raArg0)
		return n0
	}
	o0 := orig.ValidID(raArg0)
	if mode != "old" {
		func() {
			defer func() {
				if r := recover(); r != nil {
					compare("ValidID", []any{"no panic"}, []any{r})
				}
			}()
			n0 := port.ValidID(raArg0)
			compare("ValidID", []any{o0}, []any{n0})
		}()
	}
	return o0
}

// ManagedName shadows the original `ManagedName`.
func ManagedName(raArg0 string) string {
	if mode == "new" {
		n0 := port.ManagedName(raArg0)
		return n0
	}
	o0 := orig.ManagedName(raArg0)
	if mode != "old" {
		func() {
			defer func() {
				if r := recover(); r != nil {
					compare("ManagedName", []any{"no panic"}, []any{r})
				}
			}()
			n0 := port.ManagedName(raArg0)
			compare("ManagedName", []any{o0}, []any{n0})
		}()
	}
	return o0
}

// IsManagedName shadows the original `IsManagedName`.
func IsManagedName(raArg0 string) bool {
	if mode == "new" {
		n0 := port.IsManagedName(raArg0)
		return n0
	}
	o0 := orig.IsManagedName(raArg0)
	if mode != "old" {
		func() {
			defer func() {
				if r := recover(); r != nil {
					compare("IsManagedName", []any{"no panic"}, []any{r})
				}
			}()
			n0 := port.IsManagedName(raArg0)
			compare("IsManagedName", []any{o0}, []any{n0})
		}()
	}
	return o0
}

// HasNonPortableChild shadows the original `HasNonPortableChild`.
func HasNonPortableChild(raArg0 string) bool {
	if mode == "new" {
		n0 := port.HasNonPortableChild(raArg0)
		return n0
	}
	o0 := orig.HasNonPortableChild(raArg0)
	if mode != "old" {
		func() {
			defer func() {
				if r := recover(); r != nil {
					compare("HasNonPortableChild", []any{"no panic"}, []any{r})
				}
			}()
			n0 := port.HasNonPortableChild(raArg0)
			compare("HasNonPortableChild", []any{o0}, []any{n0})
		}()
	}
	return o0
}

// DetectFormat shadows the original `DetectFormat`.
func DetectFormat(raArg0 []byte) string {
	if mode == "new" {
		n0 := port.DetectFormat(raArg0)
		return n0
	}
	o0 := orig.DetectFormat(raArg0)
	if mode != "old" {
		func() {
			defer func() {
				if r := recover(); r != nil {
					compare("DetectFormat", []any{"no panic"}, []any{r})
				}
			}()
			n0 := port.DetectFormat(raArg0)
			compare("DetectFormat", []any{o0}, []any{n0})
		}()
	}
	return o0
}

func errText(err error) any {
	if err == nil {
		return nil
	}
	return err.Error()
}
