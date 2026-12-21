package netdisk

import (
	"encoding/json"
	"fmt"
	"testing"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/fetcher"
	httpfetch "github.com/GopeedLab/gopeed/internal/protocol/http"
	"github.com/GopeedLab/gopeed/pkg/base"
	httpmodel "github.com/GopeedLab/gopeed/pkg/protocol/http"
)

func TestBaiduPersonalStreamLimitIsLocalToChild(t *testing.T) {
	const endpoint = "https://pcs.baidu.com/rest/2.0/pcs/file?method=download&path=%2Ffile"
	for _, tc := range []struct {
		url        string
		configured int
		single     bool
		want       int
	}{
		{endpoint, 16, false, 2}, {endpoint, 1, false, 1}, {endpoint, 16, true, 1},
		{"https://pcs.baidu.com.example.invalid/rest/2.0/pcs/file?method=download", 16, false, 16},
		{"https://other.invalid/a", 16, false, 16},
	} {
		opts := &httpmodel.OptsExtra{Connections: tc.configured}
		f := &Fetcher{meta: &fetcher.FetcherMeta{Opts: &base.Options{Extra: opts}}}
		child := &httpfetch.Fetcher{}
		ctl := controller.NewController()
		ctl.GetConfig = func(any) {}
		child.Setup(ctl)
		child.Meta().Req = &base.Request{URL: tc.url}
		if err := f.syncOptions(child, tc.single); err != nil {
			t.Fatal(err)
		}
		if got := child.Meta().Opts.Extra.(*httpmodel.OptsExtra).Connections; got != tc.want || opts.Connections != tc.configured {
			t.Fatalf("child=%d want=%d original=%d", got, tc.want, opts.Connections)
		}
	}
}

func TestNetdiskPartialOptionsKeepStreamDefaults(t *testing.T) {
	for _, tc := range []struct {
		name                        string
		configured, requested, want int
		single                      bool
	}{
		{"missing", 7, 0, 7, false}, {"negative", 7, -1, 7, false},
		{"no config", 0, 0, 1, false}, {"explicit", 7, 3, 3, false},
		{"retry limited", 7, 0, 1, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			no := false
			opts := &httpmodel.OptsExtra{Connections: tc.requested, AutoExtract: &no, AutoTorrent: &no}
			f := &Fetcher{meta: &fetcher.FetcherMeta{Opts: &base.Options{Extra: opts}}}
			child := &httpfetch.Fetcher{}
			ctl := controller.NewController()
			ctl.GetConfig = func(v any) {
				if err := json.Unmarshal([]byte(fmt.Sprintf(`{"connections":%d}`, tc.configured)), v); err != nil {
					t.Fatal(err)
				}
			}
			child.Setup(ctl)
			child.Meta().Req = &base.Request{URL: "https://fixture.invalid/model.7z"}
			child.Meta().Opts = &base.Options{Extra: &httpmodel.OptsExtra{Connections: 0}}
			if err := f.syncOptions(child, tc.single); err != nil {
				t.Fatal(err)
			}
			got := child.Meta().Opts.Extra.(*httpmodel.OptsExtra)
			if got.Connections != tc.want || got.AutoExtract == nil || *got.AutoExtract || got.AutoTorrent == nil || *got.AutoTorrent || opts.Connections != tc.requested {
				t.Fatalf("effective connections %d, want %d; parent %d", got.Connections, tc.want, opts.Connections)
			}
		})
	}
}
