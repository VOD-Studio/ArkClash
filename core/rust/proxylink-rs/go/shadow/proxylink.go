// Package proxylink runs the Go original and the Rust port of `internal/proxylink/` side by side. Generated
// by rust-anything: import it in place of github.com/VOD-Studio/ArkClash/core/internal/proxylink. RUST_ANYTHING_MODE=old|shadow|new.
package proxylink

import (
	"encoding/json"
	"log"
	"os"
	"reflect"
	"sync/atomic"

	orig "github.com/VOD-Studio/ArkClash/core/internal/proxylink"
	port "rust-anything.local/proxylink_rs"
)

var mode = func() string {
	if os.Getenv("RUST_ANYTHING_UNIT_PROXYLINK") == "original" {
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

type rustAnythingHeld struct{}

func (rustAnythingHeld) Write(p []byte) (int, error) { return len(p), nil }

func init() {
	if mode != "new" {
		port.RustAnythingStdout = rustAnythingHeld{}
	}
}

// LooksLikeShareLinks shadows the original `LooksLikeShareLinks`.
func LooksLikeShareLinks(raArg0 []byte) bool {
	if mode == "new" {
		n0 := port.LooksLikeShareLinks(raArg0)
		return n0
	}
	o0 := orig.LooksLikeShareLinks(raArg0)
	if mode != "old" {
		func() {
			defer func() {
				if r := recover(); r != nil {
					compare("LooksLikeShareLinks", []any{"no panic"}, []any{r})
				}
			}()
			n0 := port.LooksLikeShareLinks(raArg0)
			compare("LooksLikeShareLinks", []any{o0}, []any{n0})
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
