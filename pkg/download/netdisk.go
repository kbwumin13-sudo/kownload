package download

import (
	"github.com/GopeedLab/gopeed/internal/controller"
	cloud "github.com/GopeedLab/gopeed/internal/netdisk"
	"github.com/GopeedLab/gopeed/internal/protocol/netdisk"
	"github.com/GopeedLab/gopeed/pkg/base"
	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

func (d *Downloader) NetdiskService() *cloud.Service {
	for _, m := range d.cfg.FetchManagers {
		if n, ok := m.(*netdisk.FetcherManager); ok {
			if n.Service == nil {
				n.Build()
			}
			return n.Service
		}
	}
	return nil
}
func (d *Downloader) NetdiskController() *controller.Controller { return d.protocolController("http") }

func (d *Downloader) matchesPreparedNetdiskOperation(id, hash string) bool {
	service := d.NetdiskService()
	if service == nil {
		return false
	}
	op, err := service.GetPreparedOperation(id)
	if err != nil {
		return false
	}
	_, preparedHash, err := canonicalBatch(BatchOperationRequest{
		Version: 1, OperationID: id, Reqs: op.Prepared.Reqs,
	})
	return err == nil && preparedHash == hash
}

// AuthorizeBaiduCopy selects existing failed or paused tasks. It creates no
// task and performs no network IO; the normal Continue path owns the transfer.
func (d *Downloader) AuthorizeBaiduCopy(sessionID string, taskIDs []string) error {
	service := d.NetdiskService()
	if service == nil || len(taskIDs) == 0 || len(taskIDs) > 10000 {
		return cloud.Fail("invalid_batch", "请选择有效的原网盘任务")
	}
	extras := make([]*model.ReqExtra, 0, len(taskIDs))
	for _, id := range taskIDs {
		task := d.getTask(id)
		if task == nil {
			return ErrTaskNotFound
		}
		if err := d.checkTaskRecovery(task); err != nil {
			return err
		}
		current := task.clone()
		if current.creationHeld() || current.handoffHeld() || current.Protocol != "netdisk" ||
			(current.Status != base.DownloadStatusError && current.Status != base.DownloadStatusPause) ||
			current.Meta == nil || current.Meta.Req == nil {
			return cloud.Fail("invalid_batch", "只有暂停或失败的原网盘任务可转存恢复")
		}
		req := current.Meta.Req
		if err := base.ParseReqExtra[model.ReqExtra](req); err != nil {
			return cloud.Fail("invalid_batch", "原网盘任务缺少文件信息")
		}
		extra, ok := req.Extra.(*model.ReqExtra)
		if !ok || extra == nil || extra.Provider != "baidu" {
			return cloud.Fail("invalid_batch", "只支持百度网盘分享转存恢复")
		}
		extras = append(extras, extra)
	}
	return service.AuthorizeBaiduCopy(sessionID, extras)
}
