package main

/*
#cgo pkg-config: libseccomp
#include <errno.h>
#include <seccomp.h>

// Go 协程可以换线程。过滤器同步到本次探针的所有线程，不影响父进程和其他用例。
static int deny(int nr, int first) {
    scmp_filter_ctx ctx = seccomp_init(SCMP_ACT_ALLOW);
    if (!ctx) return -ENOMEM;
    int rc = seccomp_attr_set(ctx, SCMP_FLTATR_CTL_TSYNC, 1);
    if (rc == 0) rc = seccomp_rule_add(ctx, SCMP_ACT_ERRNO(EACCES), nr, 1, SCMP_A0(SCMP_CMP_EQ, first));
    if (rc == 0) rc = seccomp_load(ctx);
    seccomp_release(ctx);
    return rc;
}
*/
import "C"

import (
	"os"
	"syscall"
	"testing"
)

func restricted(t *testing.T, nr, first int) bool {
	t.Helper()
	switch os.Getenv("QUEUE_MODE") {
	case "control":
		return false
	case "original", "fixed":
		if rc := C.deny(C.int(nr), C.int(first)); rc != 0 {
			t.Fatalf("seccomp: %v", syscall.Errno(-rc))
		}
		return true
	default:
		t.Fatal("需要指定 QUEUE_MODE")
		return false
	}
}

func check(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}
