//go:build darwin && cgo && !ios && !iossimulator

package base

/*
#cgo LDFLAGS: -framework CoreFoundation -framework CFNetwork
#include <stdlib.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CFNetwork/CFProxySupport.h>

static int proxyInt(CFDictionaryRef settings, CFStringRef key) {
	CFTypeRef value = CFDictionaryGetValue(settings, key);
	if (!value) return 0;
	if (CFGetTypeID(value) == CFBooleanGetTypeID()) return CFBooleanGetValue(value);
	if (CFGetTypeID(value) != CFNumberGetTypeID()) return 0;
	int number = 0;
	return CFNumberGetValue(value, kCFNumberIntType, &number) ? number : 0;
}

static char *proxyString(CFStringRef value) {
	if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return NULL;
	CFIndex bytes = CFStringGetMaximumSizeForEncoding(CFStringGetLength(value), kCFStringEncodingUTF8) + 1;
	char *text = malloc(bytes);
	if (text && !CFStringGetCString(value, text, bytes, kCFStringEncodingUTF8)) {
		free(text);
		return NULL;
	}
	return text;
}

typedef struct {
	char *host;
	int port;
	char *exceptions;
	int excludeSimple;
} SOCKSSettings;

static SOCKSSettings copySOCKSOnlySettings(void) {
	SOCKSSettings result = {0};
	CFDictionaryRef settings = CFNetworkCopySystemProxySettings();
	if (!settings) return result;

	// Retain the existing HTTP and automatic proxy selection when enabled.
	if (proxyInt(settings, kCFNetworkProxiesSOCKSEnable) &&
		!proxyInt(settings, kCFNetworkProxiesHTTPEnable) &&
		!proxyInt(settings, kCFNetworkProxiesHTTPSEnable) &&
		!proxyInt(settings, kCFNetworkProxiesProxyAutoConfigEnable) &&
		!proxyInt(settings, kCFNetworkProxiesProxyAutoDiscoveryEnable)) {
		result.port = proxyInt(settings, kCFNetworkProxiesSOCKSPort);
		if (result.port > 0 && result.port <= 65535) {
			result.host = proxyString(CFDictionaryGetValue(settings, kCFNetworkProxiesSOCKSProxy));
			result.excludeSimple = proxyInt(settings, kCFNetworkProxiesExcludeSimpleHostnames);
			CFArrayRef exceptions = CFDictionaryGetValue(settings, kCFNetworkProxiesExceptionsList);
			if (exceptions && CFGetTypeID(exceptions) == CFArrayGetTypeID()) {
				CFMutableStringRef joined = CFStringCreateMutable(NULL, 0);
				if (joined) {
					for (CFIndex i = 0; i < CFArrayGetCount(exceptions); i++) {
						CFStringRef item = CFArrayGetValueAtIndex(exceptions, i);
						if (CFGetTypeID(item) != CFStringGetTypeID()) continue;
						if (CFStringGetLength(joined)) CFStringAppend(joined, CFSTR(","));
						CFStringAppend(joined, item);
					}
					result.exceptions = proxyString(joined);
					CFRelease(joined);
				}
			}
		}
	}
	CFRelease(settings);
	return result;
}
*/
import "C"

import (
	"strconv"
	"strings"
	"unsafe"
)

func readPlatformSOCKSSettings() systemSOCKSSettings {
	conf := C.copySOCKSOnlySettings()
	defer C.free(unsafe.Pointer(conf.host))
	defer C.free(unsafe.Pointer(conf.exceptions))
	return systemSOCKSSettings{
		host:                   strings.Trim(strings.TrimSpace(C.GoString(conf.host)), "[]"),
		port:                   strconv.Itoa(int(conf.port)),
		exceptions:             C.GoString(conf.exceptions),
		excludeSimpleHostnames: conf.excludeSimple != 0,
	}
}
