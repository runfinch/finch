#!/bin/bash
# Runs in the VM. Replaces binaries from the container runtime archive with the overrides in
# finch-core's deps/binary-overrides.conf.
#
# Each entry is "<path>;<location>;<sha256>;<tarball path>". <path> is relative to /usr/local, where
# the archive is extracted. <location> is a binary, or a .tar.gz if <tarball path> is set.
#
# The Makefile fills in the placeholders below when it generates finch.yaml.
set -eu -o pipefail

overrides_aarch64="<binary_overrides_aarch64>"
overrides_x86_64="<binary_overrides_x86_64>"

case "$(uname -m)" in
  aarch64) overrides=$overrides_aarch64 ;;
  x86_64) overrides=$overrides_x86_64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT

# Lines of "<override digest> <path> <installed sha256>", so later boots skip applied overrides.
manifest=/var/lib/finch/binary-overrides.sha256
mkdir -p "$(dirname "$manifest")"
touch "$manifest"
installed_sha256() {
  sha256sum "/usr/local/$1" 2>/dev/null | cut -d' ' -f1
}

# Installs through a rename, because the binary being replaced may be running (e.g. containerd).
install_binary() {
  install -D -m 0755 "$1" "$2.new"
  mv -f "$2.new" "$2"
}

for entry in $overrides; do
  IFS=';' read -r path location digest tarball_path <<< "$entry"
  if [ -z "$path" ] || [ -z "$location" ] || [ -z "$digest" ]; then
    echo "Invalid binary override: $entry" >&2
    exit 1
  fi

  if grep -qxF "$digest $path $(installed_sha256 "$path")" "$manifest"; then
    echo "$digest $path $(installed_sha256 "$path")" >> "$tmp_dir/manifest"
    continue
  fi

  curl -L --fail --silent --show-error "$location" -o "$tmp_dir/download"
  echo "$digest  $tmp_dir/download" | sha256sum -c -

  binary=$tmp_dir/download
  if [ -n "$tarball_path" ]; then
    binary=$tmp_dir/binary
    tar -xzOf "$tmp_dir/download" "$tarball_path" > "$binary"
  fi
  if [ ! -s "$binary" ]; then
    echo "Binary override for $path is empty" >&2
    exit 1
  fi

  install_binary "$binary" "/usr/local/$path"
  # The OS image may have its own copy as well.
  if [ -e "/usr/bin/$(basename "$path")" ]; then
    install_binary "$binary" "/usr/bin/$(basename "$path")"
  fi
  echo "$digest $path $(installed_sha256 "$path")" >> "$tmp_dir/manifest"
  echo "Replaced /usr/local/$path"
done

# Normally we would restart containerd to make sure the binary is consumed,
# however the next provision step in finch.yaml.d/common.yaml always restarts systemd,
# so it wouldn't be necessary to do it now. This could change in the future,
# so keeping this comment here in case it does and it breaks this workflow.

touch "$tmp_dir/manifest"
mv -f "$tmp_dir/manifest" "$manifest"
