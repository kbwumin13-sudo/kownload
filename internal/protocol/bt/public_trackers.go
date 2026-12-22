package bt

import (
	"errors"
	"net/url"
	"slices"
	"strings"
)

// Only plain, already configured HTTPS announce endpoints can be offered
// before metadata. Never move a passkey, query or nonstandard port forward.
func standardHTTPS(tier []string) bool {
	if len(tier) != 1 {
		return false
	}
	u, err := url.Parse(tier[0])
	return err == nil && u.Scheme == "https" && u.User == nil && u.Hostname() != "" &&
		(u.Port() == "" || u.Port() == "443") && u.EscapedPath() == "/announce" &&
		!u.ForceQuery && u.RawQuery == "" && !strings.Contains(tier[0], "#")
}

// Subscriptions may start with hundreds of UDP endpoints. Mix the first
// window, retaining at least half the slots for the other transports and
// preserving the relative order in each group. Each external tier is a singleton.
func mixTrackerTransports(tiers [][]string) [][]string {
	// Four of the dispatcher's 32 slots are reserved for other tasks.
	const window = 28
	if len(tiers) <= window || slices.ContainsFunc(tiers[:window], standardHTTPS) {
		return tiers
	}
	const limit = window / 2
	var https, rest [][]string
	for _, tier := range tiers {
		if len(https) < limit && standardHTTPS(tier) {
			https = append(https, tier)
		} else {
			rest = append(rest, tier)
		}
	}
	if len(https) == 0 {
		return tiers
	}
	out := make([][]string, 0, len(tiers))
	for _, tier := range https {
		out = append(out, tier)
		if len(rest) > 0 {
			out = append(out, rest[0])
			rest = rest[1:]
		}
	}
	return append(out, rest...)
}

func publicTrackerChoices(tiers [][]string) (out [][]string) {
	for _, tier := range tiers {
		if standardHTTPS(tier) {
			out = append(out, tier)
			if len(out) == 32 {
				break
			}
		}
	}
	return
}

// Called only after local confirmation. Neither the original magnet nor the
// policy of the next task or restart is changed.
func (f *Fetcher) TryPublicTrackers() error {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	t := f.heldTorrent
	if t == nil || f.torrentDropCtx.Err() != nil || f.torrentReady.Load() || f.publicSearch || f.discoveryQueued.Load() {
		return ErrNotWaiting
	}
	choices := f.publicTrackers
	if len(choices) == 0 {
		return errors.New("没有可补充的 HTTPS Tracker")
	}
	lock.Lock()
	defer lock.Unlock()
	if ref := torrentRefs[t]; ref == nil || ref.count != 1 {
		return errors.New("请先关闭同一资源的其他预览")
	}
	if !t.TryMetadataTrackers(choices) {
		return ErrNotWaiting
	}
	f.publicTrackers = nil
	f.publicSearch = true
	return nil
}
