package ed2k

import (
	"strings"
	"testing"
)

func TestED2KLinkHintsAndName(t *testing.T) {
	link := "ED2K://|file|A+B%20%2520%20%7C.txt|123|8867C5E54405FF9452225B66EFEE690A|/|sources,198.51.100.12:4662,198.51.100.12:4662,127.0.0.1:3333,10.1.2.3:4567,invalid,203.0.113.12:0,169.254.1.1:3322|/"
	file, err := parseLink(link)
	if err != nil || file.StringValue != "A+B %20 |.txt" {
		t.Fatalf("name %q %v", file.StringValue, err)
	}
	got := linkSources(link, nil)
	if len(got) != 1 || got[0].String() != "198.51.100.12:4662" {
		t.Fatal(got)
	}
	if sources := linkSources(link, &config{ServerAddr: "10.1.2.3:4661"}); len(sources) != 2 {
		t.Fatal(sources)
	}
	for _, bad := range []string{"../a", "..%2fa", "%5cfile", "", "%00"} {
		if _, err := parseLink(strings.Replace(link, "A+B%20%2520%20%7C.txt", bad, 1)); err == nil {
			t.Fatal("unsafe name accepted")
		}
	}
}
