package api

import (
	"net/http"
	"strings"
	"testing"
)

// sampleSecret 返回一份合法的密文请求体。
func sampleSecret() secretDTO {
	return secretDTO{
		Cipher:     "aes-256-gcm",
		KDF:        "pbkdf2-sha256",
		Iterations: 210000,
		Salt:       "c2FsdC1iYXNlNjQ=",
		Nonce:      "bm9uY2UtMTI=",
		Ciphertext: "Y2lwaGVydGV4dC1ibG9i",
	}
}

func TestSecretLifecycle(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/pack.zip", "x")

	// 未托管时返回 404。
	missing := request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, access)
	if missing.Code != http.StatusNotFound {
		t.Fatalf("未托管状态码 = %d, 期望 404", missing.Code)
	}
	if got := decodeBody(t, missing)["error"]; got != "该资源未托管密码" {
		t.Errorf("错误文案 = %v", got)
	}

	put := request(t, srv, http.MethodPut, "/api/resources/"+file.ID+"/secret", sampleSecret(), access)
	if put.Code != http.StatusNoContent {
		t.Fatalf("保存状态码 = %d, 期望 204, 响应: %s", put.Code, put.Body.String())
	}

	get := request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, access)
	if get.Code != http.StatusOK {
		t.Fatalf("读取状态码 = %d, 期望 200", get.Code)
	}
	body := decodeBody(t, get)
	want := sampleSecret()
	if body["cipher"] != want.Cipher || body["kdf"] != want.KDF ||
		body["iterations"] != float64(want.Iterations) ||
		body["salt"] != want.Salt || body["nonce"] != want.Nonce ||
		body["ciphertext"] != want.Ciphertext {
		t.Errorf("响应体 = %s", get.Body.String())
	}

	// 覆盖保存。
	updated := sampleSecret()
	updated.Ciphertext = "bmV3LWNpcGhlcnRleHQ="
	updated.Iterations = 100000
	if rec := request(t, srv, http.MethodPut, "/api/resources/"+file.ID+"/secret", updated, access); rec.Code != http.StatusNoContent {
		t.Fatalf("覆盖状态码 = %d", rec.Code)
	}
	after := decodeBody(t, request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, access))
	if after["ciphertext"] != "bmV3LWNpcGhlcnRleHQ=" || after["iterations"] != float64(100000) {
		t.Errorf("覆盖后 = %v", after)
	}

	// 删除后再读取返回 404，重复删除仍为 204。
	del := request(t, srv, http.MethodDelete, "/api/resources/"+file.ID+"/secret", nil, access)
	if del.Code != http.StatusNoContent {
		t.Fatalf("删除状态码 = %d, 期望 204", del.Code)
	}
	if rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, access); rec.Code != http.StatusNotFound {
		t.Errorf("删除后读取状态码 = %d, 期望 404", rec.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/resources/"+file.ID+"/secret", nil, access); rec.Code != http.StatusNoContent {
		t.Errorf("重复删除状态码 = %d, 期望 204", rec.Code)
	}
}

func TestSecretValidation(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/pack.zip", "x")

	cases := []struct {
		name   string
		mutate func(*secretDTO)
	}{
		{"缺少 cipher", func(s *secretDTO) { s.Cipher = "" }},
		{"缺少 kdf", func(s *secretDTO) { s.KDF = "" }},
		{"缺少 salt", func(s *secretDTO) { s.Salt = "" }},
		{"缺少 nonce", func(s *secretDTO) { s.Nonce = "" }},
		{"缺少 ciphertext", func(s *secretDTO) { s.Ciphertext = "" }},
		{"iterations 为零", func(s *secretDTO) { s.Iterations = 0 }},
		{"iterations 为负", func(s *secretDTO) { s.Iterations = -1 }},
		{"字段超长", func(s *secretDTO) { s.Ciphertext = strings.Repeat("a", maxSecretFieldLen+1) }},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			body := sampleSecret()
			tc.mutate(&body)
			rec := request(t, srv, http.MethodPut, "/api/resources/"+file.ID+"/secret", body, access)
			if rec.Code != http.StatusBadRequest {
				t.Errorf("状态码 = %d, 期望 400, 响应: %s", rec.Code, rec.Body.String())
			}
		})
	}

	// 校验失败不应写入。
	if rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, access); rec.Code != http.StatusNotFound {
		t.Errorf("校验失败后不应写入, 状态码 = %d", rec.Code)
	}
}

func TestSecretNotFoundAndUnauthorized(t *testing.T) {
	srv, au, _ := newTestServer(t)
	access, _ := loginAs(t, srv, au, "alice", "secret123", "user")
	file := seedFile(t, srv, "/pack.zip", "x")

	for _, method := range []string{http.MethodGet, http.MethodPut, http.MethodDelete} {
		rec := request(t, srv, method, "/api/resources/deadbeef/secret", sampleSecret(), access)
		if rec.Code != http.StatusNotFound {
			t.Errorf("%s 不存在的资源状态码 = %d, 期望 404", method, rec.Code)
		}
	}

	if rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录状态码 = %d, 期望 401", rec.Code)
	}
	if rec := request(t, srv, http.MethodPut, "/api/resources/"+file.ID+"/secret", sampleSecret(), ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("未登录保存状态码 = %d, 期望 401", rec.Code)
	}
}

// TestSecretFollowsResourceLifecycle 覆盖资源删除后托管密码一并清除。
func TestSecretFollowsResourceLifecycle(t *testing.T) {
	srv, au, _ := newTestServer(t)
	admin, _ := loginAs(t, srv, au, "root", "adminpass", "admin")
	file := seedFile(t, srv, "/pack.zip", "x")

	if rec := request(t, srv, http.MethodPut, "/api/resources/"+file.ID+"/secret", sampleSecret(), admin); rec.Code != http.StatusNoContent {
		t.Fatalf("保存状态码 = %d", rec.Code)
	}
	if rec := request(t, srv, http.MethodDelete, "/api/resources/"+file.ID, nil, admin); rec.Code != http.StatusNoContent {
		t.Fatalf("删除资源状态码 = %d", rec.Code)
	}

	// 资源已删除，读取返回 404。
	if rec := request(t, srv, http.MethodGet, "/api/resources/"+file.ID+"/secret", nil, admin); rec.Code != http.StatusNotFound {
		t.Errorf("删除后状态码 = %d, 期望 404", rec.Code)
	}
}
