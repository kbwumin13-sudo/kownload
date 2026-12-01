package rest

import (
	"context"
	"errors"
	cloud "github.com/GopeedLab/gopeed/internal/netdisk"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
	restmodel "github.com/GopeedLab/gopeed/pkg/rest/model"
	"github.com/gorilla/mux"
	"net/http"
	"time"
)

func netdiskResult(w http.ResponseWriter, data any, err error) {
	if err == nil {
		WriteJson(w, restmodel.NewOkResult(data))
		return
	}
	reason := "netdisk_error"
	var e *cloud.Error
	if errors.As(err, &e) {
		reason = e.Code
	}
	WriteJson(w, map[string]any{"code": 1, "msg": err.Error(), "data": map[string]string{"reasonCode": reason}})
}
func NetdiskProviders(w http.ResponseWriter, r *http.Request) {
	netdiskResult(w, Downloader.NetdiskService().Infos(), nil)
}
func NetdiskBrowserRequest(w http.ResponseWriter, r *http.Request) {
	var q struct {
		Source             model.Source `json:"source"`
		InstanceID         string       `json:"instanceId"`
		RememberAccount    bool         `json:"rememberAccount"`
		AllowAutoTransfer  bool         `json:"allowAutoTransfer"`
		ReconnectAccountID string       `json:"reconnectAccountId"`
	}
	if !ReadJson(r, w, &q) {
		return
	}
	v, e := Downloader.NetdiskService().RequestBrowserWithOptions(q.Source, cloud.BrowserRequestOptions{
		InstanceID:         q.InstanceID,
		RememberAccount:    q.RememberAccount,
		AllowAutoTransfer:  q.AllowAutoTransfer,
		ReconnectAccountID: q.ReconnectAccountID,
	})
	netdiskResult(w, v, e)
}
func NetdiskBrowserStatus(w http.ResponseWriter, r *http.Request) {
	id := mux.Vars(r)["id"]
	if r.Method == http.MethodDelete {
		Downloader.NetdiskService().CancelBrowser(id)
		netdiskResult(w, nil, nil)
		return
	}
	v, e := Downloader.NetdiskService().BrowserStatus(id)
	netdiskResult(w, v, e)
}
func NetdiskClaim(w http.ResponseWriter, r *http.Request) {
	var q struct {
		RequestID  string `json:"requestId"`
		SourcePage string `json:"sourcePage"`
		InstanceID string `json:"instanceId"`
		Browser    string `json:"browser"`
		ContextID  string `json:"contextId"`
	}
	if !ReadJson(r, w, &q) {
		return
	}
	v, e := Downloader.NetdiskService().Claim(q.SourcePage, q.InstanceID, q.Browser, q.ContextID, q.RequestID)
	netdiskResult(w, v, e)
}
func NetdiskCapture(w http.ResponseWriter, r *http.Request) {
	var q struct {
		RequestID string        `json:"requestId"`
		Nonce     string        `json:"nonce"`
		Capture   model.Capture `json:"capture"`
	}
	if !ReadJson(r, w, &q) {
		return
	}
	v, e := Downloader.NetdiskService().CaptureContext(r.Context(), Downloader.NetdiskController(), q.RequestID, q.Nonce, q.Capture)
	netdiskResult(w, v, e)
}

type netdiskQuery struct {
	Source                 model.Source       `json:"source"`
	SessionID              string             `json:"sessionId"`
	AccountConnectionID    string             `json:"accountConnectionId"`
	OperationID            string             `json:"operationId"`
	AllowTemporaryTransfer bool               `json:"allowTemporaryTransfer"`
	Cursor                 string             `json:"cursor"`
	Files                  []model.File       `json:"files"`
	Opts                   *base.Options      `json:"opts"`
	Proxy                  *base.RequestProxy `json:"proxy"`
}

