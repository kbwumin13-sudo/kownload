package bt

import (
	"bytes"
	"errors"
	"slices"
	"strings"

	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/metainfo"
)

const MaxSupplementBytes = 8 << 20

var ErrNotWaiting = errors.New("原任务未在等待种子信息，请刷新任务状态")
var errInvalidSupplement = errors.New("无法读取完整种子文件，请选择原始 .torrent 文件")
var errWrongSupplement = errors.New("所选种子与原磁力链接的资源标识不一致")

// Only the verified info dictionary and v2 piece layers belong to this task.
// In particular a file picked as a supplement cannot change the network route,
// trackers, peers, user selection, output path or request URL.
func checkedSupplement(raw []byte, magnet *torrent.TorrentSpec) (*metainfo.MetaInfo, error) {
	if len(raw) == 0 || len(raw) > MaxSupplementBytes {
		return nil, errInvalidSupplement
	}
	mi, err := metainfo.Load(bytes.NewReader(raw))
	if err != nil || len(mi.InfoBytes) == 0 {
		return nil, errInvalidSupplement
	}
	candidate, err := torrent.TorrentSpecFromMetaInfoErr(mi)
	if err != nil {
		return nil, errInvalidSupplement
	}
	if magnet.InfoHash.IsZero() && !magnet.InfoHashV2.Ok ||
		!magnet.InfoHash.IsZero() && magnet.InfoHash != candidate.InfoHash ||
		magnet.InfoHashV2.Ok && magnet.InfoHashV2 != candidate.InfoHashV2 {
		return nil, errWrongSupplement
	}
	if !candidate.InfoHashV2.Ok {
		mi.PieceLayers = nil
	}
	if torrent.CheckLocalMetadata(mi) != nil {
		return nil, errInvalidSupplement
	}
	return mi, nil
}

func (f *Fetcher) SupplyMetadata(raw []byte) error {
	f.opMu.Lock()
	defer f.opMu.Unlock()
	t := f.heldTorrent
	if t == nil || f.torrentDropCtx.Err() != nil || f.torrentReady.Load() || f.meta.Req == nil {
		return ErrNotWaiting
	}
	original, err := torrent.TorrentSpecFromMagnetUri(f.meta.Req.URL)
	if err != nil {
		return ErrNotWaiting
	}
	mi, err := checkedSupplement(raw, original)
	if err != nil {
		return err
	}
	info, _ := mi.UnmarshalInfo()
	if info.Private != nil && *info.Private {
		allowed := mi.UpvertedAnnounceList().DistinctValues()
		if len(original.Trackers) == 0 || len(original.Trackers[0]) == 0 || len(original.PeerAddrs)+len(original.Webseeds)+len(original.Sources) != 0 {
			return errors.New("此私有资源需要原站点的 Tracker，请直接打开原始种子文件")
		}
		for _, tier := range original.Trackers {
			for _, tr := range tier {
				if !slices.Contains(allowed, tr) {
					return errors.New("私有种子的 Tracker 与磁力链接不一致，请直接打开原始种子文件")
				}
			}
		}
	}
	clean := &metainfo.MetaInfo{InfoBytes: mi.InfoBytes, PieceLayers: mi.PieceLayers}
	var buffer bytes.Buffer
	if err := clean.Write(&buffer); err != nil || buffer.Len() > MaxSupplementBytes {
		return errInvalidSupplement
	}
	lock.Lock()
	defer lock.Unlock()
	if ref := torrentRefs[t]; ref == nil || ref.count != 1 {
		return errors.New("有其他任务正在使用同一种子，请在其他预览结束后重试")
	}
	if err := t.InstallLocalMetadata(clean); err != nil {
		return ErrNotWaiting
	}
	f.seedMu.Lock()
	f.data.Supplement = buffer.Bytes()
	f.seedMu.Unlock()
	return nil
}

// Checkpoints are rewritten during transfer. Bound the optional cache and
// keep it separate from a user-provided supplement, which must fail closed.
const maxResumeMetadata = 256 << 10

func resumeMetadata(raw []byte, spec *torrent.TorrentSpec) bool {
	if len(raw) == 0 || len(raw) > maxResumeMetadata {
		return false
	}
	mi, err := checkedSupplement(raw, spec)
	if err != nil {
		return false
	}
	info, err := mi.UnmarshalInfo()
	if err != nil || (info.Private != nil && *info.Private) {
		return false
	}
	spec.InfoBytes, spec.PieceLayers = mi.InfoBytes, mi.PieceLayers
	return true
}

// Called under opMu only after the original magnet's identity was checked.
// Retain no extra URLs, peer list or per-session state from the metainfo.
func (f *Fetcher) rememberMagnet(t *torrent.Torrent) {
	if f.meta.Req == nil || !strings.HasPrefix(strings.ToLower(f.meta.Req.URL), "magnet:?") || len(f.data.Supplement) > 0 || len(f.data.ResumeMetadata) > 0 {
		return
	}
	info := t.Info()
	if info == nil || info.Private != nil && *info.Private || info.HasV2() && t.NumPieces() > maxResumeMetadata/32 {
		return
	}
	mi := t.Metainfo()
	if len(mi.InfoBytes) > maxResumeMetadata {
		return
	}
	clean := metainfo.MetaInfo{InfoBytes: mi.InfoBytes, PieceLayers: mi.PieceLayers}
	var buf bytes.Buffer
	if clean.Write(&buf) != nil || buf.Len() > maxResumeMetadata {
		return
	}
	spec, err := torrent.TorrentSpecFromMagnetUri(f.meta.Req.URL)
	if err != nil || !resumeMetadata(buf.Bytes(), spec) {
		return
	}
	f.seedMu.Lock()
	f.data.ResumeMetadata = buf.Bytes()
	f.seedMu.Unlock()
}
