package bt

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net"
	"sync"
	"syscall"

	model "github.com/GopeedLab/gopeed/pkg/protocol/bt"
	"github.com/anacrolix/torrent/metainfo"
)

// The pinned native dispatcher emits a structured "announced" result for
// HTTP and UDP trackers. Subscribe only to loggers already bound to a torrent.
// The snapshot contains no tracker URLs, infohashes, peer addresses or raw errors.
type trackerLog struct {
	slog.Handler
	active  *sync.Map
	attempt *trackerCounters
}

type trackerCounters struct {
	mu   sync.Mutex
	data model.TrackerAnnounces
}

func (c *trackerCounters) snapshot() model.TrackerAnnounces {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.data
}

func (h trackerLog) WithAttrs(attrs []slog.Attr) slog.Handler {
	h.Handler = h.Handler.WithAttrs(attrs)
	for _, a := range attrs {
		if a.Key == "short infohash" {
			if hash, ok := a.Value.Any().(metainfo.Hash); ok {
				if counters, ok := h.active.Load(hash); ok {
					h.attempt = counters.(*trackerCounters)
				}
			}
		}
	}
	return h
}

func (h trackerLog) WithGroup(name string) slog.Handler {
	h.Handler = h.Handler.WithGroup(name)
	return h
}

func (h trackerLog) Enabled(ctx context.Context, level slog.Level) bool {
	return h.attempt != nil || h.Handler.Enabled(ctx, level)
}

func (h trackerLog) Handle(ctx context.Context, r slog.Record) error {
	if h.attempt != nil && r.Message == "announced" {
		r.Attrs(func(a slog.Attr) bool {
			if a.Key != "err" {
				return true
			}
			c := h.attempt
			c.mu.Lock()
			defer c.mu.Unlock()
			if a.Value.Any() == nil {
				c.data.Succeeded++
			} else {
				err, _ := a.Value.Any().(error)
				c.data.Failed++
				c.data.LastFailure = trackerFailure(err)
			}
			return false
		})
	}
	if h.Handler.Enabled(ctx, r.Level) {
		return h.Handler.Handle(ctx, r)
	}
	return nil
}

func trackerFailure(err error) string {
	var dns *net.DNSError
	var network net.Error
	switch {
	case errors.As(err, &dns):
		return "dns"
	case errors.As(err, &network) && network.Timeout():
		return "timeout"
	case errors.Is(err, syscall.ECONNREFUSED):
		return "refused"
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF), errors.Is(err, syscall.ECONNRESET):
		return "closed"
	default:
		return "other"
	}
}
