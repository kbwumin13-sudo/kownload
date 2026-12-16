package netdisk

import (
	"context"
	"fmt"
	"net/http"
	"reflect"
	"testing"

	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

func TestBaiduOwnShareUsesExactOriginal(t *testing.T) {
	for _, tc := range []struct{ name, owner, id, digest, want string }{
		{"own", "42", "9007199254740993", "abc", ""},
		{"browser selection", "42", "9007199254740993", "abc", ""},
		{"foreign", "84", "9007199254740993", "abc", "transfer_required"},
		{"same name", "42", "9007199254740992", "abc", "file_mismatch"},
		{"file changed", "42", "9007199254740993", "def", "file_mismatch"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := adapterProvider(t, "baidu")
			ss := adapterSession("baidu")
			ss.Capture.AccountID = "42"
			ss.IdentityVerified = true
			src := model.Source{Provider: "baidu", URL: "https://pan.baidu.com/s/1fixture", ShareID: "1fixture"}
			f := model.File{ID: "9007199254740993", Name: "file.pptx", Path: "sub", Size: 350, Hash: "abc", Meta: map[string]string{"remote_path": "/docs/file.pptx"}}
			if tc.name == "browser selection" {
				f.Meta = nil
				ss.Capture.Share = map[string]string{"shareid": "11", "uk": "99"}
			}
			var personal int
			client := adapterClient(p, ss, func(req *http.Request) (*http.Response, error) {
				switch req.URL.Path {
				case "/share/wxlist":
					return adapterJSON(fmt.Sprintf(`{"errno":0,"data":{"uk":%s,"shareid":11,"list":[{"fs_id":9007199254740993,"server_filename":"file.pptx","size":350,"md5":"abc","path":"/docs/file.pptx"}]}}`, tc.owner)), nil
				case "/share/tplconfig":
					return adapterJSON(`{"errno":0,"data":{"sign":"fixture","timestamp":1}}`), nil
				case "/api/sharedownload":
					return adapterJSON(`{"errno":0,"list":"save_required"}`), nil
				case "/rest/2.0/xpan/file":
					if tc.owner != "42" || req.URL.Query().Get("dir") != "/docs" || req.URL.Query().Get("method") != "list" {
						t.Fatal("unexpected private lookup")
					}
					return adapterJSON(fmt.Sprintf(`{"errno":0,"list":[{"fs_id":%s,"server_filename":"file.pptx","path":"/docs/file.pptx","size":350,"md5":"%s"}]}`, tc.id, tc.digest)), nil
				case "/rest/2.0/xpan/multimedia":
					personal++
					if req.URL.Query().Get("fsids") != "["+f.ID+"]" {
						t.Fatal("changed file id")
					}
					return adapterJSON(`{"errno":0,"list":[{"fs_id":9007199254740993,"dlink":"https://d.baidupcs.com/file"}]}`), nil
				default:
					t.Fatalf("unexpected request %s", req.URL.Path)
					return nil, nil
				}
			})
			d, err := p.Resolve(context.Background(), client, ss, src, f)
			if tc.want != "" {
				adapterError(t, err, tc.want)
				if personal != 0 {
					t.Fatal("unexpected private download")
				}
				return
			}
			if err != nil || d == nil || d.File.ID != f.ID || d.File.Path != f.Path || personal != 1 {
				t.Fatalf("failed to resolve the personal original: %v (%d personal downloads)", err, personal)
			}
		})
	}
}

type ownedRecoveryProvider struct {
	baiduCopyProvider
	probes int
}

func (p *ownedRecoveryProvider) ownedOriginal(_ context.Context, _ *APIClient, ss *Session, _ model.Source, f model.File, _ string) (*Download, error) {
	p.probes++
	if ss.Capture.AccountID != "42" || !ss.IdentityVerified {
		return nil, LoginRequired("baidu")
	}
	return &Download{File: f, URL: "https://d.baidupcs.com/original"}, nil
}

