package core

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestFailureStageRecordsOnlyTheLatestOperation(t *testing.T) {
	cases := []struct {
		message, stage string
		kind           FailureKind
	}{
		{"dial tcp: lookup test.invalid: i/o timeout", "DNS", FailureNoAnswer},
		{"lookup test.invalid: server misbehaving", "DNS", FailureOther},
		{"lookup test.invalid: no such host", "DNS", FailureNoSuchName},
		{"dial tcp: context deadline exceeded", "TCP", FailureNoAnswer},
		{"dial tcp: connection refused", "TCP", FailureRefused},
		{"read tcp: connection reset by peer", "TCP", FailureReset},
		{"tls handshake timed out", "TLS", FailureNoAnswer},
		{"tls: failed to verify certificate: x509: bad date", "TLS", FailureOther},
		{"read udp: i/o timeout", "UDP", FailureNoAnswer},
		{"dial tcp: no route to host", "Route", FailureOther},
		{"wireguard handshake timeout", "Tunnel", FailureNoAnswer},
		{"HTTP status 503", "Target", FailureOther},
		{"i/o timeout", "", FailureNoAnswer},
	}
	tracker := NewFailedConnections()
	for i, tc := range cases {
		line := fmt.Sprintf("[%d 1ms] connection: open connection to test.invalid:443 using outbound/vless[t-lab]: %s", i, tc.message)
		tracker.Ingest(line, LogLevelInfo, time.Unix(int64(i), 0))
		rows := tracker.Snapshot()
		if len(rows) != 1 || rows[0].Count != i+1 || rows[0].Reason.Kind != tc.kind || rows[0].Stage != tc.stage {
			t.Fatalf("%s: %+v", tc.message, rows)
		}
		encoded, err := json.Marshal(rows[0])
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(encoded), "\"stage\"") != (tc.stage != "") {
			t.Fatalf("optional wire stage: %s", encoded)
		}
	}
}
