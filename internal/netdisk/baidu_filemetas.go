package netdisk

import (
	"context"
	"encoding/json"
	"path"
	"strconv"

	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

// The signed /api/download endpoint can return a link that PCS already
// considers expired (31360). Even filemetas links may fail with 31362.
// Validate the path against the frozen file, then let PCS serve the file
// under the existing account. Never forward cookies to the redirect.
func (p *baiduProvider) webFileMetadata(ctx context.Context, c *APIClient, s *Session, f model.File, remote string) (*Download, error) {
	if remote != "" && (!path.IsAbs(remote) || path.Clean(remote) != remote || path.Base(remote) != f.Name) {
		return nil, Fail("file_mismatch", "百度个人盘文件路径与所选文件不符")
	}
	key, value := "target", remote
	if value == "" {
		key, value = "fsids", f.ID
	}
	target, _ := json.Marshal([]string{value})
	h := requestHeaders(s, model.Source{URL: "https://pan.baidu.com/disk/main"})
	h["Referer"] = "https://pan.baidu.com/disk/main"
	r, err := apiJSON(ctx, c, "GET", query("https://pan.baidu.com/api/filemetas", values(map[string]string{
		key: string(target), "dlink": "0", "web": "1", "channel": "chunlei", "app_id": "250528", "clienttype": "0",
	})), nil, h)
	if err != nil {
		return nil, err
	}
	if err = checkResponse(r, "errno", "0"); err != nil {
		return nil, err
	}
	info := items(r["info"])
	if len(info) != 1 {
		return nil, Fail("file_mismatch", "百度个人盘未返回唯一的文件信息，请刷新目录")
	}
	m := obj(info[0])
	if remote == "" {
		remote = str(m["path"])
		if !path.IsAbs(remote) || path.Clean(remote) != remote || path.Base(remote) != f.Name {
			return nil, Fail("file_mismatch", "百度文件名称或路径已变化，请刷新目录")
		}
	}
	size, err := strconv.ParseInt(str(m["size"]), 10, 64)
	if str(m["fs_id"]) != f.ID || str(m["path"]) != remote || str(m["isdir"]) != "0" || err != nil || size < 0 ||
		(f.Size > 0 && size != f.Size) || !sameBaiduDigest(f.Hash, str(m["md5"])) {
		return nil, Fail("file_mismatch", "百度个人盘文件身份、大小或摘要已变化，请刷新目录")
	}
	raw := query("https://pcs.baidu.com/rest/2.0/pcs/file", values(map[string]string{
		"method": "download", "app_id": "250528", "path": remote,
	}))
	f.Size = size
	if f.Hash == "" {
		f.Hash = str(m["md5"])
	}
	return download(c, s, f, raw, p.headers(s, model.Source{URL: "https://pan.baidu.com/disk/main"}), nil)
}
