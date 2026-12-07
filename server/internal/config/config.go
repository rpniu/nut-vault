// Package config 读取并校验服务端运行配置。
//
// 所有配置项来自环境变量，未设置或为空字符串时使用默认值。
// 取值非法时返回错误并指明变量名，由入口决定终止启动，不做静默回退。
package config

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
)

// 默认值。
const (
	DefaultPort        = "8080"
	DefaultDataDir     = "data"
	DefaultDBName      = "nutvault.db"
	DefaultMaxUploadMB = 2048 // 单文件上限 2 GB（决策 43）
)

// ChunkSize 是分片上传的分片大小，固定 5 MB（决策 73）。
const ChunkSize int64 = 5 << 20

// 数据目录内的固定子目录名。
const (
	ThumbsDirName  = ".thumbs"  // 缩略图缓存
	PendingDirName = ".pending" // 待审核文件
	UploadsDirName = ".uploads" // 分片上传会话
)

// Config 是服务端启动所需的全部配置项。
type Config struct {
	// Port 是监听端口，取值范围 1~65535。
	Port string
	// DataDir 是资源文件根目录，物理文件为唯一真相（决策 1）。
	DataDir string
	// DBPath 是 SQLite 元数据库路径。
	DBPath string
	// MaxUploadBytes 是单文件上传上限，单位字节。
	MaxUploadBytes int64
	// JWTSecret 是 access token 的签名密钥。
	JWTSecret string
	// JWTSecretGenerated 标记密钥由进程随机生成，即未配置 NUTVAULT_JWT_SECRET。
	// 此时进程重启后此前签发的 access token 全部失效，客户端需用 refresh token 续期。
	JWTSecretGenerated bool
}

// Load 从进程环境变量读取配置。
func Load() (*Config, error) {
	return load(os.LookupEnv)
}

// EnsureDirs 创建运行所需的数据目录，目录已存在时不报错。
//
// 创建数据目录本身与三个固定子目录：缩略图缓存、待审核文件、分片上传会话。
// 元数据库所在目录一并创建，数据库可被配置到数据目录之外。
func (c *Config) EnsureDirs() error {
	dirs := []string{
		c.DataDir,
		filepath.Join(c.DataDir, ThumbsDirName),
		filepath.Join(c.DataDir, PendingDirName),
		filepath.Join(c.DataDir, UploadsDirName),
		filepath.Dir(c.DBPath),
	}

	for _, dir := range dirs {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return fmt.Errorf("创建目录 %s 失败: %w", dir, err)
		}
	}
	return nil
}

// load 按给定的查找函数读取配置，便于测试注入环境。
func load(lookup func(string) (string, bool)) (*Config, error) {
	cfg := &Config{
		Port:    DefaultPort,
		DataDir: DefaultDataDir,
	}

	if v := get(lookup, "PORT"); v != "" {
		cfg.Port = v
	}
	if err := validatePort(cfg.Port); err != nil {
		return nil, err
	}

	if v := get(lookup, "NUTVAULT_DATA_DIR"); v != "" {
		cfg.DataDir = v
	}

	// 未显式指定数据库路径时，数据库跟随数据目录，备份数据目录即备份全部状态。
	cfg.DBPath = filepath.Join(cfg.DataDir, DefaultDBName)
	if v := get(lookup, "NUTVAULT_DB"); v != "" {
		cfg.DBPath = v
	}

	maxUploadMB := int64(DefaultMaxUploadMB)
	if v := get(lookup, "NUTVAULT_MAX_UPLOAD_MB"); v != "" {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			return nil, fmt.Errorf("NUTVAULT_MAX_UPLOAD_MB 必须为整数: %q", v)
		}
		if n <= 0 {
			return nil, fmt.Errorf("NUTVAULT_MAX_UPLOAD_MB 必须大于 0: %d", n)
		}
		maxUploadMB = n
	}
	cfg.MaxUploadBytes = maxUploadMB << 20

	if v := get(lookup, "NUTVAULT_JWT_SECRET"); v != "" {
		cfg.JWTSecret = v
	} else {
		secret, err := randomSecret()
		if err != nil {
			return nil, fmt.Errorf("生成 JWT 密钥失败: %w", err)
		}
		cfg.JWTSecret = secret
		cfg.JWTSecretGenerated = true
	}

	return cfg, nil
}

// get 返回环境变量的值，未设置或为空字符串时返回空串。
func get(lookup func(string) (string, bool), key string) string {
	if v, ok := lookup(key); ok {
		return v
	}
	return ""
}

func validatePort(port string) error {
	n, err := strconv.Atoi(port)
	if err != nil || n < 1 || n > 65535 {
		return fmt.Errorf("PORT 必须为 1~65535 的整数: %q", port)
	}
	return nil
}

// randomSecret 生成 32 字节随机密钥，以十六进制字符串返回。
func randomSecret() (string, error) {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return hex.EncodeToString(buf), nil
}
