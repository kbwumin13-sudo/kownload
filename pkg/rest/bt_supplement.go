package rest

import (
	"encoding/json"
	"io"
	"net/http"

	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/GopeedLab/gopeed/pkg/download"
	"github.com/GopeedLab/gopeed/pkg/rest/model"
	"github.com/gorilla/mux"
)

// Only the desktop Unix socket receives bytes from the local picker.
// Do not allow a browser or remote server to nominate a filesystem path.
func registerBTMetadata(r *mux.Router, core *download.Downloader) {
	r.Methods(http.MethodPost).Path("/api/v1/bt/public-qb").HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var input struct {
			URL  string `json:"url"`
			Path string `json:"path"`
		}
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10))
		dec.DisallowUnknownFields()
		if r.Header.Get("X-Kownload-Public-Magnet") != "direct-qb" || dec.Decode(&input) != nil || dec.Decode(new(any)) != io.EOF || input.Path == "" || input.URL == "" {
			WriteJson(w, model.NewErrorResult("请确认使用独立 qBittorrent 处理公开磁力", model.CodeInvalidParam))
			return
		}
		id, err := core.CreatePublicQB(input.URL, input.Path)
		if err != nil {
			WriteJson(w, model.NewErrorResult(err.Error()))
			return
		}
		WriteJson(w, model.NewOkResult(id))
	})
	r.Methods(http.MethodPost).Path("/api/v1/tasks/{id}/bt-public-trackers").HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Kownload-Public-Magnet") != "confirmed" || r.ContentLength != 0 {
			WriteJson(w, model.NewErrorResult("请先确认这是公开资源", model.CodeInvalidParam))
			return
		}
		if err := core.TryPublicBTTrackers(mux.Vars(r)["id"]); err != nil {
			WriteJson(w, model.NewErrorResult(err.Error()))
			return
		}
		WriteJson(w, model.NewNilResult())
	})
	r.Methods(http.MethodPost).Path("/api/v1/tasks/{id}/bt-metadata").HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Content-Type") != "application/x-bittorrent" {
			WriteJson(w, model.NewErrorResult("请选择种子文件", model.CodeInvalidParam))
			return
		}
		raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, bt.MaxSupplementBytes))
		if err != nil || len(raw) == 0 {
			WriteJson(w, model.NewErrorResult("请使用不超过 8 MiB 的完整种子文件", model.CodeInvalidParam))
			return
		}
		if err = core.SupplyBTMetadata(mux.Vars(r)["id"], raw); err != nil {
			WriteJson(w, model.NewErrorResult(err.Error()))
			return
		}
		WriteJson(w, model.NewNilResult())
	})
}
