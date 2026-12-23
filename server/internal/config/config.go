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
	// DefaultTrashAutoPurgeDays 是回收站自动清理保留天数，默认 0 表示关闭自动清理。
	DefaultTrashAutoPurgeDays = 0
	// DefaultFFmpegPath 从 PATH 查找 FFmpeg；可用 NUTVAULT_FFMPEG 指定绝对路径。
	DefaultFFmpegPath = "ffmpeg"
)

// 数据根下的三个子目录名。
const (
	// LibraryDirName 是资源树根目录，库内路径以它为基准。
	LibraryDirName = "library"
	// RuntimeDirName 是运行时状态目录，存放 .pending / .uploads / .thumbs / .trash。
	RuntimeDirName = "runtime"
	// DBDirName 是元数据库目录。
	DBDirName = "meta"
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
	// DataDir 是数据根目录，默认是三个子目录的父目录。
	DataDir string
	// LibraryDir 是资源树根目录，库内路径以它为基准；默认 <DataDir>/library。
	LibraryDir string
	// RuntimeDir 是运行时状态目录，存放 .pending / .uploads / .thumbs / .trash；
	// 默认 <DataDir>/runtime，必须与 LibraryDir 同卷（回收站与上传落盘依赖 os.Rename 原子性）。
	RuntimeDir string
	// DBDir 是元数据库所在目录，默认 <DataDir>/meta；可与资源分卷。
	DBDir string
	// DBPath 是 SQLite 元数据库路径。
	DBPath string
	// MaxUploadBytes 是单文件上传上限，单位字节。
	MaxUploadBytes int64
	// TrashWarnBytes 是回收站占用告警阈值，单位字节；超过后在管理页顶部告警。
	TrashWarnBytes int64
	// TrashAutoPurgeDays 是回收站自动清理保留天数，0 表示关闭自动清理。
	TrashAutoPurgeDays int
	// FFmpegPath 是视频抽帧使用的 FFmpeg 可执行文件，默认从 PATH 查找。
	FFmpegPath string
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

// LibraryRoot 返回资源树根目录。
//
// 手工构造的 Config 可能没有填 LibraryDir（测试与旧代码），此时回退到 DataDir，
// 保持「资源树直接位于数据根」的旧布局语义。
func (c *Config) LibraryRoot() string {
	if c.LibraryDir != "" {
		return c.LibraryDir
	}
	return c.DataDir
}

// RuntimeRoot 返回运行时状态目录，未填时回退到 DataDir，理由同 [Config.LibraryRoot]。
func (c *Config) RuntimeRoot() string {
	if c.RuntimeDir != "" {
		return c.RuntimeDir
	}
	return c.DataDir
}

// EnsureDirs 创建运行所需的数据目录，目录已存在时不报错。
//
// 创建资源树根目录与四个运行时子目录：缩略图缓存、待审核文件、分片上传会话与回收站。
// 元数据库所在目录一并创建。
//
// 资源树与运行时目录收紧到 0750：未审核文件与回收站内容不应被同主机其他用户读取。
// 已存在的目录不会因 MkdirAll 改变权限，因此显式 chmod 一次。
// 元数据库所在目录只确保存在、新建时用 0700，不改已有目录的权限：它可能与其它服务共用。
func (c *Config) EnsureDirs() error {
	runtime := c.RuntimeRoot()
	dirs := []string{
		c.LibraryRoot(),
		filepath.Join(runtime, ThumbsDirName),
		filepath.Join(runtime, PendingDirName),
		filepath.Join(runtime, UploadsDirName),
		filepath.Join(runtime, TrashDirName),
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

	// 资源树、运行时状态与元数据默认各占数据根下的一个子目录：同卷保证 rename 原子性，
	// 分目录便于分别备份与避免误删元数据库。任一项都可单独配置到别处，
	// 但 RuntimeDir 必须与 LibraryDir 同卷。
	cfg.LibraryDir = filepath.Join(cfg.DataDir, LibraryDirName)
	if v := get(lookup, "NUTVAULT_LIBRARY_DIR"); v != "" {
		cfg.LibraryDir = v
	}
	cfg.RuntimeDir = filepath.Join(cfg.DataDir, RuntimeDirName)
	if v := get(lookup, "NUTVAULT_RUNTIME_DIR"); v != "" {
		cfg.RuntimeDir = v
	}
	cfg.DBDir = filepath.Join(cfg.DataDir, DBDirName)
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

	trashAutoPurgeDays := DefaultTrashAutoPurgeDays
	if v := get(lookup, "NUTVAULT_TRASH_AUTO_PURGE_DAYS"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil {
			return nil, fmt.Errorf("NUTVAULT_TRASH_AUTO_PURGE_DAYS 必须为整数: %q", v)
		}
		if n < 0 {
			return nil, fmt.Errorf("NUTVAULT_TRASH_AUTO_PURGE_DAYS 不能为负数: %d", n)
		}
		trashAutoPurgeDays = n
	}
	cfg.TrashAutoPurgeDays = trashAutoPurgeDays

	cfg.FFmpegPath = DefaultFFmpegPath
	if v := get(lookup, "NUTVAULT_FFMPEG"); v != "" {
		cfg.FFmpegPath = v
	}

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
