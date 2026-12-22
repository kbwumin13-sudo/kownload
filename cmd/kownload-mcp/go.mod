module github.com/kbwumin13-sudo/kownload/cmd/kownload-mcp

go 1.26.0

toolchain go1.26.11

require (
	github.com/GopeedLab/gopeed v0.0.0
	github.com/google/jsonschema-go v0.4.3
	github.com/modelcontextprotocol/go-sdk v1.7.0
	golang.org/x/sys v0.48.0
)

require (
	github.com/segmentio/asm v1.1.3 // indirect
	github.com/segmentio/encoding v0.5.4 // indirect
	github.com/yosida95/uritemplate/v3 v3.0.2 // indirect
	golang.org/x/oauth2 v0.35.0 // indirect
	golang.org/x/sync v0.23.0 // indirect
	golang.org/x/time v0.15.0 // indirect
)

replace github.com/GopeedLab/gopeed => ../..

replace github.com/anacrolix/torrent v1.62.1-0.20261117094750-ffbaa65d54e7 => ../../third_party/anacrolix-torrent

replace github.com/monkeyWie/goed2k v0.0.0-20260317100435-7a7575cf2447 => ../../third_party/goed2k
