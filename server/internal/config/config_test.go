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
	wantLibrary := filepath.Join(DefaultDataDir, LibraryDirName)
	if cfg.LibraryDir != wantLibrary {
		t.Errorf("LibraryDir = %q, 期望 %q", cfg.LibraryDir, wantLibrary)
	}
	wantRuntime := filepath.Join(DefaultDataDir, RuntimeDirName)
	if cfg.RuntimeDir != wantRuntime {
		t.Errorf("RuntimeDir = %q, 期望 %q", cfg.RuntimeDir, wantRuntime)
	}
	wantDBDir := filepath.Join(DefaultDataDir, DBDirName)
	if cfg.DBDir != wantDBDir {
		t.Errorf("DBDir = %q, 期望 %q", cfg.DBDir, wantDBDir)
	}
	wantDB := filepath.Join(wantDBDir, DefaultDBName)
	if cfg.DBPath != wantDB {
		t.Errorf("DBPath = %q, 期望 %q", cfg.DBPath, wantDB)
	}
	if cfg.MaxUploadBytes != 2<<30 {
		t.Errorf("MaxUploadBytes = %d, 期望 %d", cfg.MaxUploadBytes, int64(2<<30))
	}
	if cfg.TrashWarnBytes != int64(DefaultTrashWarnMB)<<20 {
		t.Errorf("TrashWarnBytes = %d, 期望 %d", cfg.TrashWarnBytes, int64(DefaultTrashWarnMB)<<20)
	}
	if cfg.FFmpegPath != DefaultFFmpegPath {
		t.Errorf("FFmpegPath = %q, 期望 %q", cfg.FFmpegPath, DefaultFFmpegPath)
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
		"NUTVAULT_TRASH_WARN_MB": "1024",
		"NUTVAULT_FFMPEG":        "/opt/ffmpeg/bin/ffmpeg",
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
	if cfg.TrashWarnBytes != 1024<<20 {
		t.Errorf("TrashWarnBytes = %d, 期望 %d", cfg.TrashWarnBytes, int64(1024<<20))
	}
	if cfg.FFmpegPath != "/opt/ffmpeg/bin/ffmpeg" {
		t.Errorf("FFmpegPath = %q, 期望 /opt/ffmpeg/bin/ffmpeg", cfg.FFmpegPath)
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

	// 未单独配置时，数据库落在数据根下的 meta 子目录。
	want := filepath.Join("/srv/nutvault", DBDirName, DefaultDBName)
	if cfg.DBPath != want {
		t.Errorf("DBPath = %q, 期望 %q", cfg.DBPath, want)
	}
}

// TestLoadDirOverrides 三个子目录都可单独配置到别处。
func TestLoadDirOverrides(t *testing.T) {
	cfg, err := load(envFrom(map[string]string{
		"NUTVAULT_DATA_DIR":    "/srv/nutvault",
		"NUTVAULT_LIBRARY_DIR": "/mnt/library",
		"NUTVAULT_RUNTIME_DIR": "/mnt/runtime",
		"NUTVAULT_DB_DIR":      "/mnt/meta",
	}))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if cfg.LibraryDir != "/mnt/library" {
		t.Errorf("LibraryDir = %q, 期望 /mnt/library", cfg.LibraryDir)
	}
	if cfg.RuntimeDir != "/mnt/runtime" {
		t.Errorf("RuntimeDir = %q, 期望 /mnt/runtime", cfg.RuntimeDir)
	}
	if cfg.DBDir != "/mnt/meta" {
		t.Errorf("DBDir = %q, 期望 /mnt/meta", cfg.DBDir)
	}
	want := filepath.Join("/mnt/meta", DefaultDBName)
	if cfg.DBPath != want {
		t.Errorf("DBPath = %q, 期望 %q", cfg.DBPath, want)
	}
}

// TestRootsFallbackToDataDir 手工构造的 Config 未填子目录时回退到数据根，保持旧布局语义。
func TestRootsFallbackToDataDir(t *testing.T) {
	cfg := &Config{DataDir: "/srv/nutvault"}
	if cfg.LibraryRoot() != "/srv/nutvault" {
		t.Errorf("LibraryRoot = %q, 期望 /srv/nutvault", cfg.LibraryRoot())
	}
	if cfg.RuntimeRoot() != "/srv/nutvault" {
		t.Errorf("RuntimeRoot = %q, 期望 /srv/nutvault", cfg.RuntimeRoot())
	}

	cfg.LibraryDir = "/mnt/library"
	cfg.RuntimeDir = "/mnt/runtime"
	if cfg.LibraryRoot() != "/mnt/library" {
		t.Errorf("LibraryRoot = %q, 期望 /mnt/library", cfg.LibraryRoot())
	}
	if cfg.RuntimeRoot() != "/mnt/runtime" {
		t.Errorf("RuntimeRoot = %q, 期望 /mnt/runtime", cfg.RuntimeRoot())
	}
}

// TestLoadDBDir 显式指定数据库目录时，数据库与资源目录分离。
func TestLoadDBDir(t *testing.T) {
	cfg, err := load(envFrom(map[string]string{
		"NUTVAULT_DATA_DIR": "/srv/nutvault/library",
		"NUTVAULT_DB_DIR":   "/srv/nutvault/meta",
	}))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if cfg.DBDir != "/srv/nutvault/meta" {
		t.Errorf("DBDir = %q, 期望 /srv/nutvault/meta", cfg.DBDir)
	}
	want := filepath.Join("/srv/nutvault/meta", DefaultDBName)
	if cfg.DBPath != want {
		t.Errorf("DBPath = %q, 期望 %q", cfg.DBPath, want)
	}
}

// TestLoadDBPathOverridesDBDir 完整路径优先于目录，兼容既有配置。
func TestLoadDBPathOverridesDBDir(t *testing.T) {
	cfg, err := load(envFrom(map[string]string{
		"NUTVAULT_DB_DIR": "/srv/nutvault/meta",
		"NUTVAULT_DB":     "/var/lib/nutvault/meta.db",
	}))
	if err != nil {
		t.Fatalf("load 返回错误: %v", err)
	}

	if cfg.DBPath != "/var/lib/nutvault/meta.db" {
		t.Errorf("DBPath = %q, 期望 /var/lib/nutvault/meta.db", cfg.DBPath)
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
		{"告警阈值非数字", map[string]string{"NUTVAULT_TRASH_WARN_MB": "5GB"}, "NUTVAULT_TRASH_WARN_MB"},
		{"告警阈值为零", map[string]string{"NUTVAULT_TRASH_WARN_MB": "0"}, "NUTVAULT_TRASH_WARN_MB"},
		{"告警阈值为负", map[string]string{"NUTVAULT_TRASH_WARN_MB": "-1"}, "NUTVAULT_TRASH_WARN_MB"},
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

// writeEnvFile 在临时目录写入配置文件并返回其路径。
func writeEnvFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), ".env")
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatalf("写入配置文件失败: %v", err)
	}
	return path
}

