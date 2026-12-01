package netdisk

import (
	"context"
	"net/url"
	"strings"

	model "github.com/GopeedLab/gopeed/pkg/protocol/netdisk"
)

type urlWithHost struct{ host string }

func (u *urlWithHost) URL() *url.URL {
	return &url.URL{Scheme: "https", Host: u.host, Path: "/"}
}

func (p *baiduProvider) VerifyAccount(ctx context.Context, c *APIClient, s *Session) (*VerifiedAccount, error) {
	if s == nil {
		return nil, LoginRequired(p.Info().Name)
	}
	token := sessionValue(s, "access_token", "accessToken", "baidu_access_token")
	if token == "" && !baiduCookieAuth(c) {
		return nil, LoginRequired(p.Info().Name)
	}
	src := model.Source{Provider: "baidu", URL: "https://pan.baidu.com/disk/home"}
	h := requestHeaders(s, src)
	h["Referer"] = "https://pan.baidu.com/disk/home"
	h["Origin"] = "https://pan.baidu.com"

	uinfoURL := query("https://pan.baidu.com/rest/2.0/xpan/nas", values(map[string]string{
		"method": "uinfo", "clienttype": "0", "app_id": "250528", "web": "1",
	}))
	if token != "" {
		uinfoURL = query("https://pan.baidu.com/rest/2.0/xpan/nas", values(map[string]string{
			"method": "uinfo", "access_token": token,
		}))
	}
	r, err := apiJSON(ctx, c, "GET", uinfoURL, nil, h)
	if err == nil {
		if codeErr := checkResponse(r, "errno", "0"); codeErr == nil {
			uk := strings.TrimSpace(first(r, "uk", "uk_str"))
			if uk != "" && strings.Trim(uk, "0123456789") == "" {
				name := strings.TrimSpace(first(r, "netdisk_name", "baidu_name", "username"))
				return &VerifiedAccount{
					AccountID:        uk,
					IdentityVerified: true,
					DisplayName:      name,
					SupportsPersist:  true,
				}, nil
			}
		} else if isExplicitAccountAuthError(codeErr) {
			return nil, codeErr
		}
	} else if isExplicitAccountAuthError(err) || isTransientAccountError(err) {
		return nil, err
	}

	// Fallback: web loginStatus endpoint when cookie auth is used.
	statusURL := query("https://pan.baidu.com/api/loginStatus", values(map[string]string{
		"clienttype": "0", "app_id": "250528", "web": "1", "channel": "chunlei",
	}))
	r2, err2 := apiJSON(ctx, c, "GET", statusURL, nil, h)
	if err2 != nil {
		return nil, err2
	}
	if codeErr := checkResponse(r2, "errno", "0"); codeErr != nil {
		return nil, codeErr
	}
	loginInfo := obj(r2["login_info"])
	uk := strings.TrimSpace(first(loginInfo, "uk_str", "uk"))
	if uk == "" || strings.Trim(uk, "0123456789") != "" {
		return nil, LoginRequired(p.Info().Name)
	}
	name := strings.TrimSpace(first(loginInfo, "username", "netdisk_name", "baidu_name"))
	return &VerifiedAccount{
		AccountID:        uk,
		IdentityVerified: true,
		DisplayName:      name,
		SupportsPersist:  true,
	}, nil
}

func (p *quarkProvider) VerifyAccount(ctx context.Context, c *APIClient, s *Session) (*VerifiedAccount, error) {
	if p.uc {
		return nil, Fail("unsupported", "UC网盘暂未启用长期账号持久化")
	}
	if s == nil || len(s.Capture.Cookies) == 0 {
		return nil, LoginRequired(p.Info().Name)
	}
	src := model.Source{Provider: "quark", URL: "https://pan.quark.cn/"}
	info, err := apiJSON(ctx, c, "GET", "https://pan.quark.cn/account/info?fr=pc&platform=pc", nil, requestHeaders(s, src))
	if err != nil {
		return nil, err
	}
	if !yes(info["success"]) {
		return nil, LoginRequired(p.Info().Name)
	}
	data := obj(info["data"])
	if len(data) == 0 {
		return nil, LoginRequired(p.Info().Name)
	}
	displayName := strings.TrimSpace(first(data, "nickname", "nick_name", "name"))
	uid := quarkIdentityData(data)

	// Confirm the cookie is also accepted on drive-pc.quark.cn and absorb any
	// server-rotated __puus cookie via APIClient's Set-Cookie hook.
	memberResp, memberErr := apiJSON(ctx, c, "GET", query(p.endpoint("/member"), values(map[string]string{
		"fetch_subscribe": "true", "_ch": "home",
	})), nil, p.headers(s, src))
	if memberErr != nil {
		return nil, memberErr
	}
	if codeErr := checkResponse(memberResp, "code", "0"); codeErr != nil {
		return nil, codeErr
	}
	if uid == "" {
		memberData := obj(memberResp["data"])
		uid = quarkIdentityData(memberData)
	}
	return &VerifiedAccount{
		AccountID:        uid,
		IdentityVerified: uid != "",
		DisplayName:      displayName,
		SupportsPersist:  true,
	}, nil
}
