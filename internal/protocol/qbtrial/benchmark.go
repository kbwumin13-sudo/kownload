//go:build qbtrial

package qbtrial

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

func openSession() (*session, error) {
	const config = ".qb-trial.json"
	fi, err := os.Lstat(config)
	if err != nil || !fi.Mode().IsRegular() || fi.Mode().Perm()&077 != 0 || fi.Size() > 4096 {
		return nil, errScope
	}
	data, err := os.ReadFile(config)
	if err != nil {
		return nil, errScope
	}
	s := new(session)
	if json.Unmarshal(data, s) != nil || s.Port < 1024 || s.Port > 65535 || len(s.SID) < 12 || strings.ContainsAny(s.SID, ";\r\n") {
		return nil, errScope
	}
	root, err := filepath.Abs("out")
	if err != nil || s.Root != root {
		return nil, errScope
	}
	fi, err = os.Lstat(root)
	if err != nil || !fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
		return nil, errScope
	}
	entries, err := os.ReadDir(root)
	if err != nil || len(entries) > 0 {
		return nil, errScope
	}
	s.client = &http.Client{Transport: &http.Transport{MaxIdleConnsPerHost: 2}, Timeout: 4 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	return s, nil
}
