package netdisk

import (
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
	"testing"
)

func TestBatchViewOriginalCountAndIsolation(t *testing.T) {
	s := NewService()
	a := model.File{ID: "1", Name: "a", Path: "a", Size: 4}
	b := model.File{ID: "2", Name: "a", Path: "b", Size: 4}
	src := model.Source{Provider: "quark", ShareID: "one"}
	s.batches["b"] = &deferredBatch{Files: []model.File{a, b}, AccountID: "owner", Source: src}
	req := model.ReqExtra{Provider: "quark", Source: src, File: a, AccountID: "owner", BatchID: "b", Deferred: true}
	other, wrongPath := req, req
	other.AccountID = "foreign"
	wrongPath.File.Path = "b"
	got := s.MemberCounts(map[string]*model.ReqExtra{"one": &req, "wrong": &wrongPath, "foreign": &other})
	if len(got) != 1 || got["one"] != 2 {
		t.Fatal(got)
	}
}
