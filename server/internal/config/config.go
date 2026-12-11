// Package config 读取并校验服务端运行配置。
//
// 配置来源有两处：.env 配置文件与进程环境变量，同名项以进程环境变量为准。
// 两者均未设置或值为空字符串时使用默认值。取值非法时返回错误并指明变量名，
// 由入口决定终止启动，不做静默回退。
package config

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"

	"github.com/joho/godotenv"
)

// 默认值。
const (
	DefaultPort        = "8080"
	DefaultDataDir     = "data"
	DefaultDBName      = "nutvault.db"
	DefaultMaxUploadMB = 2048 // 单文件上限 2 GB（决策 43）
	// DefaultTrashWarnMB 是回收站占用告警阈值（决策 45），默认 5 GB。
	DefaultTrashWarnMB = 5120
)

// DefaultEnvFile 是默认的配置文件名，按进程工作目录解析。
const DefaultEnvFile = ".env"

// EnvFileEnv 是指定配置文件路径的环境变量名，只能取自进程环境变量。
const EnvFileEnv = "NUTVAULT_ENV_FILE"

// ChunkSize 是分片上传的分片大小，固定 5 MB（决策 73）。
const ChunkSize int64 = 5 << 20

// 数据目录内的固定子目录名。
const (
	ThumbsDirName  = ".thumbs"  // 缩略图缓存
	PendingDirName = ".pending" // 待审核文件
	UploadsDirName = ".uploads" // 分片上传会话
	TrashDirName   = ".trash"   // 回收站
)

// Config 是服务端启动所需的全部配置项。
type Config struct {
	// Port 是监听端口，取值范围 1~65535。
	Port string
	// DataDir 是资源文件根目录，物理文件为唯一真相（决策 1）。
	DataDir string
	// DBDir 是元数据库所在目录，默认跟随 DataDir；配置 NUTVAULT_DB_DIR 后可与资源分卷。
	DBDir string
	// DBPath 是 SQLite 元数据库路径。
	DBPath string
	// MaxUploadBytes 是单文件上传上限，单位字节。
	MaxUploadBytes int64
	// TrashWarnBytes 是回收站占用告警阈值，单位字节；超过后在管理页顶部告警。
	TrashWarnBytes int64
	// JWTSecret 是 access token 的签名密钥。
	JWTSecret string
	// JWTSecretGenerated 标记密钥由进程随机生成，即未配置 NUTVAULT_JWT_SECRET。
	// 此时进程重启后此前签发的 access token 全部失效，客户端需用 refresh token 续期。
	JWTSecretGenerated bool
	// EnvFile 是本次实际加载到的配置文件路径，未找到配置文件时为空。
	EnvFile string
}

// Load 读取配置：先加载 .env 配置文件，再以进程环境变量覆盖同名项。
//
// 配置文件路径取自进程环境变量 NUTVAULT_ENV_FILE，未设置时为工作目录下的 .env。
// 配置文件不存在时按未配置处理，不报错。
func Load() (*Config, error) {
	envFile := os.Getenv(EnvFileEnv)
	if envFile == "" {
		envFile = DefaultEnvFile
	}
	return loadWithEnvFile(envFile, os.LookupEnv)
}

// loadWithEnvFile 解析指定配置文件，与给定的进程环境合并后读取配置。
// 合并只作用于本次读取，不写入进程环境。进程环境中的空字符串按未设置处理，
// 与配置项「空值视为未设置」的约定一致，因此不会屏蔽配置文件中的同名值。
func loadWithEnvFile(path string, processEnv func(string) (string, bool)) (*Config, error) {
	fileVars, loaded, err := readDotEnv(path)
	if err != nil {
		return nil, err
	}

	lookup := func(key string) (string, bool) {
		if v, ok := processEnv(key); ok && v != "" {
			return v, true
		}
		v, ok := fileVars[key]
		return v, ok
	}

	cfg, err := load(lookup)
	if err != nil {
		return nil, err
	}
	if loaded {
		cfg.EnvFile = path
	}
	return cfg, nil
}

// readDotEnv 解析 .env 格式的配置文件。文件不存在时返回 loaded 为 false 且不报错。
func readDotEnv(path string) (vars map[string]string, loaded bool, err error) {
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, fmt.Errorf("打开配置文件 %s 失败: %w", path, err)
	}
	defer f.Close()

	vars, err = godotenv.Parse(f)
	if err != nil {
		return nil, false, fmt.Errorf("解析配置文件 %s 失败: %w", path, err)
	}
	return vars, true, nil
}

// EnsureDirs 创建运行所需的数据目录，目录已存在时不报错。
//
// 创建数据目录本身与四个固定子目录：缩略图缓存、待审核文件、分片上传会话与回收站。
// 元数据库所在目录一并创建，它默认在数据目录内，也可通过 NUTVAULT_DB_DIR 独立存放。
//
// 数据目录与四个子目录收紧到 0750：未审核文件与回收站内容不应被同主机其他用户读取。
// 已存在的目录不会因 MkdirAll 改变权限，因此显式 chmod 一次。
// 元数据库所在目录只确保存在、新建时用 0700，不改已有目录的权限：它可能与其它服务共用。
func (c *Config) EnsureDirs() error {
	dirs := []string{
		c.DataDir,
		filepath.Join(c.DataDir, ThumbsDirName),
		filepath.Join(c.DataDir, PendingDirName),
		filepath.Join(c.DataDir, UploadsDirName),
		filepath.Join(c.DataDir, TrashDirName),
	}

	for _, dir := range dirs {
		if err := os.MkdirAll(dir, 0o750); err != nil {
			return fmt.Errorf("创建目录 %s 失败: %w", dir, err)
		}
		if err := os.Chmod(dir, 0o750); err != nil {
			return fmt.Errorf("收紧目录 %s 权限失败: %w", dir, err)
		}
	}

	if dbDir := filepath.Dir(c.DBPath); dbDir != "" {
		// 元数据库含用户哈希与 refresh token 哈希，新建目录收紧到 0700；
		// 已存在的目录不改权限，它可能与其它服务共用。
		if err := os.MkdirAll(dbDir, 0o700); err != nil {
			return fmt.Errorf("创建目录 %s 失败: %w", dbDir, err)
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

	// 数据库目录默认跟随资源目录，备份一个目录即备份全部状态；
	// 显式指定 NUTVAULT_DB_DIR 时元数据独立存放，可与资源分卷，便于分开备份
	// （元数据小而频繁，资源大而少变）。
	cfg.DBDir = cfg.DataDir
	if v := get(lookup, "NUTVAULT_DB_DIR"); v != "" {
		cfg.DBDir = v
	}
	cfg.DBPath = filepath.Join(cfg.DBDir, DefaultDBName)
	// 完整路径优先于目录，兼容既有配置。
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

	trashWarnMB := int64(DefaultTrashWarnMB)
	if v := get(lookup, "NUTVAULT_TRASH_WARN_MB"); v != "" {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			return nil, fmt.Errorf("NUTVAULT_TRASH_WARN_MB 必须为整数: %q", v)
		}
		if n <= 0 {
			return nil, fmt.Errorf("NUTVAULT_TRASH_WARN_MB 必须大于 0: %d", n)
		}
		trashWarnMB = n
	}
	cfg.TrashWarnBytes = trashWarnMB << 20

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
