package geo

import "testing"

func TestValidResumeRangeRequiresCompleteTail(t *testing.T) {
	cases := []struct {
		name       string
		header     string
		received   int64
		knownTotal int64
		wantTotal  int64
		wantOK     bool
	}{
		{"完整尾段", "bytes 100-199/200", 100, 200, 200, true},
		{"总长未知时沿用首段总长", "bytes 100-199/*", 100, 200, 200, true},
		{"首段无总长但本段给出", "bytes 100-199/200", 100, 0, 200, true},
		{"只返回部分尾段", "bytes 100-149/200", 100, 200, 0, false},
		{"总长与首段不一致", "bytes 100-299/300", 100, 200, 0, false},
		{"两者都不知道总长", "bytes 100-199/*", 100, 0, 0, false},
		{"起点不等于已收字节", "bytes 50-199/200", 100, 200, 0, false},
		{"末位置超出总长", "bytes 100-200/200", 100, 200, 0, false},
		{"末位置早于起点", "bytes 100-99/200", 100, 200, 0, false},
		{"格式错误", "items 100-199/200", 100, 200, 0, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			total, ok := validResumeRange(tc.header, tc.received, tc.knownTotal)
			if ok != tc.wantOK || total != tc.wantTotal {
				t.Fatalf("validResumeRange(%q, %d, %d) = (%d, %v), want (%d, %v)",
					tc.header, tc.received, tc.knownTotal, total, ok, tc.wantTotal, tc.wantOK)
			}
		})
	}
}
