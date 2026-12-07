package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// envFrom 把键值对转换为 lookup 函数，未列出的变量视为未设置。
func envFrom(kv map[string]string) func(string) (string, bool) {
	return func(key string) (string, bool) {
		v, ok := kv[key]
		return v, ok
	}
}

func TestLoadDefaults(t *testing.T) {
	cfg, err := load(envFrom(nil))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if cfg.Port != DefaultPort {
		t.Errorf("Port = %q, 期望 %q", cfg.Port, DefaultPort)
	}
	if cfg.DataDir != DefaultDataDir {
		t.Errorf("DataDir = %q, 期望 %q", cfg.DataDir, DefaultDataDir)
	}
	wantDB := filepath.Join(DefaultDataDir, DefaultDBName)
	if cfg.DBPath != wantDB {
		t.Errorf("DBPath = %q, 期望 %q", cfg.DBPath, wantDB)
	}
	if cfg.MaxUploadBytes != 2<<30 {
		t.Errorf("MaxUploadBytes = %d, 期望 %d", cfg.MaxUploadBytes, int64(2<<30))
	}
	if !cfg.JWTSecretGenerated {
		t.Error("未配置密钥时 JWTSecretGenerated 应为 true")
	}
	if len(cfg.JWTSecret) != 64 {
		t.Errorf("随机密钥长度 = %d, 期望 64（32 字节十六进制）", len(cfg.JWTSecret))
	}
}

func TestLoadOverrides(t *testing.T) {
	cfg, err := load(envFrom(map[string]string{
		"PORT":                   "9000",
		"NUTVAULT_DATA_DIR":      "/srv/nutvault",
		"NUTVAULT_DB":            "/var/lib/nutvault/meta.db",
		"NUTVAULT_MAX_UPLOAD_MB": "512",
		"NUTVAULT_JWT_SECRET":    "fixed-secret",
	}))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if cfg.Port != "9000" {
		t.Errorf("Port = %q, 期望 9000", cfg.Port)
	}
	if cfg.DataDir != "/srv/nutvault" {
		t.Errorf("DataDir = %q, 期望 /srv/nutvault", cfg.DataDir)
	}
	if cfg.DBPath != "/var/lib/nutvault/meta.db" {
		t.Errorf("DBPath = %q, 期望 /var/lib/nutvault/meta.db", cfg.DBPath)
	}
	if cfg.MaxUploadBytes != 512<<20 {
		t.Errorf("MaxUploadBytes = %d, 期望 %d", cfg.MaxUploadBytes, int64(512<<20))
	}
	if cfg.JWTSecret != "fixed-secret" {
		t.Errorf("JWTSecret = %q, 期望 fixed-secret", cfg.JWTSecret)
	}
	if cfg.JWTSecretGenerated {
		t.Error("已配置密钥时 JWTSecretGenerated 应为 false")
	}
}

func TestLoadDBFollowsDataDir(t *testing.T) {
	cfg, err := load(envFrom(map[string]string{"NUTVAULT_DATA_DIR": "/srv/nutvault"}))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	want := filepath.Join("/srv/nutvault", DefaultDBName)
	if cfg.DBPath != want {
		t.Errorf("DBPath = %q, 期望 %q", cfg.DBPath, want)
	}
}

func TestLoadEmptyValueTreatedAsUnset(t *testing.T) {
	cfg, err := load(envFrom(map[string]string{
		"PORT":                   "",
		"NUTVAULT_DATA_DIR":      "",
		"NUTVAULT_MAX_UPLOAD_MB": "",
		"NUTVAULT_JWT_SECRET":    "",
	}))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if cfg.Port != DefaultPort {
		t.Errorf("Port = %q, 期望默认值 %q", cfg.Port, DefaultPort)
	}
	if cfg.DataDir != DefaultDataDir {
		t.Errorf("DataDir = %q, 期望默认值 %q", cfg.DataDir, DefaultDataDir)
	}
	if cfg.MaxUploadBytes != DefaultMaxUploadMB<<20 {
		t.Errorf("MaxUploadBytes = %d, 期望默认值 %d", cfg.MaxUploadBytes, int64(DefaultMaxUploadMB)<<20)
	}
	if !cfg.JWTSecretGenerated {
		t.Error("空值应视为未配置，JWTSecretGenerated 应为 true")
	}
}

