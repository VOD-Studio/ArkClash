package main

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"testing"
	"time"

	"github.com/VOD-Studio/ArkClash/core/outbound"
	"github.com/metacubex/mihomo/constant"
	"golang.org/x/sys/unix"
)

func TestDirectUDP(t *testing.T) {
	denied := func(err error) bool {
		var op *net.OpError
		var call *os.SyscallError
		return errors.As(err, &op) && op.Op == "route" && op.Net == "ip+net" &&
			errors.As(err, &call) && call.Syscall == "netlinkrib" && errors.Is(err, unix.EACCES)
	}
	block := restricted(t, unix.SYS_SOCKET, unix.AF_NETLINK)
	_, err := net.Interfaces()
	if block && !denied(err) || !block && err != nil {
		t.Fatalf("枚举网卡对照不符：%v", err)
	}
	peer, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	check(t, err)
	defer peer.Close()
	dst := peer.LocalAddr().(*net.UDPAddr)
	// 检测器只在源地址有效时才会列举接口；目标固定为本进程的回环端口。
	metadata := &constant.Metadata{
		NetWork: constant.UDP, Type: constant.TUN,
		SrcIP: netip.MustParseAddr("192.0.2.10"), SrcPort: 31500,
		DstIP: dst.AddrPort().Addr(), DstPort: uint16(dst.Port),
	}
	pc, err := outbound.NewDirect().ListenPacketContext(context.Background(), metadata)
	if os.Getenv("QUEUE_MODE") == "original" {
		if pc != nil || !denied(err) {
			t.Fatalf("应在网卡枚举时拒绝 DIRECT，得到 %v", err)
		}
		t.Logf("DIRECT.ListenPacketContext: %v", err)
		return
	}
	check(t, err)
	defer pc.Close()
	deadline := time.Now().Add(2 * time.Second)
	check(t, peer.SetDeadline(deadline))
	check(t, pc.SetDeadline(deadline))
	var buf [32]byte
	_, err = pc.WriteTo([]byte("request-1"), dst)
	check(t, err)
	n, src, err := peer.ReadFromUDP(buf[:])
	check(t, err)
	if !src.IP.IsLoopback() || string(buf[:n]) != "request-1" {
		t.Fatalf("收到的请求不符：%q", buf[:n])
	}
	_, err = peer.WriteToUDP([]byte("reply-1"), src)
	check(t, err)
	n, from, err := pc.ReadFrom(buf[:])
	check(t, err)
	if from.String() != dst.String() || string(buf[:n]) != "reply-1" {
		t.Fatalf("收到的回包不符：%q", buf[:n])
	}
	t.Log("DIRECT UDP 回环 request-1 / reply-1 往返成功")
}