func TestLoadWithEnvFile(t *testing.T) {
	path := writeEnvFile(t, `
# 监听端口
PORT=9100
NUTVAULT_DATA_DIR=/srv/nutvault
NUTVAULT_DB=/var/lib/nutvault/meta.db
NUTVAULT_MAX_UPLOAD_MB=512
NUTVAULT_JWT_SECRET="file-secret"
`)

	cfg, err := loadWithEnvFile(path, envFrom(nil))
	if err != nil {
		t.Fatalf("loadWithEnvFile 返回错误: %v", err)
	}

	if cfg.Port != "9100" {
		t.Errorf("Port = %q, 期望 9100", cfg.Port)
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
	if cfg.JWTSecret != "file-secret" {
		t.Errorf("JWTSecret = %q, 期望 file-secret", cfg.JWTSecret)
	}
	if cfg.JWTSecretGenerated {
		t.Error("配置文件已给出密钥时 JWTSecretGenerated 应为 false")
	}
	if cfg.EnvFile != path {
		t.Errorf("EnvFile = %q, 期望 %q", cfg.EnvFile, path)
	}
}

func TestProcessEnvOverridesEnvFile(t *testing.T) {
	path := writeEnvFile(t, "PORT=9100\nNUTVAULT_JWT_SECRET=file-secret\n")

	cfg, err := loadWithEnvFile(path, envFrom(map[string]string{"PORT": "9200"}))
	if err != nil {
		t.Fatalf("loadWithEnvFile 返回错误: %v", err)
	}

	if cfg.Port != "9200" {
		t.Errorf("Port = %q, 期望进程环境变量 9200 覆盖配置文件", cfg.Port)
	}
	if cfg.JWTSecret != "file-secret" {
		t.Errorf("JWTSecret = %q, 期望配置文件中的 file-secret 仍然生效", cfg.JWTSecret)
	}
}

func TestEnvFileMissing(t *testing.T) {
	path := filepath.Join(t.TempDir(), "absent.env")

	cfg, err := loadWithEnvFile(path, envFrom(nil))
	if err != nil {
		t.Fatalf("配置文件不存在时不应报错，实际: %v", err)
	}

	if cfg.Port != DefaultPort {
		t.Errorf("Port = %q, 期望默认值 %q", cfg.Port, DefaultPort)
	}
	if cfg.EnvFile != "" {
		t.Errorf("EnvFile = %q, 期望为空", cfg.EnvFile)
	}
}

func TestEnvFileInvalidLine(t *testing.T) {
	path := writeEnvFile(t, "PORT\n")

	if _, err := loadWithEnvFile(path, envFrom(nil)); err == nil {
		t.Fatal("配置文件格式非法时应返回错误")
	} else if !strings.Contains(err.Error(), path) {
		t.Errorf("错误信息 %q 未指明配置文件 %q", err.Error(), path)
	}
}

func TestEnvFileSyntax(t *testing.T) {
	path := writeEnvFile(t, "# 注释行\n\nPORT=9300\nexport NUTVAULT_MAX_UPLOAD_MB='256'\n")

	cfg, err := loadWithEnvFile(path, envFrom(nil))
	if err != nil {
		t.Fatalf("loadWithEnvFile 返回错误: %v", err)
	}

	if cfg.Port != "9300" {
		t.Errorf("Port = %q, 期望 9300", cfg.Port)
	}
	if cfg.MaxUploadBytes != 256<<20 {
		t.Errorf("MaxUploadBytes = %d, 期望 %d", cfg.MaxUploadBytes, int64(256<<20))
	}
}

func TestLoadReadsEnvFileEnvVar(t *testing.T) {
	path := writeEnvFile(t, "PORT=9400\n")

	t.Setenv(EnvFileEnv, path)
	// 置空同名进程环境变量，确保结果只受配置文件影响。
	for _, key := range []string{"PORT", "NUTVAULT_DATA_DIR", "NUTVAULT_DB", "NUTVAULT_MAX_UPLOAD_MB", "NUTVAULT_JWT_SECRET"} {
		t.Setenv(key, "")
	}

	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load 返回错误: %v", err)
	}

	if cfg.Port != "9400" {
		t.Errorf("Port = %q, 期望 9400", cfg.Port)
	}
	if cfg.EnvFile != path {
		t.Errorf("EnvFile = %q, 期望 %q", cfg.EnvFile, path)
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
		filepath.Join(cfg.DataDir, TrashDirName),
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