func TestLoadInvalid(t *testing.T) {
	cases := []struct {
		name string
		env  map[string]string
		want string
	}{
		{"端口非数字", map[string]string{"PORT": "abc"}, "PORT"},
		{"端口为零", map[string]string{"PORT": "0"}, "PORT"},
		{"端口越界", map[string]string{"PORT": "70000"}, "PORT"},
		{"上限非数字", map[string]string{"NUTVAULT_MAX_UPLOAD_MB": "2GB"}, "NUTVAULT_MAX_UPLOAD_MB"},
		{"上限为零", map[string]string{"NUTVAULT_MAX_UPLOAD_MB": "0"}, "NUTVAULT_MAX_UPLOAD_MB"},
		{"上限为负", map[string]string{"NUTVAULT_MAX_UPLOAD_MB": "-1"}, "NUTVAULT_MAX_UPLOAD_MB"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cfg, err := load(envFrom(tc.env))
			if err == nil {
				t.Fatalf("期望返回错误，实际得到配置 %+v", cfg)
			}
			if !strings.Contains(err.Error(), tc.want) {
				t.Errorf("错误信息 %q 未指明变量名 %q", err.Error(), tc.want)
			}
		})
	}
}

func TestLoadRandomSecretDiffers(t *testing.T) {
	first, err := load(envFrom(nil))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}
	second, err := load(envFrom(nil))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if first.JWTSecret == second.JWTSecret {
		t.Error("两次生成的随机密钥不应相同")
	}
}

func TestLoadReadsProcessEnv(t *testing.T) {
	t.Setenv("PORT", "9090")
	t.Setenv("NUTVAULT_JWT_SECRET", "from-process-env")

	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load 返回错误: %v", err)
	}

	if cfg.Port != "9090" {
		t.Errorf("Port = %q, 期望 9090", cfg.Port)
	}
	if cfg.JWTSecret != "from-process-env" {
		t.Errorf("JWTSecret = %q, 期望 from-process-env", cfg.JWTSecret)
	}
}

func TestChunkSize(t *testing.T) {
	if ChunkSize != 5<<20 {
		t.Errorf("ChunkSize = %d, 期望 %d（5 MB）", ChunkSize, int64(5<<20))
	}
}

func TestEnsureDirsCreatesAll(t *testing.T) {
	root := t.TempDir()
	cfg := &Config{
		DataDir: filepath.Join(root, "data"),
		DBPath:  filepath.Join(root, "data", DefaultDBName),
	}

	if err := cfg.EnsureDirs(); err != nil {
		t.Fatalf("EnsureDirs 返回错误: %v", err)
	}

	want := []string{
		cfg.DataDir,
		filepath.Join(cfg.DataDir, ThumbsDirName),
		filepath.Join(cfg.DataDir, PendingDirName),
		filepath.Join(cfg.DataDir, UploadsDirName),
	}
	for _, dir := range want {
		info, err := os.Stat(dir)
		if err != nil {
			t.Errorf("目录 %s 未创建: %v", dir, err)
			continue
		}
		if !info.IsDir() {
			t.Errorf("%s 不是目录", dir)
		}
	}
}

func TestEnsureDirsIdempotent(t *testing.T) {
	root := t.TempDir()
	cfg := &Config{
		DataDir: filepath.Join(root, "data"),
		DBPath:  filepath.Join(root, "data", DefaultDBName),
	}

	if err := cfg.EnsureDirs(); err != nil {
		t.Fatalf("首次 EnsureDirs 返回错误: %v", err)
	}
	// 目录已存在时再次调用不应报错。
	if err := cfg.EnsureDirs(); err != nil {
		t.Fatalf("重复 EnsureDirs 返回错误: %v", err)
	}
}

func TestEnsureDirsCreatesDBParentOutsideDataDir(t *testing.T) {
	root := t.TempDir()
	cfg := &Config{
		DataDir: filepath.Join(root, "data"),
		DBPath:  filepath.Join(root, "meta", "nutvault.db"),
	}

	if err := cfg.EnsureDirs(); err != nil {
		t.Fatalf("EnsureDirs 返回错误: %v", err)
	}

	if info, err := os.Stat(filepath.Dir(cfg.DBPath)); err != nil || !info.IsDir() {
		t.Errorf("数据库所在目录未创建: %v", err)
	}
}

func TestEnsureDirsFailsWhenDataDirIsFile(t *testing.T) {
	root := t.TempDir()
	dataDir := filepath.Join(root, "data")
	if err := os.WriteFile(dataDir, []byte("not a directory"), 0o644); err != nil {
		t.Fatalf("准备同名文件失败: %v", err)
	}
	cfg := &Config{DataDir: dataDir, DBPath: filepath.Join(dataDir, DefaultDBName)}

	err := cfg.EnsureDirs()
	if err == nil {
		t.Fatal("数据目录被同名文件占用时应返回错误")
	}
	if !strings.Contains(err.Error(), dataDir) {
		t.Errorf("错误信息 %q 未指明目录 %q", err.Error(), dataDir)
	}
}
