package model

import (
	"errors"
	"strings"
	"unicode"
)

// RootPath 是资源树的根目录路径。
const RootPath = "/"

// CleanPath 规范化资源相对路径。
//
// 规则：空串视为根目录；缺少前导斜杠时自动补齐；合并连续斜杠并去掉尾随斜杠；
// 拒绝 . 与 .. 段（防止目录穿越）以及文件系统非法字符。根目录返回 "/"。
func CleanPath(p string) (string, error) {
	if p == "" {
		return RootPath, nil
	}
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}

	segments := strings.Split(p, "/")
	out := make([]string, 0, len(segments))
	for _, seg := range segments {
		if seg == "" {
			continue
		}
		if seg == "." || seg == ".." {
			return "", errors.New("路径不能包含 . 或 .. 段")
		}
		if err := validSegment(seg); err != nil {
			return "", err
		}
		out = append(out, seg)
	}
	return "/" + strings.Join(out, "/"), nil
}

// ParentPath 返回路径的父目录路径。根目录的父目录仍为根目录。
func ParentPath(p string) string {
	idx := strings.LastIndex(p, "/")
	if idx <= 0 {
		return RootPath
	}
	return p[:idx]
}

// BaseName 返回路径的最后一段。根目录返回空串。
func BaseName(p string) string {
	idx := strings.LastIndex(p, "/")
	if idx < 0 {
		return p
	}
	return p[idx+1:]
}

// JoinPath 把名称拼接到父目录路径下，并校验结果。
func JoinPath(parent, name string) (string, error) {
	if err := ValidName(name); err != nil {
		return "", err
	}
	cleaned, err := CleanPath(parent)
	if err != nil {
		return "", err
	}
	if cleaned == RootPath {
		return RootPath + name, nil
	}
	return cleaned + "/" + name, nil
}

// ValidName 校验资源名称：非空，不含路径分隔符与文件系统非法字符，不是 . 或 ..。
func ValidName(name string) error {
	if name == "" {
		return errors.New("名称不能为空")
	}
	if name == "." || name == ".." {
		return errors.New("名称不能为 . 或 ..")
	}
	if strings.ContainsRune(name, '/') {
		return errors.New("名称不能包含 /")
	}
	return validSegment(name)
}

// validSegment 校验路径段中的文件系统非法字符。
//
// 拒绝反斜杠与 Windows 保留字符，保证同一份数据在 Windows 与类 Unix 服务端上
// 都能正常落盘与移动。
func validSegment(seg string) error {
	if seg == "" {
		return errors.New("路径段不能为空")
	}
	for _, r := range seg {
		switch r {
		case '\\', ':', '*', '?', '"', '<', '>', '|':
			return errors.New("路径不能包含 \\ : * ? \" < > | 等字符")
		}
		if unicode.IsControl(r) {
			return errors.New("路径不能包含控制字符")
		}
	}
	return nil
}
