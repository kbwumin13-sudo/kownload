//go:build qbtrial

// Package qbtrial is an isolated, single-job benchmark adapter. A supervisor
// owns a fresh qBittorrent profile and its lifetime. No production profile,
// persistent resume data or application credential may be used here.
package qbtrial

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type session struct {
	Recover bool
	Port    int
	SID     string
	Root    string
	Hash    string
	Input   string
	// External preferences and network policy are checked by the supervisor.
	client *http.Client
}

var errScope = errors.New("qB trial requires an exclusive isolated session")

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

func (s *session) call(ctx context.Context, path string, body io.Reader, kind string, out any) error {
	origin := "http://127.0.0.1:" + strconv.Itoa(s.Port)
	method := "GET"
	if body != nil {
		method = "POST"
	}
	req, err := http.NewRequestWithContext(ctx, method, origin+"/api/v2/torrents/"+path, body)
	if err != nil {
		return errScope
	}
	req.Header.Set("Referer", origin+"/")
	req.AddCookie(&http.Cookie{Name: "QBT_SID_" + strconv.Itoa(s.Port), Value: s.SID})
	if kind != "" {
		req.Header.Set("Content-Type", kind)
	}
	resp, err := s.client.Do(req)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errors.New("qB trial transport unavailable")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("qB trial HTTP %d", resp.StatusCode)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil || len(raw) == 8<<20 || strings.TrimSpace(string(raw)) == "Fails." {
		return errors.New("qB trial request rejected")
	}
	if dst, ok := out.(*[]byte); ok {
		*dst = raw
		return nil
	}
	if out != nil && json.Unmarshal(raw, out) != nil {
		return errors.New("qB trial invalid response")
	}
	return nil
}

func (s *session) add(ctx context.Context, uri string, data []byte) error {
	var buf bytes.Buffer
	m := multipart.NewWriter(&buf)
	fields := map[string]string{"savepath": s.Root, "autoTMM": "false", "contentLayout": "Original", "stopped": strconv.FormatBool(data != nil)}
	if data == nil {
		fields["urls"] = uri
		fields["stopCondition"] = "MetadataReceived"
	} else {
		part, err := m.CreateFormFile("torrents", "sample.torrent")
		if err != nil {
			return err
		}
		if _, err = part.Write(data); err != nil {
			return err
		}
	}
	for k, v := range fields {
		if err := m.WriteField(k, v); err != nil {
			return err
		}
	}
	if err := m.Close(); err != nil {
		return err
	}
	return s.call(ctx, "add", &buf, m.FormDataContentType(), nil)
}

func (s *session) action(ctx context.Context, path string, args url.Values) error {
	if args == nil {
		args = make(url.Values)
	}
	if path == "filePrio" {
		args.Set("hash", s.Hash)
	} else {
		args.Set("hashes", s.Hash)
	}
	return s.call(ctx, path, strings.NewReader(args.Encode()), "application/x-www-form-urlencoded", nil)
}

type job struct {
	UploadRate int64 `json:"upspeed"`
	Hash       string
	Input      string
	State      string
	SavePath   string `json:"save_path"`
	Total      int64  `json:"total_size"`
	Size       int64
	Completed  int64
	Progress   float64
	Remaining  int64 `json:"amount_left"`
	Seeds      int   `json:"num_seeds"`
	Leech      int   `json:"num_leechs"`
}

func (s *session) current(ctx context.Context) (*job, error) {
	var jobs []job
	if err := s.call(ctx, "info", nil, "", &jobs); err != nil {
		return nil, err
	}
	if len(jobs) == 0 {
		return nil, nil
	}
	j := jobs[0]
	if len(jobs) != 1 || j.Hash != s.Hash || filepath.Clean(j.SavePath) != s.Root {
		return nil, errScope
	}
	if j.State == "error" || j.State == "missingFiles" {
		return nil, errors.New("qB job failed: " + j.State)
	}
	return &j, nil
}

type member struct {
	Name     string
	Size     int64
	Progress float64
	Index    int
	Priority int
}

func (s *session) files(ctx context.Context) ([]member, error) {
	var list []member
	err := s.call(ctx, "files?hash="+url.QueryEscape(s.Hash), nil, "", &list)
	return list, err
}
