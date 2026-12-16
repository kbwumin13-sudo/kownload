package netdisk

import (
	"fmt"
	"testing"

	cloud "github.com/GopeedLab/gopeed/internal/netdisk"
	"github.com/GopeedLab/gopeed/internal/transfer"
)

func TestDriveFailurePhaseOnlyPublishesFixedReasons(t *testing.T) {
	for code, want := range map[string]string{
		"transfer_consent_required": "网盘需要转存许可",
		"login_required":            "网盘需要重新连接",
		"verification_required":     browserVerificationPhase,
		"network_error":             "网盘连接中断",
		"rate_limited":              "等待网盘接口冷却",
		"quota_exceeded":            "网盘空间或流量不足",
		"transfer_failed":           "网盘转存待核对",
		"file_mismatch":             "网盘来源已变化",
		"unknown":                   "下载失败",
	} {
		if got := failurePhase(fmt.Errorf("wrapped: %w", cloud.Fail(code, "private https://fixture.invalid/token"))); got != want {
			t.Errorf("%s: got %s, want %s", code, got, want)
		}
	}
	if failurePhase(transfer.ErrRecoveryExhausted) != "网盘自动重试已用完" {
		t.Error("missing explicit retry action")
	}
}
