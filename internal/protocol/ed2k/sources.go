package ed2k

import (
	"net/netip"
	"strings"

	"github.com/monkeyWie/goed2k/protocol"
)

// A file link may include |sources,ip:port,...| after the hash or the
// first terminator. Import only bounded literal IPv4 endpoints. A link
// alone must not opt into local network access.
func linkSources(raw string, cfg *config) []protocol.Endpoint {
	var out []protocol.Endpoint
	seen := map[netip.AddrPort]bool{}
	local := map[netip.Addr]bool{}
	if cfg != nil {
		for _, entry := range splitCommaList(cfg.ServerAddr) {
			if hp, err := netip.ParseAddrPort(entry); err == nil && hp.Addr().IsPrivate() {
				local[hp.Addr()] = true
			}
		}
	}
	parts := strings.Split(raw, "|")
	if len(parts) < 6 {
		return nil
	}
	for _, field := range parts[5:] {
		if len(field) > 4096 || len(field) < 9 || !strings.EqualFold(field[:8], "sources,") {
			continue
		}
		for _, source := range strings.Split(field[8:], ",") {
			hp, err := netip.ParseAddrPort(strings.TrimSpace(source))
			if err != nil || hp.Port() == 0 || seen[hp] {
				continue
			}
			ip := hp.Addr()
			if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() && !local[ip] || ip.As4()[0] == 0 || ip.As4()[0] >= 240 || ip.As4()[3] == 255 {
				continue
			}
			ep, err := protocol.EndpointFromString(ip.String(), int(hp.Port()))
			if err != nil {
				continue
			}
			seen[hp] = true
			out = append(out, ep)
			if len(out) == 8 {
				return out
			}
		}
	}
	return out
}
