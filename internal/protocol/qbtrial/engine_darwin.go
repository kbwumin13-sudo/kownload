package qbtrial

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/crypto/pbkdf2"
)

func directoryIdentity(path string) (string, error) {
	st, e := os.Lstat(path)
	if e != nil || !st.IsDir() {
		return "", errLayout
	}
	v := st.Sys().(*syscall.Stat_t)
	return fingerprint(fmt.Sprintf("%d-%d-%d-%d", v.Dev, v.Ino, v.Birthtimespec.Sec, v.Birthtimespec.Nsec)), nil
}
func singleLink(path string) bool {
	st, e := os.Lstat(path)
	return e == nil && st.Mode().IsRegular() && st.Sys().(*syscall.Stat_t).Nlink == 1
}

// The app is separately installed. Never look up executables on PATH or
// accept an executable, port or WebUI password from a download request.
func enginePath() (string, error) {
	home, e := os.UserHomeDir()
	if e != nil {
		return "", errEngine
	}
	for _, app := range []string{"/Applications/qbittorrent.app", filepath.Join(home, "Applications/qbittorrent.app"), filepath.Join(home, "Library/Application Support/io.github.kbwumin13-sudo.kownload/Engines/qbittorrent.app")} {
		p := filepath.Join(app, "Contents/MacOS/qbittorrent")
		file, e := os.Open(p)
		if e != nil {
			continue
		}
		h := sha256.New()
		_, e = io.Copy(h, file)
		file.Close()
		if e != nil || hex.EncodeToString(h.Sum(nil)) != "abcf3eefbe4d421c3e86b42afbd3cdf2f453f1063aadde86208040855fc7df0b" {
			continue
		}
		if exec.Command("/usr/bin/codesign", "--verify", "--strict", "--deep", app).Run() == nil {
			return p, nil
		}
	}
	return "", errEngine
}

func (r *Reservation) launch(ctx context.Context) (*session, error) {
	bin, err := enginePath()
	if err != nil {
		return nil, err
	}
	dir, err := os.Open(r.Root)
	if err != nil {
		return nil, errLayout
	}
	if syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		dir.Close()
		return nil, errLayout
	}
	// Pass the directory lock to the child as well, so it covers the time
	// between controller exit and the end of any outstanding writes.
	profile, err := os.MkdirTemp("", "kownload-engine-")
	if err != nil {
		dir.Close()
		return nil, err
	}
	var cmd *exec.Cmd
	exited := make(chan struct{})
	cleanup := sync.OnceFunc(func() {
		if cmd != nil && cmd.Process != nil {
			_ = cmd.Process.Signal(syscall.SIGTERM)
			select {
			case <-exited:
			case <-time.After(5 * time.Second):
				_ = cmd.Process.Kill()
				<-exited
			}
		}
		dir.Close()
		_ = os.RemoveAll(profile)
	})
	success := false
	defer func() {
		if !success {
			cleanup()
		}
	}()
	if err = ctx.Err(); err != nil {
		return nil, err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	var entropy [40]byte
	if _, err = rand.Read(entropy[:]); err != nil {
		return nil, err
	}
	password := hex.EncodeToString(entropy[:24])
	salt := entropy[24:]
	digest := pbkdf2.Key([]byte(password), salt, 100000, 64, sha512.New)
	verifier := base64.StdEncoding.EncodeToString(salt) + ":" + base64.StdEncoding.EncodeToString(digest)
	cfg := filepath.Join(profile, "qBittorrent/config")
	if err = os.MkdirAll(cfg, 0700); err != nil {
		return nil, err
	}
	settings := fmt.Sprintf(`[BitTorrent]
Session\DHTEnabled=true
Session\LSDEnabled=false
Session\PeXEnabled=true
Session\AddTorrentStopped=false
[Preferences]
General\StartMinimized=true
General\CheckForUpdates=false
WebUI\Address=127.0.0.1
WebUI\Enabled=true
WebUI\Port=%d
WebUI\Username=kownload
WebUI\Password_PBKDF2="@ByteArray(%s)"
WebUI\LocalHostAuth=true
[Network]
PortForwardingEnabled=false
`, port, verifier)
	if err = os.WriteFile(filepath.Join(cfg, "qBittorrent.ini"), []byte(settings), 0600); err != nil {
		return nil, err
	}
	cmd = exec.Command(bin, "--no-splash", "--confirm-legal-notice", "--profile="+profile, "--webui-port="+strconv.Itoa(port))
	cmd.Dir = profile
	cmd.ExtraFiles = []*os.File{dir}
	if err = cmd.Start(); err != nil {
		return nil, errEngine
	}
	go func() { _ = cmd.Wait(); close(exited) }()
	c := &http.Client{Transport: &http.Transport{}, Timeout: 3 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	s := &session{Port: port, Root: r.Root, Hash: r.Hash, Recover: true, client: c}
	s.terminate = func() { c.CloseIdleConnections(); cleanup() }
	startup, cancel := context.WithTimeout(ctx, 18*time.Second)
	defer cancel()
	post := func(path string, form url.Values) error {
		return s.request(startup, path, strings.NewReader(form.Encode()), "application/x-www-form-urlencoded", nil)
	}
	for s.SID == "" {
		select {
		case <-startup.Done():
			return nil, errors.New("qBittorrent 启动超时，请确认系统允许打开它")
		case <-exited:
			return nil, errEngine
		case <-time.After(175 * time.Millisecond):
		}
		_ = post("auth/login", url.Values{"username": {"kownload"}, "password": {password}})
	}
	var version []byte
	if e := s.request(startup, "app/version", nil, "", &version); e != nil || string(bytes.TrimSpace(version)) != "v5.2.3" {
		return nil, errEngine
	}
	prefs := `{"proxy_type":"None","upnp":false,"dht":true,"pex":true,"lsd":false,"refresh_interval":300,"add_trackers_enabled":false,"announce_to_all_tiers":true,"announce_to_all_trackers":true}`
	if e := post("app/setPreferences", url.Values{"json": {prefs}}); e != nil {
		return nil, e
	}
	var opts map[string]any
	if s.request(startup, "app/preferences", nil, "", &opts) != nil || opts["web_ui_address"] != "127.0.0.1" || opts["proxy_type"] != "None" || opts["dht"] != true || opts["add_trackers_enabled"] != false {
		return nil, errScope
	}
	success = true
	return s, nil
}
