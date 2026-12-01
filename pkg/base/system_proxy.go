package base

import (
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strings"
	"time"

	"github.com/mattn/go-ieproxy"
	"golang.org/x/net/http/httpproxy"
)

type systemProxyRoute struct {
	handler    func(*http.Request) (*url.URL, error)
	snapshotID string
	poolID     string
	frozen     bool
}

type systemSOCKSSettings struct {
	host, port             string
	exceptions             string
	excludeSimpleHostnames bool
}

// Cache one routing policy across parallel connects. Explicit environment
// changes bypass the cache immediately, and system changes are polled.
const systemProxyRefreshInterval = time.Second

var cachedSystemRoute struct {
	env     httpproxy.Config
	route   systemProxyRoute
	expires time.Time
}

func currentSystemProxyRoute() systemProxyRoute {
	env := *httpproxy.FromEnvironment()
	prcLock.Lock()
	defer prcLock.Unlock()

	now := time.Now()
	if env == cachedSystemRoute.env && now.Before(cachedSystemRoute.expires) {
		return cachedSystemRoute.route
	}
	route := loadSystemProxyRoute(env, readPlatformSOCKSSettings, ieproxy.ReloadConf, ieproxy.GetProxyFunc)
	cachedSystemRoute.env = env
	cachedSystemRoute.route = route
	cachedSystemRoute.expires = time.Now().Add(systemProxyRefreshInterval)
	return route
}

func loadSystemProxyRoute(
	env httpproxy.Config,
	socks func() systemSOCKSSettings,
	legacy func() ieproxy.ProxyConf,
	pac func() func(*http.Request) (*url.URL, error),
) systemProxyRoute {
	if env.HTTPProxy != "" || env.HTTPSProxy != "" {
		handler, id, _ := frozenProxyConfig("environment", env)
		return frozenSystemProxyRoute(handler, id)
	}
	if settings := socks(); settings.host != "" {
		return socksSystemProxyRoute(settings, env.NoProxy)
	}
	conf := legacy()
	handler, id, frozen := captureSystemProxySnapshot(conf, env)
	if frozen {
		return frozenSystemProxyRoute(handler, id)
	}
	return systemProxyRoute{
		handler: ownProxyURLs(pac()),
		poolID:  systemProxyPolicyID(conf),
	}
}

func frozenSystemProxyRoute(handler func(*http.Request) (*url.URL, error), id string) systemProxyRoute {
	return systemProxyRoute{handler: handler, snapshotID: id, poolID: "system:" + policyDigest(id), frozen: true}
}

func socksSystemProxyRoute(settings systemSOCKSSettings, envBypass string) systemProxyRoute {
	endpoint := url.URL{Scheme: "socks5", Host: net.JoinHostPort(settings.host, settings.port)}
	config := httpproxy.Config{
		HTTPProxy:  endpoint.String(),
		HTTPSProxy: endpoint.String(),
		NoProxy:    strings.Trim(strings.Join([]string{normalizeSystemProxyExceptions(settings.exceptions), envBypass}, ","), ","),
	}
	selectProxy := config.ProxyFunc()
	handler := ownProxyURLs(func(req *http.Request) (*url.URL, error) {
		if settings.excludeSimpleHostnames {
			host := req.URL.Hostname()
			if !strings.Contains(host, ".") && !strings.Contains(host, ":") {
				return nil, nil
			}
		}
		return selectProxy(req.URL)
	})
	return frozenSystemProxyRoute(handler, proxySnapshotID(struct {
		Kind          string
		Config        httpproxy.Config
		ExcludeSimple bool
	}{"system-socks", config, settings.excludeSimpleHostnames}))
}

func normalizeSystemProxyExceptions(exceptions string) string {
	items := strings.Split(exceptions, ",")
	for i, item := range items {
		host, bits, found := strings.Cut(strings.TrimSpace(item), "/")
		if !found || strings.Contains(host, ":") {
			continue
		}
		dots := strings.Count(host, ".")
		if dots >= 3 {
			continue
		}
		// macOS can store an IPv4 prefix with omitted octets, such as 169.254/16.
		prefix := host + strings.Repeat(".0", 3-dots) + "/" + bits
		if parsed, err := netip.ParsePrefix(prefix); err == nil {
			items[i] = parsed.Masked().String()
		}
	}
	return strings.Join(items, ",")
}
