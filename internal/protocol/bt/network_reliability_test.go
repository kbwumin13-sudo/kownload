package bt

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
	trackerUDP "github.com/anacrolix/torrent/tracker/udp"
)

func TestBTNetworkTransportMatrix(t *testing.T) {
	seedDir := t.TempDir()
	payload := bytes.Repeat([]byte("kownload loopback transport fixture\n"), 2301)
	path := filepath.Join(seedDir, "payload.bin")
	if err := os.WriteFile(path, payload, 0o600); err != nil {
		t.Fatal(err)
	}
	info := metainfo.Info{PieceLength: 16 << 10}
	if err := info.BuildFromFilePath(path); err != nil {
		t.Fatal(err)
	}
	infoBytes, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	meta := &metainfo.MetaInfo{InfoBytes: infoBytes}

	for _, test := range []struct {
		name, network string
		viaTracker    bool
	}{
		{name: "tcp_only", network: "tcp"},
		{name: "utp_only", network: "udp"},
		{name: "udp_tracker_then_tcp", network: "tcp", viaTracker: true},
	} {
		t.Run(test.name, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
			defer cancel()
			seeder := newLoopbackTransportClient(t, seedDir, test.network, true, false)
			seed, err := seeder.AddTorrent(meta)
			if err != nil {
				t.Fatal(err)
			}
			if err := seed.VerifyDataContext(ctx); err != nil {
				t.Fatal(err)
			}
			if missing := seed.BytesMissing(); missing != 0 {
				t.Fatalf("fixture seeder is missing %d bytes", missing)
			}

			magnet := meta.Magnet(nil, &info)
			var announces *atomic.Int32
			if test.viaTracker {
				var trackerURL string
				trackerURL, announces = startLoopbackUDPTracker(t, meta.HashInfoBytes(), uint16(seeder.LocalPort()))
				magnet.Trackers = []string{trackerURL}
			}
			output := t.TempDir()
			leecher := newLoopbackTransportClient(t, output, test.network, false, test.viaTracker)
			leech, err := leecher.AddMagnet(magnet.String())
			if err != nil {
				t.Fatal(err)
			}
			if !test.viaTracker && leech.AddClientPeer(seeder) == 0 {
				t.Fatal("seeder could not be added as a loopback peer")
			}
			select {
			case <-leech.GotInfo():
			case <-ctx.Done():
				t.Fatal("loopback peer did not supply the magnet metadata")
			}
			if !bytes.Equal(leech.Metainfo().InfoBytes, infoBytes) {
				t.Fatal("peer returned different metainfo")
			}
			if announces != nil && announces.Load() == 0 {
				t.Fatal("no valid UDP announce received")
			}
			peers := leech.PeerConns()
			if len(peers) != 1 {
				t.Fatalf("expected a single peer over %s, got %d peers", test.network, len(peers))
			}
			if !strings.HasPrefix(peers[0].Network, test.network) {
				t.Fatalf("peer transport = %q, want %s", peers[0].Network, test.network)
			}

			leech.DownloadAll()
			select {
			case <-leech.Complete().On():
			case <-ctx.Done():
				t.Fatalf("peer transfer did not complete, missing %d of %d bytes", leech.BytesMissing(), len(payload))
			}
			got, err := os.ReadFile(filepath.Join(output, "payload.bin"))
			if err != nil || !bytes.Equal(got, payload) {
				t.Fatalf("peer transfer returned %d of %d expected bytes: %v", len(got), len(payload), err)
			}
		})
	}
}

func newLoopbackTransportClient(t *testing.T, dir, network string, seed, useTrackers bool) *torrent.Client {
	t.Helper()
	cfg := torrent.NewDefaultClientConfig()
	LoopbackConfig(cfg, dir)
	cfg.DisableTCP = network != "tcp"
	cfg.DisableUTP = network != "udp"
	cfg.DisableTrackers = !useTrackers
	cfg.Seed = seed
	client, err := torrent.NewClient(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	if addrs := client.ListenAddrs(); len(addrs) != 1 || !strings.HasPrefix(addrs[0].Network(), network) {
		t.Fatalf("expected exactly one %s loopback listener, got %v", network, addrs)
	}
	return client
}

// This fixture only answers the BEP 15 connect and announce for the one torrent.
func startLoopbackUDPTracker(t *testing.T, hash metainfo.Hash, seederPort uint16) (string, *atomic.Int32) {
	t.Helper()
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	const connectionID = 1
	var announces atomic.Int32
	done := make(chan struct{})
	go func() {
		defer close(done)
		var packet [1500]byte
		for {
			n, addr, err := conn.ReadFromUDP(packet[:])
			if err != nil {
				return
			}
			var request trackerUDP.RequestHeader
			remaining := bytes.NewReader(packet[:n])
			if err := trackerUDP.Read(remaining, &request); err != nil {
				continue
			}
			response := binary.BigEndian.AppendUint32(nil, uint32(request.Action))
			response = binary.BigEndian.AppendUint32(response, uint32(request.TransactionId))
			switch {
			case request.Action == trackerUDP.ActionConnect && request.ConnectionId == trackerUDP.ConnectRequestConnectionId:
				response = binary.BigEndian.AppendUint64(response, connectionID)
			case request.Action == trackerUDP.ActionAnnounce && request.ConnectionId == connectionID && remaining.Len() >= 20 && bytes.Equal(packet[16:36], hash[:]):
				announces.Add(1)
				response = binary.BigEndian.AppendUint32(response, 60) // interval
				response = binary.BigEndian.AppendUint32(response, 0)  // leechers
				response = binary.BigEndian.AppendUint32(response, 1)  // seeders
				response = append(response, 127, 0, 0, 1)
				response = binary.BigEndian.AppendUint16(response, seederPort)
			default:
				continue
			}
			if _, err := conn.WriteToUDP(response, addr); err != nil {
				return
			}
		}
	}()
	t.Cleanup(func() {
		_ = conn.Close()
		<-done
	})
	return fmt.Sprintf("udp://%s/announce", conn.LocalAddr()), &announces
}
