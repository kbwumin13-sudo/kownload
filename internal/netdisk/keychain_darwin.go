//go:build darwin && cgo

package netdisk

/*
#cgo LDFLAGS: -framework Security -framework CoreFoundation
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdlib.h>
#include <string.h>

static CFStringRef kownloadCFString(const char *s) {
	if (!s) return NULL;
	return CFStringCreateWithCString(kCFAllocatorDefault, s, kCFStringEncodingUTF8);
}

static OSStatus kownloadKeychainPut(const char *service, const char *account, const char *label, const void *data, int dataLen) {
	CFStringRef cfService = kownloadCFString(service);
	CFStringRef cfAccount = kownloadCFString(account);
	CFStringRef cfLabel = kownloadCFString(label);
	CFDataRef cfData = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)data, (CFIndex)dataLen);
	if (!cfService || !cfAccount || !cfLabel || !cfData) {
		if (cfService) CFRelease(cfService);
		if (cfAccount) CFRelease(cfAccount);
		if (cfLabel) CFRelease(cfLabel);
		if (cfData) CFRelease(cfData);
		return errSecAllocate;
	}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	Boolean prevAllowed = true;
	Boolean havePrev = (SecKeychainGetUserInteractionAllowed(&prevAllowed) == errSecSuccess);
	SecKeychainSetUserInteractionAllowed(false);

	// Check whether an existing item is readable by this binary's ACL. After an
	// ad-hoc build upgrade the binary CDHash changes; SecItemUpdate would succeed
	// without refreshing the ACL, leaving subsequent Get calls denied. Delete and
	// recreate when the existing item is inaccessible to this binary.
	CFMutableDictionaryRef query = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
	CFDictionarySetValue(query, kSecAttrService, cfService);
	CFDictionarySetValue(query, kSecAttrAccount, cfAccount);

	CFMutableDictionaryRef probe = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, query);
	CFDictionarySetValue(probe, kSecReturnData, kCFBooleanTrue);
	CFDictionarySetValue(probe, kSecMatchLimit, kSecMatchLimitOne);
	CFTypeRef probeResult = NULL;
	OSStatus probeStatus = SecItemCopyMatching(probe, &probeResult);
	if (probeResult != NULL) {
		CFRelease(probeResult);
	}
	CFRelease(probe);

	OSStatus status = errSecItemNotFound;
	if (probeStatus == errSecSuccess) {
		CFMutableDictionaryRef attrs = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
		CFDictionarySetValue(attrs, kSecValueData, cfData);
		CFDictionarySetValue(attrs, kSecAttrLabel, cfLabel);
		status = SecItemUpdate(query, attrs);
		CFRelease(attrs);
	} else if (probeStatus != errSecItemNotFound) {
		status = probeStatus;
	}
	CFRelease(query);

	if (status == errSecItemNotFound) {
		CFMutableDictionaryRef add = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
		CFDictionarySetValue(add, kSecClass, kSecClassGenericPassword);
		CFDictionarySetValue(add, kSecAttrService, cfService);
		CFDictionarySetValue(add, kSecAttrAccount, cfAccount);
		CFDictionarySetValue(add, kSecAttrLabel, cfLabel);
		CFDictionarySetValue(add, kSecAttrAccessible, kSecAttrAccessibleAfterFirstUnlock);
		CFDictionarySetValue(add, kSecValueData, cfData);
		status = SecItemAdd(add, NULL);
		CFRelease(add);
	}

	if (havePrev) {
		SecKeychainSetUserInteractionAllowed(prevAllowed);
	}
#pragma clang diagnostic pop

	CFRelease(cfService);
	CFRelease(cfAccount);
	CFRelease(cfLabel);
	CFRelease(cfData);
	return status;
}

static OSStatus kownloadKeychainGet(const char *service, const char *account, void **outData, int *outLen) {
	*outData = NULL;
	*outLen = 0;
	CFStringRef cfService = kownloadCFString(service);
	CFStringRef cfAccount = kownloadCFString(account);
	if (!cfService || !cfAccount) {
		if (cfService) CFRelease(cfService);
		if (cfAccount) CFRelease(cfAccount);
		return errSecAllocate;
	}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	Boolean prevAllowed = true;
	Boolean havePrev = (SecKeychainGetUserInteractionAllowed(&prevAllowed) == errSecSuccess);
	SecKeychainSetUserInteractionAllowed(false);

	CFMutableDictionaryRef query = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
	CFDictionarySetValue(query, kSecAttrService, cfService);
	CFDictionarySetValue(query, kSecAttrAccount, cfAccount);
	CFDictionarySetValue(query, kSecReturnData, kCFBooleanTrue);
	CFDictionarySetValue(query, kSecMatchLimit, kSecMatchLimitOne);

	CFTypeRef result = NULL;
	OSStatus status = SecItemCopyMatching(query, &result);
	CFRelease(query);

	if (havePrev) {
		SecKeychainSetUserInteractionAllowed(prevAllowed);
	}
#pragma clang diagnostic pop

	CFRelease(cfService);
	CFRelease(cfAccount);

	if (status == errSecSuccess && result != NULL) {
		if (CFGetTypeID(result) == CFDataGetTypeID()) {
			CFDataRef data = (CFDataRef)result;
			CFIndex len = CFDataGetLength(data);
			if (len > 0) {
				void *buf = malloc((size_t)len);
				if (!buf) {
					CFRelease(result);
					return errSecAllocate;
				}
				memcpy(buf, CFDataGetBytePtr(data), (size_t)len);
				*outData = buf;
				*outLen = (int)len;
			}
		} else {
			status = errSecDecode;
		}
		CFRelease(result);
	}
	return status;
}

static OSStatus kownloadKeychainDelete(const char *service, const char *account) {
	CFStringRef cfService = kownloadCFString(service);
	CFStringRef cfAccount = kownloadCFString(account);
	if (!cfService || !cfAccount) {
		if (cfService) CFRelease(cfService);
		if (cfAccount) CFRelease(cfAccount);
		return errSecAllocate;
	}

	CFMutableDictionaryRef query = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
	CFDictionarySetValue(query, kSecAttrService, cfService);
	CFDictionarySetValue(query, kSecAttrAccount, cfAccount);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	Boolean prevAllowed = true;
	Boolean havePrev = (SecKeychainGetUserInteractionAllowed(&prevAllowed) == errSecSuccess);
	SecKeychainSetUserInteractionAllowed(false);
	OSStatus status = SecItemDelete(query);
	if (havePrev) {
		SecKeychainSetUserInteractionAllowed(prevAllowed);
	}
#pragma clang diagnostic pop
	CFRelease(query);
	CFRelease(cfService);
	CFRelease(cfAccount);
	return status;
}
*/
import "C"

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"unsafe"
)

