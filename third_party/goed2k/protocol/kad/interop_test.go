package kad

import (
	"bytes"
	"compress/zlib"
	"testing"
)

func TestKadLegacyNamesAndCompressedReply(t *testing.T) {
	// Two standard numeric tags with one-byte names carried as strings.
	raw := []byte{TagTypeUint32, 1, 0, TagSourceIP, 42, 2, 0, 192, TagTypeUint16, 1, 0, TagSourcePort, 54, 18}
	body := append(make([]byte, 32), 1, 0)
	body = append(body, make([]byte, 16)...)
	body = append(body, 2)
	body = append(body, raw...)
	b := new(bytes.Buffer)
	w := zlib.NewWriter(b)
	if _, err := w.Write(body); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	for _, p := range [][]byte{append([]byte{ProtocolHeader, SearchResOp}, body...), append([]byte{0xe5, SearchResOp}, b.Bytes()...)} {
		_, msg, err := (PacketCombiner{}).Unpack(p)
		if err != nil {
			t.Fatal(err)
		}
		e := msg.(*SearchRes).Results[0]
		ep, ok := e.SourceEndpoint()
		if !ok || ep.String() != "192.0.2.42:4662" {
			t.Fatal(ep)
		}
	}
}