func NetdiskList(w http.ResponseWriter, r *http.Request) {
	var q netdiskQuery
	if !ReadJson(r, w, &q) {
		return
	}
	ctx, c := context.WithTimeout(r.Context(), 45*time.Second)
	defer c()
	v, e := Downloader.NetdiskService().ListWithAccount(ctx, Downloader.NetdiskController(), &base.Request{URL: q.Source.URL, Proxy: q.Proxy}, q.Source, q.SessionID, q.Cursor, q.AccountConnectionID)
	netdiskResult(w, v, e)
}
func NetdiskPrepare(w http.ResponseWriter, r *http.Request) {
	var q netdiskQuery
	if !ReadJson(r, w, &q) {
		return
	}
	ctx, c := context.WithTimeout(r.Context(), 5*time.Minute)
	defer c()
	v, e := Downloader.NetdiskService().PrepareWithOptions(ctx, Downloader.NetdiskController(), &base.Request{URL: q.Source.URL, Proxy: q.Proxy}, q.Source, q.SessionID, q.Files, q.Opts, cloud.PrepareOptions{
		OperationID:            q.OperationID,
		AccountConnectionID:    q.AccountConnectionID,
		AllowTemporaryTransfer: q.AllowTemporaryTransfer,
	})
	netdiskResult(w, v, e)
}
func NetdiskOperation(w http.ResponseWriter, r *http.Request) {
	id := mux.Vars(r)["id"]
	v, e := Downloader.NetdiskService().GetPreparedOperation(id)
	netdiskResult(w, v, e)
}
func NetdiskAccounts(w http.ResponseWriter, r *http.Request) {
	netdiskResult(w, Downloader.NetdiskService().Accounts(), nil)
}
func NetdiskAccountVerify(w http.ResponseWriter, r *http.Request) {
	id := mux.Vars(r)["id"]
	ctx, c := context.WithTimeout(r.Context(), 20*time.Second)
	defer c()
	v, e := Downloader.NetdiskService().VerifyAccountConnection(ctx, Downloader.NetdiskController(), &base.Request{}, id)
	netdiskResult(w, v, e)
}
func NetdiskAccountSetDefault(w http.ResponseWriter, r *http.Request) {
	id := mux.Vars(r)["id"]
	v, e := Downloader.NetdiskService().SetDefaultAccount(id)
	netdiskResult(w, v, e)
}
func NetdiskAccountTransferPolicy(w http.ResponseWriter, r *http.Request) {
	id := mux.Vars(r)["id"]
	var q struct {
		AllowAutoTransfer bool `json:"allowAutoTransfer"`
	}
	if !ReadJson(r, w, &q) {
		return
	}
	v, e := Downloader.NetdiskService().SetAccountTransferPolicy(id, q.AllowAutoTransfer)
	netdiskResult(w, v, e)
}
func NetdiskAccountDelete(w http.ResponseWriter, r *http.Request) {
	id := mux.Vars(r)["id"]
	ctx, c := context.WithTimeout(r.Context(), 15*time.Second)
	defer c()
	v, e := Downloader.NetdiskService().RemoveAccount(ctx, id)
	netdiskResult(w, v, e)
}
func NetdiskReconcileTransfer(w http.ResponseWriter, r *http.Request) {
	batchID := mux.Vars(r)["batchId"]
	ctx, c := context.WithTimeout(r.Context(), 45*time.Second)
	defer c()
	v, e := Downloader.NetdiskService().ReconcileTransfer(ctx, Downloader.NetdiskController(), &base.Request{}, batchID)
	netdiskResult(w, v, e)
}
func NetdiskTransfers(w http.ResponseWriter, r *http.Request) {
	netdiskResult(w, Downloader.NetdiskService().Transfers(), nil)
}
func NetdiskRecoverCopy(w http.ResponseWriter, r *http.Request) {
	var q struct {
		SessionID string   `json:"sessionId"`
		TaskIDs   []string `json:"taskIds"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	if !ReadJson(r, w, &q) {
		return
	}
	netdiskResult(w, nil, Downloader.AuthorizeBaiduCopy(q.SessionID, q.TaskIDs))
}
func NetdiskCleanup(w http.ResponseWriter, r *http.Request) {
	var q struct {
		BatchID string `json:"batchId"`
	}
	if !ReadJson(r, w, &q) {
		return
	}
	ctx, c := context.WithTimeout(r.Context(), 45*time.Second)
	defer c()
	e := Downloader.NetdiskService().Cleanup(ctx, Downloader.NetdiskController(), &base.Request{}, q.BatchID)
	netdiskResult(w, nil, e)
}