const keychainServicePrefix = "io.github.kbwumin13-sudo.kownload.netdisk.v1."

// darwinKeychainMu serializes Keychain calls around the process-wide
// SecKeychainSetUserInteractionAllowed flag.
var darwinKeychainMu sync.Mutex

type DarwinKeychainStore struct {
	service string
}

// NewPlatformSecretStore scopes Keychain entries to the logical dataset ID so
// production and isolated preview domains never share or overwrite credentials.
func NewPlatformSecretStore(datasetID string) SecretStore {
	id := strings.TrimSpace(datasetID)
	if id == "" {
		return nil
	}
	return &DarwinKeychainStore{service: keychainServicePrefix + id}
}

func newDarwinKeychainStoreWithService(service string) *DarwinKeychainStore {
	return &DarwinKeychainStore{service: service}
}

func mapKeychainStatus(op string, status C.OSStatus) error {
	switch status {
	case C.errSecSuccess:
		return nil
	case C.errSecItemNotFound:
		return ErrSecretNotFound
	case C.errSecInteractionNotAllowed, C.errSecAuthFailed, C.errSecUserCanceled:
		return ErrKeychainLocked
	default:
		return fmt.Errorf("macOS keychain %s failed (OSStatus %d)", op, int(status))
	}
}

func (k *DarwinKeychainStore) Put(ctx context.Context, ref string, payload []byte) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if k == nil || k.service == "" || strings.TrimSpace(ref) == "" {
		return ErrSecretStoreClosed
	}
	cService := C.CString(k.service)
	defer C.free(unsafe.Pointer(cService))
	cAccount := C.CString(ref)
	defer C.free(unsafe.Pointer(cAccount))
	cLabel := C.CString("kownload 网盘账号凭据")
	defer C.free(unsafe.Pointer(cLabel))

	var dataPtr unsafe.Pointer
	if len(payload) > 0 {
		dataPtr = C.CBytes(payload)
		defer C.free(dataPtr)
	}
	darwinKeychainMu.Lock()
	status := C.kownloadKeychainPut(cService, cAccount, cLabel, dataPtr, C.int(len(payload)))
	darwinKeychainMu.Unlock()
	return mapKeychainStatus("put", status)
}

func (k *DarwinKeychainStore) Get(ctx context.Context, ref string) ([]byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if k == nil || k.service == "" || strings.TrimSpace(ref) == "" {
		return nil, ErrSecretNotFound
	}
	cService := C.CString(k.service)
	defer C.free(unsafe.Pointer(cService))
	cAccount := C.CString(ref)
	defer C.free(unsafe.Pointer(cAccount))

	var outPtr unsafe.Pointer
	var outLen C.int
	darwinKeychainMu.Lock()
	status := C.kownloadKeychainGet(cService, cAccount, &outPtr, &outLen)
	darwinKeychainMu.Unlock()
	if outPtr != nil {
		defer C.free(outPtr)
	}
	if err := mapKeychainStatus("get", status); err != nil {
		return nil, err
	}
	if outPtr == nil || outLen == 0 {
		return []byte{}, nil
	}
	return C.GoBytes(outPtr, outLen), nil
}

func (k *DarwinKeychainStore) Delete(ctx context.Context, ref string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if k == nil || k.service == "" || strings.TrimSpace(ref) == "" {
		return nil
	}
	cService := C.CString(k.service)
	defer C.free(unsafe.Pointer(cService))
	cAccount := C.CString(ref)
	defer C.free(unsafe.Pointer(cAccount))

	darwinKeychainMu.Lock()
	status := C.kownloadKeychainDelete(cService, cAccount)
	darwinKeychainMu.Unlock()
	if status == C.errSecItemNotFound {
		return nil
	}
	return mapKeychainStatus("delete", status)
}
