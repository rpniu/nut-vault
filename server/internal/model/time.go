package model

import "time"

// TimeLayout 是契约规定的固定宽度 UTC 时间戳格式，小数部分恒为 9 位。
//
// 固定宽度保证字符串字典序与时间先后一致，存储层可直接按文本排序与比较。
const TimeLayout = "2006-01-02T15:04:05.000000000Z"

// FormatTime 将时间格式化为固定宽度 UTC 字符串。
func FormatTime(t time.Time) string {
	return t.UTC().Format(TimeLayout)
}

// ParseTime 解析固定宽度 UTC 字符串。
func ParseTime(s string) (time.Time, error) {
	return time.Parse(TimeLayout, s)
}

// Now 返回当前时间（UTC），统一时间来源便于测试替换。
func Now() time.Time {
	return time.Now().UTC()
}