func TestBaiduRecoveryRetainsFailedReceiptWithoutReplaying(t *testing.T) {
	for _, tc := range []string{"recover", "pending", "created", "save failure", "unverified"} {
		t.Run(tc, func(t *testing.T) {
			p := &ownedRecoveryProvider{}
			store := &deferredStore{}
			svc := NewService(p)
			svc.SetStateStore(store)
			src, _ := svc.Detect("https://pan.baidu.com/s/1fixture")
			f := model.File{ID: "100", Name: "file.pptx", Size: 350}
			ss := adapterSession("baidu")
			ss.Capture.AccountID = "42"
			ss.IdentityVerified = tc != "unverified"
			e := &model.ReqExtra{BatchID: "original", Deferred: true, Provider: "baidu", AccountID: "42", Source: src, SessionID: ss.ID, File: f}
			b := newDeferredBatch(src, ss, []model.File{f}, false)
			b.CopyGroups = map[string]string{f.ID: "old"}
			svc.batches[e.BatchID] = b
			svc.batches["old"] = &deferredBatch{Source: src, AccountID: "legacy", CopyAccount: "browser-tag", OriginalBatch: e.BatchID, Files: []model.File{f}, Remaining: []string{f.ID}, State: "transfer_failed", TransferAttempts: map[string]string{f.ID: "submitted"}}
			r := &model.TransferReceipt{Provider: "baidu", BatchID: "old", State: "transfer_failed", Source: src, AccountID: "legacy", FolderID: "folder"}
			svc.transfers["old"] = r
			if tc == "pending" {
				r.PendingTasks = map[string]string{f.ID: "task"}
			}
			if tc == "created" {
				r.CreatedIDs = []string{"copy"}
			}
			if err := svc.persistLocked(); err != nil {
				t.Fatal(err)
			}
			svc = NewService(p)
			svc.SetStateStore(store)
			svc.sessions[ss.ID] = ss
			if tc == "save failure" {
				store.failAt = store.saves + 1
			}
			req := &base.Request{URL: src.URL, Extra: e}
			d, err := svc.Resolve(context.Background(), nil, req, e)
			if tc == "recover" {
				if err != nil || d == nil || d.File.ID != f.ID || p.probes != 1 {
					t.Fatalf("original recovery failed: %v", err)
				}
				if err := svc.Complete(context.Background(), nil, req, e); err != nil {
					t.Fatal(err)
				}
			} else if err == nil || d != nil {
				t.Fatal("ignored a recovery guard")
			}
			if tc != "recover" && tc != "save failure" && p.probes != 0 {
				t.Fatal("unexpected personal lookup")
			}
			for _, current := range []*Service{svc, NewService(p)} {
				if current != svc {
					current.SetStateStore(store)
				}
				if (current.batches[e.BatchID].CopyGroups[f.ID] == "") != (tc == "recover") || !reflect.DeepEqual(current.transfers["old"], r) || p.transfers != 0 || p.cleanups != 0 {
					t.Fatal("receipt, original routing, or cloud state changed unexpectedly")
				}
			}
		})
	}
}

func TestBaiduShareDownloadPreservesTransportError(t *testing.T) {
	p := adapterProvider(t, "baidu")
	ss := adapterSession("baidu")
	ss.Capture.Share = map[string]string{"uk": "42", "shareid": "11"}
	src := model.Source{Provider: "baidu", URL: "https://pan.baidu.com/s/1fixture", ShareID: "1fixture"}
	c := adapterClient(p, ss, func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/share/tplconfig" {
			return adapterJSON(`{"errno":0,"data":{"sign":"fixture","timestamp":1}}`), nil
		}
		if r.URL.Path != "/api/sharedownload" {
			t.Fatal("unexpected request", r.URL.Path)
		}
		resp := adapterJSON("{}")
		resp.StatusCode = http.StatusUnauthorized
		return resp, nil
	})
	_, err := p.Resolve(context.Background(), c, ss, src, model.File{ID: "100", Name: "file"})
	adapterError(t, err, "expired")
}
