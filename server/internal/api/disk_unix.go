//go:build linux || darwin || freebsd || netbsd || openbsd || dragonfly

package api

import (
	"errors"
	"syscall"

	"golang.org/x/sys/unix"
)

// diskFree 返回 path 所在文件系统的可用字节数。
func diskFree(path string) (uint64, error) {
	var stat unix.Statfs_t
	if err := unix.Statfs(path, &stat); err != nil {
		return 0, err
	}
	return uint64(stat.Bavail) * uint64(stat.Bsize), nil
}

// isDiskFull 判断错误是否为磁盘空间不足。
func isDiskFull(err error) bool {
	return errors.Is(err, syscall.ENOSPC)
}
