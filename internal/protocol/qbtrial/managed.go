package qbtrial

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/metainfo"
)

// Reservation is stored with the task. WebUI credentials and process IDs are
// deliberately absent. A task cannot silently migrate to the built-in writer.
type Reservation struct {
	Root     string `json:"root"`
	Hash     string `json:"hash"`
	Identity string `json:"identity"`
}

type checkpoint struct {
	Info     []byte           `json:"info,omitempty"`
	Progress fetcher.Progress `json:"progress,omitempty"`
}

var errEngine = errors.New("未找到经过验证的 qBittorrent 5.2.3（Apple Silicon），请检查安装或使用内置引擎")
var errLayout = errors.New("qBittorrent 下载目录或文件已变更，请核对原目录后重试")

func publicHash(uri string) (string, error) {
	u, err := url.Parse(uri)
	if err != nil || u.Scheme != "magnet" || u.Fragment != "" || !strings.HasPrefix(uri, "magnet:?") || len(uri) > 4096 {
		return "", errScope
	}
	params, err := url.ParseQuery(u.RawQuery)
	if err != nil || len(params["xt"]) != 1 || len(params["dn"]) > 1 {
		return "", errScope
	}
	for k := range params {
		if k != "xt" && k != "dn" {
			return "", errScope
		}
	}
	m, err := metainfo.ParseMagnetV2Uri(uri)
	if err != nil || !m.InfoHash.Ok || m.InfoHash.Value.IsZero() || m.V2InfoHash.Ok || len(m.Params) != 0 || len(m.Trackers) > 0 {
		return "", errors.New("此模式仅接受公开的 v1 纯磁力链接，可保留显示名")
	}
	return m.InfoHash.Value.String(), nil
}

func Reserve(parent, uri string) (*Reservation, error) {
	h, err := publicHash(uri)
	if err != nil {
		return nil, err
	}

	if !filepath.IsAbs(parent) {
		return nil, errLayout
	}
	base, err := filepath.EvalSymlinks(parent)
	if err != nil {
		return nil, errLayout
	}
	dir, err := os.MkdirTemp(base, "Kownload-qB-"+h[:8]+"-")
	if err != nil {
		return nil, errLayout
	}
	id, err := directoryIdentity(dir)
	if err != nil {
		_ = os.Remove(dir)
		return nil, err
	}
	return &Reservation{Root: dir, Hash: h, Identity: id}, nil
}

func Managed(r *Reservation) *FetcherManager { return &FetcherManager{managed: r} }

// Check binds a resume or a destructive operation to the original directory.
func (r *Reservation) Check(uri, root string) error {
	h, e := publicHash(uri)
	if e != nil || h != r.Hash || root != r.Root || !filepath.IsAbs(root) || !strings.HasPrefix(filepath.Base(root), "Kownload-qB-"+h[:8]+"-") {
		return errLayout
	}
	real, e := filepath.EvalSymlinks(root)
	if e != nil || real != root {
		return errLayout
	}
	id, e := directoryIdentity(root)
	if e != nil || r.Identity == "" || id != r.Identity {
		return errLayout
	}
	return filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.Type()&fs.ModeSymlink != 0 || (!d.IsDir() && !d.Type().IsRegular()) {
			return errLayout
		}
		if !d.IsDir() && !singleLink(path) {
			return errLayout
		}
		return nil
	})
}

func (f *Fetcher) verifyManaged(ctx context.Context) error {
	var data []byte
	if err := f.s.call(ctx, "export?hash="+f.s.Hash, nil, "", &data); err != nil {
		return err
	}
	body := validatedExport(f.meta.Req.URL, data)
	if len(body) == 0 {
		return errors.New("种子不是可验证的公开 v1 资源，请使用原始种子和内置引擎")
	}
	mi, err := metainfo.Load(bytes.NewReader(body))
	if err != nil || torrent.CheckLocalMetadata(mi) != nil {
		return errLayout
	}
	if err = f.manager.managed.Check(f.meta.Req.URL, f.s.Root); err != nil {
		return err
	}
	if len(body) <= 2<<20 {
		f.cachedInfo = body
	}
	f.sourceBytes = body
	return nil
}

func (f *Fetcher) releaseEngine() {
	f.op.Lock()
	defer f.op.Unlock()
	f.stopManagedLocked()
}

func (f *Fetcher) stopManagedLocked() {
	if f.s != nil && f.s.terminate != nil {
		f.started = false
		f.s.terminate()
		f.s = nil
	}
}

func fingerprint(uri string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(uri))) }

// A desktop profile owns a complete qB process. Only one may be live at a
// time. Wait outside the fetcher lock, so pause and shutdown stay responsive.
var engineSlot = make(chan struct{}, 1)

func (f *Fetcher) acquireForRun(ctx context.Context, req *base.Request, opts *base.Options) error {
	if f.manager.managed != nil {
		select {
		case engineSlot <- struct{}{}:
		case <-ctx.Done():
			return ctx.Err()
		case <-f.closed:
			return context.Canceled
		}
	}
	f.op.Lock()
	defer f.op.Unlock()
	var err error
	select {
	case <-f.closed:
		err = context.Canceled
	case <-ctx.Done():
		err = ctx.Err()
	default:
		err = f.acquire(ctx, req, opts)
	}
	if f.manager.managed != nil {
		if err != nil {
			<-engineSlot
		} else {
			terminate := f.s.terminate
			f.s.terminate = func() {
				terminate()
				<-engineSlot
			}
		}
	}
	return err
}
