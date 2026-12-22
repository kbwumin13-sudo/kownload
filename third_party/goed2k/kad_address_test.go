package goed2k

import (
	"bytes"
	"github.com/monkeyWie/goed2k/protocol"
	"net"
	"testing"
	"time"

	"github.com/monkeyWie/goed2k/protocol/kad"
)

func TestKadIPv4Interoperability(t *testing.T) {
	// Kad 192.0.2.42 as a little-endian serialized numeric IPv4 field,
	// then UDP 4665 / TCP 4662. ED2K source endpoints use the opposite order.
	raw := []byte{42, 2, 0, 192, 57, 18, 54, 18}
	var ep kad.Endpoint
	if err := ep.Get(bytes.NewReader(raw)); err != nil {
		t.Fatal(err)
	}
	if udpAddrFromKad(ep).String() != "192.0.2.42:4665" || ep.ED2K().String() != "192.0.2.42:4662" {
		t.Fatal(ep)
	}
	if protocolIP(net.IPv4(192, 0, 2, 42)) != ep.IP {
		t.Fatal("Kad address encoding")
	}
	result := kad.SearchEntry{Tags: []kad.Tag{{ID: kad.TagSourceIP, Type: kad.TagTypeUint32, UInt64: uint64(ep.IP)}, {ID: kad.TagSourcePort, Type: kad.TagTypeUint16, UInt64: 4662}}}
	if addr, ok := result.SourceEndpoint(); !ok || addr.String() != "192.0.2.42:4662" {
		t.Fatal(addr)
	}
}

func TestKadContactReplyDoesNotLockTracker(t *testing.T) {
	tracker := NewDHTTracker(4665, time.Second)
	defer tracker.Close()
	done := make(chan struct{})
	go func() {
		defer close(done)
		tracker.traversalMu.Lock()
		defer tracker.traversalMu.Unlock()
		tracker.handleFindResponse(&net.UDPAddr{IP: net.IPv4(192, 0, 2, 1), Port: 1234}, kad.Res{Results: []kad.Entry{{ID: kad.NewID(protocol.EMule), Endpoint: kad.Endpoint{IP: 0xc000022a, UDPPort: 4665, TCPPort: 4662}, Version: 8}}})
	}()
	select {
	case <-time.After(time.Second):
		t.Fatal("Kad contact processing deadlocked")
	case <-done:
	}
	if tracker.Status().KnownNodes == 0 {
		t.Fatal("missing newly discovered contact")
	}
}
