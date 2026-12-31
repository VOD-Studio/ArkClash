package main

import (
	"fmt"
	"os"
	"testing"

	"github.com/metacubex/gvisor/pkg/buffer"
	"github.com/metacubex/gvisor/pkg/tcpip/link/fdbased"
	"github.com/metacubex/gvisor/pkg/tcpip/stack"
	"golang.org/x/sys/unix"
)

func TestQueue(t *testing.T) {
	// Linux 的双向 FIFO 可读写且不是 socket。只拒绝副本的 fstat，原件仍由调用方持有。
	path := t.TempDir() + "/queue"
	check(t, unix.Mkfifo(path, 0600))
	owner, err := unix.Open(path, unix.O_RDWR|unix.O_NONBLOCK, 0)
	check(t, err)
	defer unix.Close(owner)
	fd, err := unix.Dup(owner)
	check(t, err)
	var stat unix.Stat_t
	check(t, unix.Fstat(fd, &stat))
	if restricted(t, unix.SYS_FSTAT, fd) {
		if err := unix.Fstat(fd, &stat); err != unix.EACCES {
			t.Fatalf("副本 fstat 应为 EACCES，得到 %v", err)
		}
	}
	check(t, unix.Fstat(owner, &stat))
	if _, err := fdbased.IsSocketFD(-1); err == nil || err.Error() != fmt.Sprintf("unix.Fstat(-1,...) failed: %v", unix.EBADF) {
		t.Fatalf("无效 fd 应保留 EBADF，得到 %v", err)
	}

	read := func(fd int, want string) {
		t.Helper()
		var buf [32]byte
		n, err := unix.Read(fd, buf[:])
		check(t, err)
		if string(buf[:n]) != want {
			t.Fatalf("队列应读到 %q，得到 %q", want, buf[:n])
		}
	}
	write := func(fd int, data string) {
		t.Helper()
		n, err := unix.Write(fd, []byte(data))
		check(t, err)
		if n != len(data) {
			t.Fatalf("短写 %d/%d", n, len(data))
		}
	}
	write(owner, "in")
	read(fd, "in")
	write(fd, "out")
	read(owner, "out")

	ep, err := fdbased.New(&fdbased.Options{FDs: []int{fd}, MTU: 1500})
	if os.Getenv("QUEUE_MODE") == "original" {
		want := fmt.Sprintf("unix.Fstat(%d,...) failed: %v", fd, unix.EACCES)
		if ep != nil || err == nil || err.Error() != want {
			t.Fatalf("应在 fstat 拒绝接管，得到 %v", err)
		}
		t.Logf("FIFO 可双向读写，但 fdbased.New: %v", err)
	} else {
		check(t, err)
		var packets stack.PacketBufferList
		packets.PushBack(stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData([]byte("packet"))}))
		defer packets.DecRef()
		if n, err := ep.WritePackets(packets); n != 1 || err != nil {
			t.Fatalf("端点写包：%d, %v", n, err)
		}
		read(owner, "packet")
		ep.Close()
		ep.Wait()
		t.Log("fdbased.New 接管成功，收到端点写入的数据包")
	}
	check(t, unix.Close(fd))
	write(owner, "after")
	read(owner, "after")
}
