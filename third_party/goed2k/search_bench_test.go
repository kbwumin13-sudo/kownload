package goed2k

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"os"
	"sync/atomic"
	"testing"
	"time"

	"github.com/monkeyWie/goed2k/protocol"
	cp "github.com/monkeyWie/goed2k/protocol/client"
	sp "github.com/monkeyWie/goed2k/protocol/server"
)

func readProbeFrame(c net.Conn) (byte, []byte, error) {
	var h [6]byte
	if _, err := io.ReadFull(c, h[:]); err != nil {
		return 0, nil, err
	}
	n := binary.LittleEndian.Uint32(h[1:])
	if n == 0 || n > 1<<20 {
		return 0, nil, fmt.Errorf("frame size %d", n)
	}
	b := make([]byte, n-1)
	_, err := io.ReadFull(c, b)
	return h[5], b, err
}

// TestSourceProbe serves a single-piece file over ED2K. There are no
// source hints in the link. Only the loopback server knows the peer address.
func TestSourceProbe(t *testing.T) {
	mode := os.Getenv("ED_PROBE")
	switch mode {
	case "normal", "stale", "slow", "drop":
	case "":
		t.Skip("opt-in loopback test")
	default:
		t.Fatal("unknown ED_PROBE mode")
	}
	data := make([]byte, 8<<20)
	for i := range data {
		data[i] = byte(i*73 + i/255)
	}
	hash, _ := protocol.HashFromData(data)
	listen := func() net.Listener {
		l, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { l.Close() })
		return l
	}
	server, peer := listen(), listen()
	ep := protocol.EndpointFromInet(peer.Addr().(*net.TCPAddr))
	sources := []protocol.Endpoint{ep}
	if mode == "drop" || mode == "stale" {
		dead := listen()
		sources = append(sources, protocol.EndpointFromInet(dead.Addr().(*net.TCPAddr)))
		dead.Close()
	}
	var lookups, attempts, byteCount, first, search atomic.Int64
	start := time.Now()
	go func() {
		c, e := server.Accept()
		if e != nil {
			return
		}
		defer c.Close()
		pc := sp.NewPacketCombiner()
		for {
			op, b, e := readProbeFrame(c)
			if e != nil {
				return
			}
			var out []byte
			switch op {
			case 1:
				out, e = pc.Pack("server.IdChange", &sp.IdChange{ClientID: 0x11223344})
			case 0x19:
				if !bytes.HasPrefix(b, hash.Bytes()) {
					return
				}
				lookups.Add(1)
				search.CompareAndSwap(0, time.Since(start).Milliseconds())
				out, e = pc.Pack("server.FoundFileSources", &sp.FoundFileSources{Hash: hash, Sources: sources})
			default:
				continue
			}
			if e != nil {
				return
			}
			time.Sleep(4 * time.Millisecond)
			if _, e = c.Write(out); e != nil {
				return
			}
		}
	}()
	go func() {
		for {
			c, e := peer.Accept()
			if e != nil {
				return
			}
			num := attempts.Add(1)
			func() {
				defer c.Close()
				pc := cp.NewPacketCombiner()
				for {
					op, b, e := readProbeFrame(c)
					if e != nil {
						return
					}
					var out []byte
					switch op {
					case 1:
						out, e = pc.Pack("client.HelloAnswer", &cp.HelloAnswer{Hash: protocol.LibED2K, Point: ep})
					case 0x58:
						out, e = pc.Pack("client.FileAnswer", &cp.FileAnswer{Hash: hash})
					case 0x54:
						out, e = pc.Pack("client.AcceptUpload", &cp.AcceptUpload{})
					case 0x47:
						var req cp.RequestParts32
						if req.Get(bytes.NewReader(b)) != nil || req.Hash != hash {
							return
						}
						for i, a := range req.BeginOffset {
							z := req.EndOffset[i]
							if z <= a {
								continue
							}
							if int(z) > len(data) {
								return
							}
							frame, err := pc.Pack("client.SendingPart32", &cp.SendingPart32{Hash: hash, BeginOffset: a, EndOffset: z})
							if err != nil {
								return
							}
							binary.LittleEndian.PutUint32(frame[1:], uint32(len(frame)-5)+z-a)
							if mode == "slow" {
								time.Sleep(12 * time.Millisecond)
							}
							if _, err = c.Write(append(frame, data[a:z]...)); err != nil {
								return
							}
							first.CompareAndSwap(0, time.Since(start).Milliseconds())
							if byteCount.Add(int64(z-a)) >= 2<<20 && mode == "drop" && num == 1 {
								return
							}
						}
						continue
					default:
						continue
					}
					if e != nil {
						return
					}
					time.Sleep(4 * time.Millisecond)
					if _, e = c.Write(out); e != nil {
						return
					}
				}
			}()
		}
	}()
	cfg := NewSettings()
	cfg.ListenPort = 0
	cfg.EnableDHT = false
	cfg.EnableUPnP = false
	cl := NewClient(cfg)
	defer cl.Close()
	h, path, e := cl.AddLink(fmt.Sprintf("ed2k://|file|source.bin|%d|%s|/", len(data), hash.String()), t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	if e = cl.Start(); e != nil {
		t.Fatal(e)
	}
	if e = cl.Connect(server.Addr().String()); e != nil {
		t.Fatal(e)
	}
	for !h.IsFinished() && time.Since(start) < 9*time.Second {
		time.Sleep(5 * time.Millisecond)
	}
	got, _ := os.ReadFile(path)
	ok := h.IsFinished() && bytes.Equal(data, got)
	fmt.Printf("ED %s search=%d first=%d elapsed=%d ok=%t sent=%d queries=%d dials=%d\n", mode, search.Load(), first.Load(), time.Since(start).Milliseconds(), ok, byteCount.Load(), lookups.Load(), attempts.Load())
	if mode == "drop" && attempts.Load() != 2 {
		t.Error("expected one reconnect")
	}
	if byteCount.Load() != int64(len(data)) {
		t.Error("unexpected payload volume")
	}
	if !ok {
		t.Errorf("incomplete %+v", h.Discovery())
	}
}
