package client

import (
	"bytes"
	"encoding/binary"
	"testing"

	"github.com/monkeyWie/goed2k/protocol"
)

func TestExchangeInteroperability(t *testing.T) {
	comb := NewPacketCombiner()
	ep, _ := protocol.EndpointFromString("192.0.2.42", 4662)
	for _, ver := range []byte{1, 2, 3, 4} {
		x := Exchange{Version: ver, File: protocol.EMule, Opcode: AnswerSources2}
		if err := x.SetSources([]Source{{Point: ep, Hash: protocol.LibED2K}}); err != nil {
			t.Fatal(err)
		}
		raw, err := comb.Pack("client.AnswerSources2", &x)
		if err != nil {
			t.Fatal(err)
		}
		// Independent byte-order fixture. v3 changed the wire ID, not the server address.
		want := []byte{192, 0, 2, 42}
		if ver >= 3 {
			want = []byte{42, 2, 0, 192}
		}
		if !bytes.Equal(raw[25:29], want) || raw[5] != 0x84 || raw[6] != ver || binary.LittleEndian.Uint16(raw[23:25]) != 1 {
			t.Fatal(raw)
		}
		_, reply, err := comb.UnpackFrame(raw)
		if err != nil {
			t.Fatal(err)
		}
		got, err := reply.(*Exchange).Sources(4)
		if err != nil || len(got) != 1 || got[0].Point != ep {
			t.Fatal(got, err)
		}
		malformed := *reply.(*Exchange)
		malformed.Count++
		if _, err := malformed.Sources(4); err == nil {
			t.Fatal("bad count accepted")
		}
	}
	x := Exchange{Version: 4, File: protocol.EMule, Opcode: RequestSources2}
	raw, err := comb.Pack("client.RequestSources2", &x)
	if err != nil || !bytes.Equal(raw[:9], []byte{0xc5, 20, 0, 0, 0, 0x83, 4, 0, 0}) || !bytes.Equal(raw[9:], protocol.EMule.Bytes()) {
		t.Fatal(raw, err)
	}
}
