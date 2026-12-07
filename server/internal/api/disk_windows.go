//go:build windows

package api

import (
	"errors"

	"golang.org/x/sys/windows"
)

// diskUsage 返回 path 所在卷的总字节数与可用字节数。
func diskUsage(path string) (total, free uint64, err error) {
	pathPtr, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, 0, err
	}

	var freeBytes, totalBytes, totalFree uint64
	if err := windows.GetDiskFreeSpaceEx(pathPtr, &freeBytes, &totalBytes, &totalFree); err != nil {
		return 0, 0, err
	}
	return totalBytes, freeBytes, nil
}

// isDiskFull 判断错误是否为磁盘空间不足。
func isDiskFull(err error) bool {
	return errors.Is(err, windows.ERROR_DISK_FULL) || errors.Is(err, windows.ERROR_HANDLE_DISK_FULL)
}
