package qbtrial

import (
	"bytes"
	"context"
	"errors"
	"net/url"
	"time"

	"github.com/anacrolix/torrent/metainfo"
)

// Rebuild a single-file transfer at most twice per session. Require
// fresh payload between attempts. Never discard files, change the save path or skip hash checks.
type recovery struct {
	high        int64
	changed     time.Time
	attempts    int
	lastAttempt int64
	stopping    time.Time
	reloading   time.Time
}

func (r *recovery) due(j *job, now time.Time) bool {
	if j.Completed > r.high {
		r.high = j.Completed
		r.changed = now
		return false
	}
	if r.attempts >= 2 || r.high-r.lastAttempt < 512<<10 || j.Completed != r.high || j.Remaining <= 0 ||
		(j.State != "downloading" && j.State != "stalledDL" && j.State != "forcedDL") || j.Seeds+j.Leech > 1 || j.UploadRate > 0 {
		return false
	}
	delay := 2 * time.Second
	if j.Seeds+j.Leech == 1 {
		delay = 23 * time.Second
	}
	return now.Sub(r.changed) >= delay
}

func (f *Fetcher) recover(ctx context.Context, j *job, now time.Time) error {
	r := &f.recovery
	if !r.reloading.IsZero() {
		if now.Sub(r.reloading) > 12*time.Second {
			return errors.New("qBittorrent reload timeout")
		}
		if j.State == "stoppedDL" {
			if err := f.s.action(ctx, "start", nil); err != nil {
				return err
			}
			r.reloading = time.Time{}
		}
		return nil
	}
	if !r.stopping.IsZero() {
		if j.State == "stoppedDL" {
			r.stopping = time.Time{}
			if j.Completed != r.high || j.Remaining <= 0 {
				return f.s.action(ctx, "start", nil)
			}
			// Only reuse the identical, already validated torrent bytes. No data is
			// copied across clients, and no magnet is exported to another tracker.
			if err := f.s.action(ctx, "delete", url.Values{"deleteFiles": {"false"}}); err != nil {
				return err
			}
			for range 30 {
				current, err := f.s.current(ctx)
				if err != nil {
					return err
				}
				if current == nil {
					if err := f.s.add(ctx, "", f.sourceBytes); err != nil {
						return err
					}
					r.reloading = time.Now()
					return nil
				}
				time.Sleep(50 * time.Millisecond)
			}
			return errors.New("qBittorrent could not release old job")
		}
		if now.Sub(r.stopping) > 8*time.Second {
			return errors.New("qBittorrent recovery stop not acknowledged")
		}
		return nil
	}
	if len(f.files) != 1 || !r.due(j, now) {
		return nil
	}
	if len(f.sourceBytes) == 0 {
		// An export is untrusted. Keep only the matching info dictionary and
		// trackers already present in the approved public test magnet.
		var data []byte
		if f.s.call(ctx, "export?hash="+f.s.Hash, nil, "", &data) == nil {
			f.sourceBytes = validatedExport(f.meta.Req.URL, data)
		}
		if len(f.sourceBytes) == 0 {
			r.attempts = 2
			return nil
		}
	}
	if err := f.s.action(ctx, "stop", nil); err != nil {
		return err
	}
	r.attempts++
	r.lastAttempt = r.high
	r.stopping = now
	return nil
}

func validatedExport(uri string, data []byte) []byte {
	magnet, err := metainfo.ParseMagnetV2Uri(uri)
	if err != nil || !magnet.InfoHash.Ok || magnet.V2InfoHash.Ok || len(magnet.Params) != 0 {
		return nil
	}
	mi, err := metainfo.Load(bytes.NewReader(data))
	if err != nil || mi.HashInfoBytes() != magnet.InfoHash.Value {
		return nil
	}
	info, err := mi.UnmarshalInfo()
	if err != nil || info.HasV2() || !info.HasV1() || info.Private != nil && *info.Private {
		return nil
	}
	clean := metainfo.MetaInfo{InfoBytes: mi.InfoBytes}
	if len(magnet.Trackers) > 0 {
		clean.Announce = magnet.Trackers[0]
		clean.AnnounceList = metainfo.AnnounceList{magnet.Trackers}
	}
	var buf bytes.Buffer
	if clean.Write(&buf) != nil {
		return nil
	}
	return buf.Bytes()
}
