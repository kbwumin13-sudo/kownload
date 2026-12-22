package download

import (
	"errors"
	"os"

	"github.com/GopeedLab/gopeed/internal/protocol/qbtrial"
	"github.com/GopeedLab/gopeed/pkg/base"
)

// CreatePublicQB is only exposed on the authenticated desktop Unix listener.
// Never infer an external engine or a proxy override from a magnet parameter.
func (d *Downloader) CreatePublicQB(uri, dir string) (string, error) {
	if d.closed.Load() {
		return "", errors.New("下载服务已关闭")
	}
	opts, err := d.initOptions(&base.Options{Path: dir})
	if err != nil {
		return "", err
	}
	binding, err := qbtrial.Reserve(opts.Path, uri)
	if err != nil {
		return "", err
	}
	opts.Path = binding.Root
	fm := qbtrial.Managed(binding)
	f := fm.Build()
	d.setupFetcher(fm, f)
	f.Meta().Req = &base.Request{URL: uri, Protocol: "bt"}
	f.Meta().Opts = opts
	id, err := d.createWithManager(f, fm, binding)
	if id == "" {
		_ = os.Remove(binding.Root)
	}
	return id, err
}
