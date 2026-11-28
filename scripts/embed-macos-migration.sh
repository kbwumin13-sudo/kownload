#!/bin/bash
set -euo pipefail

destination="$1"
architectures="$2"
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
helper=kownload-migrate
mkdir -p "$destination"

if [[ -n "${KOWNLOAD_MIGRATION_HELPER:-}" ]]; then
    [[ -x "$KOWNLOAD_MIGRATION_HELPER" ]]
    install -m 755 "$KOWNLOAD_MIGRATION_HELPER" "$destination/$helper"
    exit
fi

go_bin="${GO_BIN:-$repo_dir/toolchains/go/bin/go}"
if [[ ! -x "$go_bin" ]]; then
    go_bin="$(command -v go)"
fi
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/kownload-migrate.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
cd "$repo_dir"
outputs=()
for arch in $architectures; do
    case "$arch" in
        arm64) go_arch=arm64 ;;
        x86_64) go_arch=amd64 ;;
        *) echo "error: Unsupported migration helper architecture: $arch" >&2; exit 1 ;;
    esac
    output="$build_dir/$go_arch"
    CGO_ENABLED=0 GOOS=darwin GOARCH="$go_arch" "$go_bin" build \
        -trimpath -ldflags='-w -s' -o "$output" ./cmd/identity-migrate
    outputs+=("$output")
done

case "${#outputs[@]}" in
    0) echo 'error: No architecture specified for the migration helper' >&2; exit 1 ;;
    1) install -m 755 "${outputs[0]}" "$destination/$helper" ;;
    *)
        xcrun lipo -create "${outputs[@]}" -output "$build_dir/$helper"
        install -m 755 "$build_dir/$helper" "$destination/$helper"
        ;;
esac
