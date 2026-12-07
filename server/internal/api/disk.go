package api

import "errors"

// errDiskUnsupported 表示当前平台无法查询磁盘剩余空间，调用方据此跳过空间预检。
var errDiskUnsupported = errors.New("当前平台不支持查询磁盘空间")

// diskFree 返回指定路径所在卷的可用字节数。
func diskFree(path string) (uint64, error) {
	_, free, err := diskUsage(path)
	return free, err
}
