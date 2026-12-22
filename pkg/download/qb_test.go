package download

import (
	"encoding/json"
	"testing"

	"github.com/GopeedLab/gopeed/internal/protocol/qbtrial"
)

func TestQBTaskRoundTrip(t *testing.T) {
	task := NewTask()
	task.Protocol = "bt"
	task.QB = &qbtrial.Reservation{Hash: "test", Identity: "dir", Root: "root"}
	raw, err := json.Marshal(task.clone())
	if err != nil {
		t.Fatal(err)
	}
	var restored Task
	if err = json.Unmarshal(raw, &restored); err != nil || restored.QB == nil || *restored.QB != *task.QB {
		t.Fatalf("lost task binding %s", raw)
	}
	d := new(Downloader)
	if err = d.assignFetcherManager(&restored); err != nil {
		t.Fatal(err)
	}
	if _, ok := restored.fetcherManager.(*qbtrial.FetcherManager); !ok {
		t.Fatal("changed engine after restart")
	}
}
