package rest

import (
	"bytes"
	"encoding/json"
	"github.com/GopeedLab/gopeed/internal/protocol/bt"
	"github.com/gorilla/mux"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestBTMetadataRejectsInvalidInputBeforeTaskLookup(t *testing.T) {
	router := mux.NewRouter()
	registerBTMetadata(router, nil)
	for _, tc := range []struct {
		content string
		body    []byte
	}{
		{"application/json", []byte(`{"path":"/tmp/sample.torrent"}`)},
		{"application/x-bittorrent", nil},
		{"application/x-bittorrent", make([]byte, bt.MaxSupplementBytes+1)},
	} {
		r := httptest.NewRequest(http.MethodPost, "/api/v1/tasks/example/bt-metadata", bytes.NewReader(tc.body))
		r.Header.Set("Content-Type", tc.content)
		res := httptest.NewRecorder()
		router.ServeHTTP(res, r)
		var reply struct {
			Code int `json:"code"`
		}
		if err := json.Unmarshal(res.Body.Bytes(), &reply); err != nil || reply.Code == 0 {
			t.Fatal("bad metadata accepted", err)
		}
	}
}

func TestPublicTrackerRequiresLocalConfirmation(t *testing.T) {
	router := mux.NewRouter()
	registerBTMetadata(router, nil)
	for _, tc := range []struct{ header, body string }{{"", ""}, {"true", ""}, {"confirmed", "https://other.invalid/announce"}} {
		r := httptest.NewRequest(http.MethodPost, "/api/v1/tasks/example/bt-public-trackers", bytes.NewBufferString(tc.body))
		r.Header.Set("X-Kownload-Public-Magnet", tc.header)
		w := httptest.NewRecorder()
		router.ServeHTTP(w, r)
		var reply struct {
			Code int `json:"code"`
		}
		if json.Unmarshal(w.Body.Bytes(), &reply) != nil || reply.Code == 0 {
			t.Fatal("unexpected public search")
		}
	}
}

func TestQBRejectsImplicitEngineAndExtraOptions(t *testing.T) {
	router := mux.NewRouter()
	registerBTMetadata(router, nil)
	for _, tc := range []struct{ header, body string }{
		{"", `{"url":"magnet:?","path":"/tmp"}`},
		{"confirmed", `{"url":"magnet:?","path":"/tmp"}`},
		{"direct-qb", `{"url":"magnet:?","path":"/tmp","engine":"other"}`},
		{"direct-qb", `{"url":"magnet:?","path":"/tmp"}{}`},
	} {
		req := httptest.NewRequest(http.MethodPost, "/api/v1/bt/public-qb", bytes.NewBufferString(tc.body))
		req.Header.Set("X-Kownload-Public-Magnet", tc.header)
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		var reply struct{ Code int }
		if json.Unmarshal(w.Body.Bytes(), &reply) != nil || reply.Code == 0 {
			t.Fatal("accepted implicit or invalid configuration")
		}
	}
}
