package torrent

import (
	"errors"

	"github.com/anacrolix/torrent/metainfo"
)

// CheckLocalMetadata validates the layout before a local supplement is
// committed to a live torrent. Never add announce URLs, peers or web seeds.
func CheckLocalMetadata(mi *metainfo.MetaInfo) error {
	info, err := mi.UnmarshalInfo()
	if err != nil {
		return err
	}
	if err = validateInfo(&info); err != nil {
		return err
	}
	if info.HasV2() {
		// Reject missing or surplus hashes before changing a live torrent.
		expected := make(map[string]int64)
		info.FileTree.Walk(nil, func(_ []string, ft *metainfo.FileTree) {
			if !ft.IsDir() && ft.File.Length > info.PieceLength {
				expected[ft.File.PiecesRoot] = 1 + (ft.File.Length-1)/info.PieceLength
			}
		})
		if len(expected) != len(mi.PieceLayers) {
			return errors.New("unexpected piece layers")
		}
		for key, count := range expected {
			if int64(len(mi.PieceLayers[key])) != 32*count {
				return errors.New("invalid piece layer size")
			}
		}
		return metainfo.ValidatePieceLayers(mi.PieceLayers, &info.FileTree, info.PieceLength)
	}
	return nil
}

// InstallLocalMetadata only wins if the swarm is still waiting for info.
// Publish v2 layers and info in a single client critical section.
func (t *Torrent) InstallLocalMetadata(mi *metainfo.MetaInfo) error {
	t.cl.lock()
	defer t.cl.unlock()
	if t.closed.IsSet() || t.haveInfo() {
		return errors.New("torrent no longer waiting")
	}
	return t.setInfoBytesLocked(mi.InfoBytes, mi.PieceLayers)
}
