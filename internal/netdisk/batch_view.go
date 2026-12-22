package netdisk

import (
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
	"strings"
)

// MemberCounts projects only the size of the original, validated selection.
// Never infer membership from a URL, directory name or visible task count.
func (s *Service) MemberCounts(requests map[string]*model.ReqExtra) map[string]int {
	s.mu.Lock()
	defer s.mu.Unlock()
	counts := make(map[string]int)
	indexes := make(map[string]map[string]model.File)
	for id, e := range requests {
		if e == nil || !e.Deferred || e.BatchID == "" || e.File.ID == "" {
			continue
		}
		b := s.batches[e.BatchID]
		if b == nil || len(b.Files) < 2 || b.Source != e.Source || e.Provider != b.Source.Provider || b.AccountID != e.AccountID || b.AccountConnectionID != e.AccountConnectionID {
			continue
		}
		index, ok := indexes[e.BatchID]
		if !ok {
			index = make(map[string]model.File, len(b.Files))
			for _, file := range b.Files {
				if _, dup := index[file.ID]; dup || file.IsDir || file.ID == "" {
					index = nil
					break
				}
				index[file.ID] = file
			}
			indexes[e.BatchID] = index
		}
		file, ok := index[e.File.ID]
		if ok && file.Name == e.File.Name && file.Path == e.File.Path && !e.File.IsDir && (file.Size == 0 || file.Size == e.File.Size) && (file.Hash == "" || strings.EqualFold(file.Hash, e.File.Hash)) {
			counts[id] = len(b.Files)
		}
	}
	return counts
}
