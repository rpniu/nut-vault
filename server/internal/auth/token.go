package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"strconv"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// issuer 是 access token 的签发方标识。
const issuer = "nutvault"

// refreshTokenBytes 是 refresh token 的随机字节数，编码后为 64 位十六进制。
const refreshTokenBytes = 32

// Claims 是 access token 的载荷。
type Claims struct {
	UserID   int64  `json:"uid"`
	Username string `json:"username"`
	Role     string `json:"role"`
	// MustChangePassword 随 token 携带待改密标记（决策 24），供中间件拦截时免查库。
	// 改密后签发的 token 该字段为 false，故客户端改密后需重新登录。
	MustChangePassword bool `json:"mcp"`
	// TokenVersion 用于实时吊销：与库中 users.token_version 不一致时立即拒绝（T7-2）。
	TokenVersion int `json:"tv"`
	jwt.RegisteredClaims
}

// Tokens 是一次登录或续期签发的凭证。
type Tokens struct {
	AccessToken  string
	RefreshToken string
	// ExpiresIn 是 access token 的有效期（秒），对应契约中的 expires_in。
	ExpiresIn int64
}

// signAccess 为用户签发 access token。
func (s *Service) signAccess(u *User) (string, error) {
	now := s.now()
	claims := Claims{
		UserID:             u.ID,
		Username:           u.Username,
		Role:               u.Role,
		MustChangePassword: u.MustChangePassword,
		TokenVersion:       u.TokenVersion,
		RegisteredClaims: jwt.RegisteredClaims{
			Issuer:    issuer,
			Subject:   strconv.FormatInt(u.ID, 10),
			IssuedAt:  jwt.NewNumericDate(now),
			NotBefore: jwt.NewNumericDate(now),
			ExpiresAt: jwt.NewNumericDate(now.Add(s.accessTTL)),
		},
	}

	signed, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(s.secret)
	if err != nil {
		return "", fmt.Errorf("签发 access token 失败: %w", err)
	}
	return signed, nil
}

// Verify 验证 access token 并返回其载荷。
//
// 过期返回 ErrTokenExpired，其余解析或签名问题返回 ErrTokenInvalid。
func (s *Service) Verify(token string) (*Claims, error) {
	claims := &Claims{}
	parsed, err := jwt.ParseWithClaims(token, claims, func(t *jwt.Token) (any, error) {
		// 只接受 HMAC 签名，防止算法混淆。
		if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
			return nil, fmt.Errorf("不支持的签名算法 %v", t.Header["alg"])
		}
		return s.secret, nil
	}, jwt.WithIssuer(issuer), jwt.WithExpirationRequired(), jwt.WithTimeFunc(s.now))

	if err != nil {
		if errors.Is(err, jwt.ErrTokenExpired) {
			return nil, ErrTokenExpired
		}
		return nil, fmt.Errorf("%w: %v", ErrTokenInvalid, err)
	}
	if !parsed.Valid {
		return nil, ErrTokenInvalid
	}
	return claims, nil
}

// newRefreshToken 生成随机 refresh token 明文。
func newRefreshToken() (string, error) {
	buf := make([]byte, refreshTokenBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", fmt.Errorf("生成 refresh token 失败: %w", err)
	}
	return hex.EncodeToString(buf), nil
}

// hashToken 计算 refresh token 的存储哈希。库中不保存明文。
func hashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

// issueTokens 为用户签发一对凭证，并返回 refresh token 明文。
func (s *Service) issueTokens(u *User) (*Tokens, error) {
	access, err := s.signAccess(u)
	if err != nil {
		return nil, err
	}
	refresh, err := newRefreshToken()
	if err != nil {
		return nil, err
	}
	return &Tokens{
		AccessToken:  access,
		RefreshToken: refresh,
		ExpiresIn:    int64(s.accessTTL / time.Second),
	}, nil
}
