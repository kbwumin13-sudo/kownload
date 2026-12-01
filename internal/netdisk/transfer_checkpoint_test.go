package netdisk

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"testing"

	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

func TestAdaptersReadOnlyReconcileKeepsUnconfirmedTaskIDs(t *testing.T) {
	for _, provider := range []string{"baidu", "quark", "uc"} {
		t.Run(provider, func(t *testing.T) {
			p := adapterProvider(t, provider)
			ss := adapterSession(provider)
			ss.Capture.Share = map[string]string{"bdstoken": "csrf", "shareid": "22", "uk": "11"}
			src := model.Source{Provider: provider, URL: "https://" + p.Info().Hosts[0] + "/s/share", ShareID: "share"}
			r := receipt(p, ss, src, "batch", "folder", nil)
			r.PendingTasks = map[string]string{"100": "done", "200": "no-mapping", "300": "pending", "400": "api-error"}
			var queried []string
			client := adapterClient(p, ss, func(req *http.Request) (*http.Response, error) {
				if req.Method != http.MethodGet {
					t.Fatal("reconciliation issued a mutation", req.Method, req.URL.Path)
				}
				task := req.URL.Query().Get("task_id")
				if provider == "baidu" {
					if req.URL.Path != "/share/taskquery" {
						t.Fatal(req.URL.Path)
					}
					task = req.URL.Query().Get("taskid")
				} else if req.URL.Path != "/1/clouddrive/task" {
					t.Fatal(req.URL.Path)
				}
				queried = append(queried, task)
				if provider == "baidu" {
					switch task {
					case "done":
						return adapterJSON(`{"errno":0,"status":"success","list":[{"from_fs_id":100,"to_fs_id":900,"to":"/__gopeed_batch/f"}]}`), nil
					case "pending":
						return adapterJSON(`{"errno":0,"status":"pending"}`), nil
					case "no-mapping":
						return adapterJSON(`{"errno":0,"status":"success"}`), nil
					default:
						return adapterJSON(`{"errno":-20}`), nil
					}
				}
				switch task {
				case "done":
					return adapterJSON(`{"code":0,"data":{"status":2,"save_as":{"save_as_top_fids":["900"]}}}`), nil
				case "pending":
					return adapterJSON(`{"code":0,"data":{"status":1}}`), nil
				case "no-mapping":
					return adapterJSON(`{"code":0,"data":{"status":2}}`), nil
				default:
					return adapterJSON(`{"code":401}`), nil
				}
			})
			out, err := p.(TransferReconciler).ReconcileTransfer(context.Background(), client, ss, r)
			if err == nil || len(queried) != 4 || !slices.Equal(out.CreatedIDs, []string{"900"}) || len(out.PendingTasks) != 3 ||
				out.PendingTasks["100"] != "" || out.PendingTasks["200"] != "no-mapping" || out.Files[0].Meta["source_id"] != "100" {
				t.Fatal("uncertain task blocked an independent confirmation or lost its ID", queried, out, err)
			}
			if len(r.PendingTasks) != 4 || len(r.CreatedIDs) != 0 {
				t.Fatal("query mutated the original receipt", r)
			}
		})
	}
}

func TestAdaptersContinueWithRecordedFolderAndOnlySelectedFile(t *testing.T) {
	for _, provider := range []string{"baidu", "quark", "uc"} {
		t.Run(provider, func(t *testing.T) {
			p := adapterProvider(t, provider)
			ss := adapterSession(provider)
			ss.Capture.Share = map[string]string{
				"bdstoken": "csrf", "shareid": "22", "uk": "11", "stoken": "s", "share_fid_token.200": "fid-token",
			}
			src := model.Source{Provider: provider, URL: "https://" + p.Info().Hosts[0] + "/s/share", ShareID: "share"}
			r := receipt(p, ss, src, "batch", "900", nil)
			first, second := model.File{ID: "100", Name: "first"}, model.File{ID: "200", Name: "second"}
			if err := recordCreated(r, first, "910"); err != nil {
				t.Fatal(err)
			}
			r.PendingTasks = map[string]string{"300": "previous-task"}
			writes := 0
			renamed := false
			client := adapterClient(p, ss, func(req *http.Request) (*http.Response, error) {
				switch req.URL.Path {
				case "/api/list", "/rest/2.0/xpan/file", "/1/clouddrive/file/sort":
					if req.Method != http.MethodGet {
						t.Fatal("continuation attempted to recreate the folder", req.Method, req.URL)
					}
					name := "__gopeed_batch"
					if renamed {
						name = "different-folder"
					}
					if provider == "baidu" {
						return adapterJSON(`{"errno":0,"list":[{"fs_id":900,"isdir":1,"server_filename":"` + name + `","path":"/` + name + `"}]}`), nil
					}
					return adapterJSON(`{"code":0,"data":{"list":[{"fid":"900","file_type":0,"file_name":"` + name + `"}]}}`), nil
				case "/share/transfer":
					writes++
					if err := req.ParseForm(); err != nil || req.PostForm.Get("fsidlist") != "[200]" || req.PostForm.Get("path") != "/__gopeed_batch" {
						t.Fatal(req.PostForm, err)
					}
					return adapterJSON(`{"errno":0,"list":[{"from_fs_id":200,"to_fs_id":920,"to":"/__gopeed_batch/second"}]}`), nil
				case "/1/clouddrive/share/sharepage/save":
					writes++
					var body struct {
						Files  []string `json:"fid_list"`
						Folder string   `json:"to_pdir_fid"`
					}
					if err := json.NewDecoder(req.Body).Decode(&body); err != nil || !slices.Equal(body.Files, []string{"200"}) || body.Folder != "900" {
						t.Fatal(body, err)
					}
					return adapterJSON(`{"code":0,"data":{"task_id":"next-task"}}`), nil
				case "/1/clouddrive/task":
					if req.Method != http.MethodGet || req.URL.Query().Get("task_id") != "next-task" {
						t.Fatal(req.URL)
					}
					return adapterJSON(`{"code":0,"data":{"status":2,"save_as":{"save_as_top_fids":["920"]}}}`), nil
				default:
					t.Fatal("unexpected endpoint", req.Method, req.URL)
					return nil, nil
				}
			})
			out, err := p.(transferContinuer).transferTo(context.Background(), client, ss, src, []model.File{second}, "batch", r)
			if err != nil || writes != 1 || out.FolderID != "900" || !slices.Equal(out.CreatedIDs, []string{"910", "920"}) ||
				out.PendingTasks["300"] != "previous-task" {
				t.Fatal("continuation lost earlier state or copied more than the requested member", out, err)
			}
			renamed = true
			_, err = p.(transferContinuer).transferTo(context.Background(), client, ss, src, []model.File{second}, "batch", r)
			adapterError(t, err, "ownership_error")
			if writes != 1 {
				t.Fatal("a folder with changed identity admitted a new remote write")
			}
		})
	}
}
