package torrent

import (
	"bytes"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/anacrolix/dht/v2"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

type probeDiscovery struct {
	DhtServer
	initial, replacement int
	lookups              atomic.Int32
}

func (p *probeDiscovery) Ping(*net.UDPAddr) {}
func probeList(port int) chan dht.PeersValues {
	ch := make(chan dht.PeersValues, 1)
	ch <- dht.PeersValues{Peers: []dht.Peer{{IP: net.IPv4(127, 0, 0, 1), Port: port}}}
	return ch
}
func (p *probeDiscovery) Announce(_ [20]byte, _ int, _ bool) (DhtAnnounce, error) {
	ch := probeList(p.initial)
	time.AfterFunc(300*time.Millisecond, func() { close(ch) })
	return emptyTraversal{ch}, nil
}
func (p *probeDiscovery) LookupTorrentPeers(_ [20]byte) (DhtAnnounce, error) {
	p.lookups.Add(1)
	ch := probeList(p.replacement)
	close(ch)
	return emptyTraversal{ch}, nil
}

// TestSwarmProbe uses a scripted DHT response and real TCP peer sessions.
// The relay delays the downstream stream by 100 ms without throttling writes.
// Run each mode in a fresh process to isolate the clients and their state.
func TestSwarmProbe(t *testing.T) {
	mode := os.Getenv("BT_PROBE")
	switch mode {
	case "normal", "mixed", "magnet", "drop":
	case "":
		t.Skip("opt-in loopback probe")
	default:
		t.Fatal("unknown BT_PROBE mode")
	}
	seed, down := t.TempDir(), t.TempDir()
	data := make([]byte, 16<<20)
	for i := range data {
		data[i] = byte(i*131 + i/509)
	}
	path := filepath.Join(seed, "probe.bin")
	if err := os.WriteFile(path, data, 0600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 256 << 10}
	if err := info.BuildFromFilePath(path); err != nil {
		t.Fatal(err)
	}
	raw, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := metainfo.MetaInfo{InfoBytes: raw}
	client := func(dir string, seed bool) *Client {
		cfg := NewDefaultClientConfig()
		cfg.NoDHT = true
		cfg.DisableTrackers = true
		cfg.DisablePEX = true
		cfg.NoDefaultPortForwarding = true
		cfg.DisableIPv6 = true
		cfg.DisableUTP = true
		cfg.SetListenAddr("127.0.0.1:0")
		cfg.HeaderObfuscationPolicy = HeaderObfuscationPolicy{RequirePreferred: true}
		cfg.DataDir = dir
		cfg.Seed = seed
		cl, e := NewClient(cfg)
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { cl.Close() })
		return cl
	}
	src := client(seed, true)
	st, err := src.AddTorrent(&mi)
	if err != nil {
		t.Fatal(err)
	}
	if err = st.VerifyData(); err != nil {
		t.Fatal(err)
	}
	listen := func() net.Listener {
		l, e := net.Listen("tcp4", "127.0.0.1:0")
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { l.Close() })
		return l
	}
	bad, relay := listen(), listen()
	var empty, opens, wire atomic.Int64
	go func() {
		c, e := bad.Accept()
		if e != nil {
			return
		}
		defer c.Close()
		b := make([]byte, 68)
		if _, e = io.ReadFull(c, b); e != nil {
			return
		}
		clear(b[20:28])
		copy(b[48:], []byte("-ZZ0001-000000000000"))
		// A valid peer without BEP 10 and with an empty bitfield.
		if _, e = c.Write(append(b, 0, 0, 0, 9, 5, 0, 0, 0, 0, 0, 0, 0, 0)); e != nil {
			return
		}
		empty.Add(1)
		io.Copy(io.Discard, c)
	}()
	go func() {
		for {
			c, e := relay.Accept()
			if e != nil {
				return
			}
			num := opens.Add(1)
			go func() {
				defer c.Close()
				s, e := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", src.LocalPort()))
				if e != nil {
					return
				}
				defer s.Close()
				go func() { io.Copy(s, c); s.Close() }()
				type part struct {
					due time.Time
					b   []byte
				}
				q := make(chan part, 256)
				stop := make(chan struct{})
				defer close(stop)
				go func() {
					defer close(q)
					for {
						b := make([]byte, 64<<10)
						n, e := s.Read(b)
						if n > 0 {
							select {
							case q <- part{time.Now().Add(100 * time.Millisecond), b[:n]}:
							case <-stop:
								return
							}
						}
						if e != nil {
							return
						}
					}
				}()
				for x := range q {
					time.Sleep(time.Until(x.due))
					if _, e = c.Write(x.b); e != nil {
						return
					}
					if wire.Add(int64(len(x.b))) > 3<<20 && num == 1 && mode == "drop" {
						return
					}
				}
			}()
		}
	}()
	cl := client(down, false)
	p := &probeDiscovery{initial: bad.Addr().(*net.TCPAddr).Port, replacement: relay.Addr().(*net.TCPAddr).Port}
	if mode == "normal" {
		p.initial = p.replacement
	}
	cl.AddDhtServer(p)
	start := time.Now()
	var tr *Torrent
	if mode == "magnet" {
		tr, err = cl.AddMagnet("magnet:?xt=urn:btih:" + mi.HashInfoBytes().HexString())
	} else {
		tr, err = cl.AddTorrent(&mi)
	}
	if err != nil {
		t.Fatal(err)
	}
	if mode == "mixed" || mode == "drop" {
		time.Sleep(150 * time.Millisecond)
		tr.AddPeers([]PeerInfo{{Addr: relay.Addr(), Source: PeerSourceTracker}})
	}
	var first time.Duration
	for time.Since(start) < 12*time.Second {
		if tr.Info() != nil {
			tr.DownloadAll()
			break
		}
		time.Sleep(time.Millisecond * 5)
	}
	for time.Since(start) < 12*time.Second && !tr.Complete().Bool() {
		if first == 0 && tr.BytesCompleted() > 0 {
			first = time.Since(start)
		}
		time.Sleep(5 * time.Millisecond)
	}
	got, _ := os.ReadFile(filepath.Join(down, "probe.bin"))
	ok := tr.Complete().Bool() && bytes.Equal(got, data)
	fmt.Printf("BT %s first=%d elapsed=%d ok=%t sent=%d lookups=%d empty=%d opens=%d\n", mode, first.Milliseconds(), time.Since(start).Milliseconds(), ok, wire.Load(), p.lookups.Load(), empty.Load(), opens.Load())
	if mode != "normal" && empty.Load() != 1 {
		t.Error("missing empty peer")
	}
	if mode == "magnet" && p.lookups.Load() != 1 {
		t.Error("expected one replacement lookup")
	}
	if mode == "drop" && opens.Load() != 2 {
		t.Error("expected one reconnect")
	}
	if !ok {
		t.Errorf("incomplete: bytes=%d conns=%d", tr.BytesCompleted(), len(tr.PeerConns()))
	}
}
func (p *probeDiscovery) Addr() net.Addr { return &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0} }
