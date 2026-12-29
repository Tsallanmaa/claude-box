#!/bin/bash
# Build the claude-box scripts from src/. Each result is one self-contained file.
#   ./build.sh           write claude-box, claude-box-docker and claude-box-colima
#   ./build.sh --check   only report whether they match src/ (for CI or a git hook)
#
# src/main.sh is the shared script. Lines in src/ can contain:
#   #@if NAME...      keep the lines up to #@end only in these versions
#   #@end             (blocks cannot be nested)
#   #@include FILE    insert src/FILE
#   @NAME@ and so on  replaced by the values that build() is given below
# Works with the Bash 3.2 and awk on macOS.
set -euo pipefail
unset CDPATH
cd -- "$(dirname -- "$0")"

check=false
case "$#:${1:-}" in
  0:) ;;
  1:--check) check=true ;;
  *) echo "usage: ./build.sh [--check]" >&2; exit 2 ;;
esac

tmp=$(mktemp -d "${TMPDIR:-/tmp}/claude-box-build.XXXXXX")
trap 'rm -rf "${tmp:?}"' EXIT

build() {  # OUTPUT NAME ENGINE HOST RM IMAGE_EXISTS
  awk -v NAME="$2" -v ENGINE="$3" -v HOST="$4" -v RM="$5" -v IMAGE_EXISTS="$6" '
    function fail(message) {
      print "build.sh: " message > "/dev/stderr"
      failed = 1
      exit 1
    }
    function process(file,    line, at, word, n, i, status, skip, open) {
      at = 0; skip = 0; open = 0
      while ((status = (getline line < file)) > 0) {
        at++
        gsub(/@NAME@/, NAME, line)
        gsub(/@ENGINE@/, ENGINE, line)
        gsub(/@HOST@/, HOST, line)
        gsub(/@RM@/, RM, line)
        gsub(/@IMAGE_EXISTS@/, IMAGE_EXISTS, line)
        if (line ~ /^#@/) {
          n = split(line, word, " ")
          if (word[1] == "#@if" && n > 1) {
            if (open) fail(file ":" at ": #@if inside #@if")
            open = at; skip = 1
            for (i = 2; i <= n; i++) {
              if (word[i] !~ /^(podman|docker|colima)$/) fail(file ":" at ": unknown version " word[i])
              if (word[i] == NAME) skip = 0
            }
          } else if (word[1] == "#@end" && n == 1) {
            if (!open) fail(file ":" at ": #@end without #@if")
            open = 0; skip = 0
          } else if (word[1] == "#@include" && n == 2) {
            if (!skip) process("src/" word[2])
          } else fail(file ":" at ": bad line: " line)
        } else if (!skip) {
          if (line ~ /@[A-Z_]+@/) fail(file ":" at ": unknown placeholder: " line)
          print line
        }
      }
      if (status < 0) fail("cannot read " file)
      if (open) fail(file ":" open ": #@if without #@end")
      close(file)
    }
    BEGIN { process("src/main.sh"); exit failed }
  ' > "$tmp/$1"
  bash -n "$tmp/$1"
  outputs+=("$1")
}

outputs=()
build claude-box        podman podman Mac      'podman rm -f -t 0' 'podman image exists'
build claude-box-docker docker docker computer 'docker rm -f'      'image_exists'
build claude-box-colima colima docker Mac      'docker rm -f'      'image_exists'

# Nothing is written unless all versions were built.
status=0
for f in "${outputs[@]}"; do
  if cmp -s "$tmp/$f" "$f" && [ -x "$f" ]; then
    echo "$f: up to date"
  elif $check; then
    echo "$f: differs from src/. Run ./build.sh" >&2
    status=1
  else
    chmod 755 "$tmp/$f"
    cp "$tmp/$f" "$f"
    chmod 755 "$f"
    echo "$f: written"
  fi
done
exit "$status"
