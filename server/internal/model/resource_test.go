package model

import "testing"

func TestResourceIsDir(t *testing.T) {
	dir := &Resource{Type: TypeDir}
	file := &Resource{Type: TypeFile}

	if !dir.IsDir() {
		t.Error("目录资源的 IsDir 应为 true")
	}
	if file.IsDir() {
		t.Error("文件资源的 IsDir 应为 false")
	}
}
