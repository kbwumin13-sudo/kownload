package netdisk

import (
	"context"
	"fmt"
	"net/http"
	"testing"

	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

func TestBaiduWebFileMetasChecksIdentityBeforeUsingLink(t *testing.T) {
	const good = "https://pcs.baidu.com/rest/2.0/pcs/file?app_id=250528&method=download&path=%2Fa+%2B+b%2Fdocument.pptx"
	for _, tc := range []struct{ name, id, size, md5, link, want string }{
		{"current link", "9007199254740993", "243358024", "abc", "https://d.pcs.baidu.com/expired", ""},
		{"replaced", "1", "243358024", "abc", good, "file_mismatch"},
		{"changed size", "9007199254740993", "8", "abc", good, "file_mismatch"},
		{"changed hash", "9007199254740993", "243358024", "def", good, "file_mismatch"},
		{"untrusted", "9007199254740993", "243358024", "abc", "https://baidu.com.invalid/file", ""},
		{"no link", "9007199254740993", "243358024", "abc", "", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := adapterProvider(t, "baidu")
			s := baiduSignatureSession()
			f := model.File{ID: "9007199254740993", Name: "document.pptx", Size: 243358024, Hash: "abc", Meta: map[string]string{"remote_path": "/a + b/document.pptx"}}
			c := adapterClient(p, s, func(r *http.Request) (*http.Response, error) {
				if r.URL.Path != "/api/filemetas" || r.Method != "GET" || r.URL.Query().Get("dlink") != "0" || r.URL.Query().Get("target") != `["/a + b/document.pptx"]` {
					t.Fatal("unexpected metadata query", r.URL.Path)
				}
				return adapterJSON(fmt.Sprintf(`{"errno":0,"info":[{"fs_id":%s,"isdir":0,"path":"/a + b/document.pptx","size":%s,"md5":"%s","dlink":"%s"}]}`, tc.id, tc.size, tc.md5, tc.link)), nil
			})
			d, err := p.Resolve(context.Background(), c, s, model.Source{Provider: "baidu", URL: "https://pan.baidu.com/disk/main"}, f)
			if tc.want != "" {
				adapterError(t, err, tc.want)
				return
			}
			if err != nil || d.URL != good || d.File.ID != f.ID || d.Header["User-Agent"] != "pan.baidu.com" {
				t.Fatal("wrong personal download", err)
			}
		})
	}
}
