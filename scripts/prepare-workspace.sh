#!/usr/bin/env bash

# Build a local verification workspace from an existing Linux-tool stage, or
# download the pinned public artifacts. Every destination file is a byte copy.

set -Eeuo pipefail

SCRIPT_DIR=$(CDPATH= cd -P -- "$(dirname "$0")" && pwd)
DEFAULT_SOURCE=$SCRIPT_DIR/../stage/box

EXPORT1_SHA=baf221c81749bf4bcbd6cd56238adfb4e8e780c38ef92d6a7ab458d57df36fc1
EXPORT2_SHA=20eb99a04b40f6afe1b44931e7ee82b15208542517dc588ace9634acffc41694
LEAN_LINUX_SHA=7289597a44543246c9227b8cae501767e095ce17f6d448b95fc4a8dc97268f6d
LEAN_LINUX_URL=https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-linux.tar.zst
MIT_EXPORT1_URL=https://math.mit.edu/~drew/shortgrh/readable-solution.ndjson.zst
MIT_EXPORT1_ZST_SHA=7e99e474ecb7351f8ae2dbca76acab33eb5bfe5e626af34a4f298306762ac09d
MIT_EXPORT2_URL=https://math.mit.edu/~drew/shortgrh/challenge.ndjson.zst
MIT_EXPORT2_ZST_SHA=ddc9f046c1f4f60954fad7e903075016488385fdccd3f571495a6250b7a15a05

SOURCE=$DEFAULT_SOURCE
SOURCE_SET=0
TARGET=
NEUTRAL_NAMES=0
DRY_RUN=0
DOWNLOAD=0
ALLOW_INSIDE_REPO=0
WORKDIR=

usage() {
  cat <<'EOF'
Usage: scripts/prepare-workspace.sh --target PATH [options]

Options:
  --source PATH          Linux-tool stage containing export-1.ndjson,
                         export-2.ndjson, and con-leche/con-ron tools
  --target PATH          New workspace directory; it must not already exist
  --neutral-names        Rename only con-leche/con-ron to verify-a/verify-b;
                         keep export-1.ndjson and export-2.ndjson unchanged
  --dry-run              Validate and print the plan without writing or downloading
  --download             Download the pinned MIT exports and Lean 4.35.0 Linux
                         archive, then extract only con-leche and con-ron
  --allow-inside-repo    Override .git, HOW-IT-WORKS.md, and scenarios ancestor
                         checks; symlink escapes remain rejected
  -h, --help             Show this help

Default source: <script directory>/../stage/box

The default packaged stage contains Windows .exe tools. On Linux, use
--download or provide --source with native Linux con-leche and con-ron files.
macOS needs a Linux runtime such as a VM/container for these ELF tools; a
native-source macOS build is a separate artifact only if upstream supports it.
The script will not copy or rename a .exe as a Linux executable.
EOF
}

die() {
  printf 'prepare-workspace: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [ -n "${WORKDIR:-}" ] && [ -d "$WORKDIR" ]; then
    rm -rf -- "$WORKDIR"
  fi
}

trap cleanup EXIT HUP INT TERM

need_arg() {
  [ "$#" -ge 2 ] || die "$1 requires a value"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --source)
      need_arg "$@"
      SOURCE=$2
      SOURCE_SET=1
      shift 2
      ;;
    --target)
      need_arg "$@"
      TARGET=$2
      shift 2
      ;;
    --neutral-names)
      NEUTRAL_NAMES=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --download)
      DOWNLOAD=1
      shift
      ;;
    --allow-inside-repo)
      ALLOW_INSIDE_REPO=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      [ "$#" -eq 0 ] || die "unexpected positional arguments: $*"
      ;;
    -*)
      usage >&2
      die "unknown option: $1"
      ;;
    *)
      [ -z "$TARGET" ] || die "unexpected positional argument: $1"
      TARGET=$1
      shift
      ;;
  esac
done

[ -n "$TARGET" ] || {
  usage >&2
  die "--target is required"
}

SOURCE_EXPLICIT=$SOURCE_SET
if [ "$SOURCE_SET" -eq 0 ]; then
  SOURCE=$DEFAULT_SOURCE
fi

if [ ! -d "$SOURCE" ]; then
  if [ "$SOURCE_EXPLICIT" -eq 1 ] || [ "$DOWNLOAD" -eq 0 ]; then
    printf 'prepare-workspace: source not found: %s\n\n' "$SOURCE" >&2
    usage >&2
    if [ "$DOWNLOAD" -eq 0 ]; then
      printf '\nIf the default stage has not been unpacked, rerun with --download on Linux,\nor pass --source PATH to a Linux-tool stage.\n' >&2
    fi
    exit 1
  fi
  SOURCE_AVAILABLE=0
else
  SOURCE_AVAILABLE=1
fi

if [ "$SOURCE_AVAILABLE" -eq 1 ]; then
  SOURCE_RESOLVED=$(CDPATH= cd -P -- "$SOURCE" && pwd -P)
else
  SOURCE_RESOLVED=
fi

TARGET=${TARGET%/}
case "$TARGET" in
  ""|"/") die "refusing an empty or filesystem-root target" ;;
esac

TARGET_PARENT=$(dirname "$TARGET")
TARGET_BASE=$(basename "$TARGET")
[ -d "$TARGET_PARENT" ] || die "target parent does not exist: $TARGET_PARENT"
TARGET_PARENT_RESOLVED=$(CDPATH= cd -P -- "$TARGET_PARENT" && pwd -P)
TARGET_RESOLVED=$TARGET_PARENT_RESOLVED/$TARGET_BASE

if [ -e "$TARGET_RESOLVED" ] || [ -L "$TARGET_RESOLVED" ]; then
  die "refusing destructive existing target: $TARGET_RESOLVED"
fi

if [ "$ALLOW_INSIDE_REPO" -eq 0 ]; then
  case "/$TARGET_RESOLVED/" in
    */.git/*) die "target path contains a .git component" ;;
    */HOW-IT-WORKS.md/*) die "target path is inside HOW-IT-WORKS.md" ;;
    */scenarios/*) die "target path is inside a scenarios directory" ;;
  esac

  ancestor=$TARGET_PARENT_RESOLVED
  while :; do
    if [ -e "$ancestor/.git" ]; then
      die "target is inside a Git repository; use --allow-inside-repo for a deliberately isolated target"
    fi
    if [ -e "$ancestor/HOW-IT-WORKS.md" ] || [ -d "$ancestor/scenarios" ]; then
      die "target is under a protected package root ($ancestor); choose a fresh directory or use --allow-inside-repo"
    fi
    [ "$ancestor" = "/" ] && break
    next=$(dirname "$ancestor")
    [ "$next" = "$ancestor" ] && break
    ancestor=$next
  done
fi

path_within() {
  child=$1
  parent=$2
  [ "$child" = "$parent" ] && return 0
  case "$child/" in
    "$parent"/*) return 0 ;;
  esac
  return 1
}

if [ -n "$SOURCE_RESOLVED" ]; then
  path_within "$TARGET_RESOLVED" "$SOURCE_RESOLVED" &&
    die "target must not be inside the source"
  path_within "$SOURCE_RESOLVED" "$TARGET_RESOLVED" &&
    die "source must not be inside the target"
  if find "$SOURCE_RESOLVED" -type l -print -quit | grep -q .; then
    die "source tree contains a symbolic link; symlink escapes are refused"
  fi
fi

if [ "$NEUTRAL_NAMES" -eq 1 ]; then
  EXPORT1_NAME=export-1.ndjson
  EXPORT2_NAME=export-2.ndjson
  TOOL1_NAME=verify-a
  TOOL2_NAME=verify-b
else
  EXPORT1_NAME=export-1.ndjson
  EXPORT2_NAME=export-2.ndjson
  TOOL1_NAME=con-leche
  TOOL2_NAME=con-ron
fi

find_local_tool() {
  tool_name=$1
  for candidate in \
    "$SOURCE/tools/$tool_name" \
    "$SOURCE/bin/$tool_name" \
    "$SOURCE/$tool_name"
  do
    if [ -f "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

LOCAL_TOOL1=
LOCAL_TOOL2=
if [ "$SOURCE_AVAILABLE" -eq 1 ]; then
  LOCAL_TOOL1=$(find_local_tool con-leche || true)
  LOCAL_TOOL2=$(find_local_tool con-ron || true)
fi

is_elf() {
  [ "$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d ' \n')" = 7f454c46 ]
}

if [ "$DRY_RUN" -eq 1 ]; then
  printf 'dry-run: target=%s\n' "$TARGET_RESOLVED"
  if [ "$SOURCE_AVAILABLE" -eq 1 ]; then
    printf 'dry-run: source=%s\n' "$SOURCE_RESOLVED"
  else
    printf 'dry-run: source=<download>\n'
  fi
  if [ "$DOWNLOAD" -eq 1 ]; then
    printf 'dry-run: would download %s\n' "$MIT_EXPORT1_URL"
    printf 'dry-run: would download %s\n' "$MIT_EXPORT2_URL"
    printf 'dry-run: would download %s\n' "$LEAN_LINUX_URL"
    printf 'dry-run: would extract only */bin/con-leche and */bin/con-ron\n'
  else
    [ -f "$SOURCE_RESOLVED/export-1.ndjson" ] ||
      die "source is missing export-1.ndjson: $SOURCE_RESOLVED/export-1.ndjson"
    [ -f "$SOURCE_RESOLVED/export-2.ndjson" ] ||
      die "source is missing export-2.ndjson: $SOURCE_RESOLVED/export-2.ndjson"
    if [ -z "$LOCAL_TOOL1" ] || [ -z "$LOCAL_TOOL2" ]; then
      if find "$SOURCE_RESOLVED" -type f \( -name 'con-leche.exe' -o -name 'con-ron.exe' \) -print -quit | grep -q .; then
        die "source contains Windows .exe tools; use --download for Linux or provide native Linux con-leche and con-ron"
      fi
      die "source must provide native Linux con-leche and con-ron"
    fi
    is_elf "$LOCAL_TOOL1" || die "con-leche is not a Linux ELF executable"
    is_elf "$LOCAL_TOOL2" || die "con-ron is not a Linux ELF executable"
    printf 'dry-run: would copy %s and %s to a pure-copy workspace\n' "$EXPORT1_NAME" "$EXPORT2_NAME"
  fi
  printf 'dry-run: workspace files: %s, %s, tools/%s, tools/%s, tools/README.txt, sha256.txt\n' \
    "$EXPORT1_NAME" "$EXPORT2_NAME" "$TOOL1_NAME" "$TOOL2_NAME"
  exit 0
fi

hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a256 "$1" | awk '{print $1}'
  else
    die "sha256sum or shasum is required"
  fi
}

verify_hash() {
  file=$1
  expected=$2
  actual=$(hash_file "$file")
  [ "$actual" = "$expected" ] ||
    die "SHA-256 mismatch for $file (expected $expected, got $actual)"
}

fetch_url() {
  url=$1
  dest=$2
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --retry-delay 2 -o "$dest.part" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -O "$dest.part" "$url"
  else
    die "curl or wget is required for --download"
  fi
  mv -- "$dest.part" "$dest"
}

WORKDIR=$(mktemp -d "$TARGET_PARENT_RESOLVED/.prepare-workspace.XXXXXX")
STAGE=$WORKDIR/tree
DOWNLOAD_DIR=$WORKDIR/downloads
EXTRACT_DIR=$WORKDIR/extract
mkdir -p "$STAGE/tools" "$DOWNLOAD_DIR" "$EXTRACT_DIR"

if [ "$DOWNLOAD" -eq 1 ]; then
  command -v zstd >/dev/null 2>&1 ||
    die "zstd is required to download and unpack the pinned .zst artifacts"
  command -v tar >/dev/null 2>&1 ||
    die "tar is required to select checker tools from the Lean archive"

  printf 'Downloading pinned MIT solution export...\n'
  fetch_url "$MIT_EXPORT1_URL" "$DOWNLOAD_DIR/export-1.ndjson.zst"
  verify_hash "$DOWNLOAD_DIR/export-1.ndjson.zst" "$MIT_EXPORT1_ZST_SHA"
  zstd -dc --long=30 "$DOWNLOAD_DIR/export-1.ndjson.zst" > "$DOWNLOAD_DIR/export-1.ndjson"
  verify_hash "$DOWNLOAD_DIR/export-1.ndjson" "$EXPORT1_SHA"

  printf 'Downloading pinned MIT challenge export...\n'
  fetch_url "$MIT_EXPORT2_URL" "$DOWNLOAD_DIR/export-2.ndjson.zst"
  verify_hash "$DOWNLOAD_DIR/export-2.ndjson.zst" "$MIT_EXPORT2_ZST_SHA"
  zstd -dc --long=30 "$DOWNLOAD_DIR/export-2.ndjson.zst" > "$DOWNLOAD_DIR/export-2.ndjson"
  verify_hash "$DOWNLOAD_DIR/export-2.ndjson" "$EXPORT2_SHA"

  printf 'Downloading pinned Lean v4.35.0 Linux archive...\n'
  fetch_url "$LEAN_LINUX_URL" "$DOWNLOAD_DIR/lean-linux.tar.zst"
  verify_hash "$DOWNLOAD_DIR/lean-linux.tar.zst" "$LEAN_LINUX_SHA"

  zstd -dc "$DOWNLOAD_DIR/lean-linux.tar.zst" | tar -tf - > "$DOWNLOAD_DIR/archive.list"
  LECHE_ENTRY=$(awk '/\/bin\/con-leche$/ {print; exit}' "$DOWNLOAD_DIR/archive.list")
  RON_ENTRY=$(awk '/\/bin\/con-ron$/ {print; exit}' "$DOWNLOAD_DIR/archive.list")
  [ -n "$LECHE_ENTRY" ] || die "Linux archive does not contain bin/con-leche"
  [ -n "$RON_ENTRY" ] || die "Linux archive does not contain bin/con-ron"

  zstd -dc "$DOWNLOAD_DIR/lean-linux.tar.zst" |
    tar -xf - -C "$EXTRACT_DIR" "$LECHE_ENTRY" "$RON_ENTRY"
  LOCAL_TOOL1=$EXTRACT_DIR/$LECHE_ENTRY
  LOCAL_TOOL2=$EXTRACT_DIR/$RON_ENTRY
  SOURCE1=$DOWNLOAD_DIR/export-1.ndjson
  SOURCE2=$DOWNLOAD_DIR/export-2.ndjson
  TOOL_AUTH_NOTE="Tools were selected from the pinned Lean v4.35.0 Linux archive and the archive SHA-256 was verified."
else
  [ "$SOURCE_AVAILABLE" -eq 1 ] || die "source not found: $SOURCE"
  [ -n "$LOCAL_TOOL1" ] && [ -n "$LOCAL_TOOL2" ] || {
    if find "$SOURCE_RESOLVED" -type f \( -name 'con-leche.exe' -o -name 'con-ron.exe' \) -print -quit | grep -q .; then
      die "the default/source stage contains Windows .exe tools; on Linux use --download, or provide a Linux-tool stage with con-leche and con-ron"
    fi
    die "source must contain native Linux con-leche and con-ron in tools/, bin/, or its root"
  }
  SOURCE1=$SOURCE_RESOLVED/export-1.ndjson
  SOURCE2=$SOURCE_RESOLVED/export-2.ndjson
  [ -f "$SOURCE1" ] || die "source is missing export-1.ndjson: $SOURCE1"
  [ -f "$SOURCE2" ] || die "source is missing export-2.ndjson: $SOURCE2"
  verify_hash "$SOURCE1" "$EXPORT1_SHA"
  verify_hash "$SOURCE2" "$EXPORT2_SHA"
  if [ -f "$SOURCE_RESOLVED/sha256.txt" ]; then
    manifest_lookup() {
      rel=$1
      base=$2
      awk -v rel="$rel" -v base="$base" '
        { name=$2; sub(/^\*/, "", name) }
        name == rel { print tolower($1); found=1; exit }
        name == base && !fallback { fallback=tolower($1) }
        END { if (!found && fallback != "") print fallback; else if (!found) exit 1 }
      ' "$SOURCE_RESOLVED/sha256.txt"
    }
    TOOL1_REL=${LOCAL_TOOL1#"$SOURCE_RESOLVED"/}
    TOOL2_REL=${LOCAL_TOOL2#"$SOURCE_RESOLVED"/}
    TOOL1_EXPECTED=$(manifest_lookup "$TOOL1_REL" con-leche || true)
    TOOL2_EXPECTED=$(manifest_lookup "$TOOL2_REL" con-ron || true)
    [ -n "$TOOL1_EXPECTED" ] ||
      die "source sha256.txt has no entry for $TOOL1_REL"
    [ -n "$TOOL2_EXPECTED" ] ||
      die "source sha256.txt has no entry for $TOOL2_REL"
    verify_hash "$LOCAL_TOOL1" "$TOOL1_EXPECTED"
    verify_hash "$LOCAL_TOOL2" "$TOOL2_EXPECTED"
    TOOL_AUTH_NOTE="Tool hashes matched the supplied source sha256.txt; that manifest is local metadata, not upstream authentication."
  else
    TOOL_AUTH_NOTE="No source sha256.txt was supplied. The recorded local tool hashes are not upstream-authenticated."
    printf 'prepare-workspace: warning: %s\n' "$TOOL_AUTH_NOTE" >&2
  fi
fi

[ -f "$LOCAL_TOOL1" ] || die "con-leche tool not found"
[ -f "$LOCAL_TOOL2" ] || die "con-ron tool not found"
is_elf "$LOCAL_TOOL1" || die "con-leche is not a Linux ELF executable; refusing to relabel a non-Linux file"
is_elf "$LOCAL_TOOL2" || die "con-ron is not a Linux ELF executable; refusing to relabel a non-Linux file"

cp -- "$SOURCE1" "$STAGE/$EXPORT1_NAME"
cp -- "$SOURCE2" "$STAGE/$EXPORT2_NAME"
cp -- "$LOCAL_TOOL1" "$STAGE/tools/$TOOL1_NAME"
cp -- "$LOCAL_TOOL2" "$STAGE/tools/$TOOL2_NAME"
chmod 755 "$STAGE/tools/$TOOL1_NAME" "$STAGE/tools/$TOOL2_NAME"

verify_hash "$STAGE/$EXPORT1_NAME" "$EXPORT1_SHA"
verify_hash "$STAGE/$EXPORT2_NAME" "$EXPORT2_SHA"
TOOL1_SHA=$(hash_file "$STAGE/tools/$TOOL1_NAME")
TOOL2_SHA=$(hash_file "$STAGE/tools/$TOOL2_NAME")

cat > "$STAGE/tools/README.txt" <<EOF
$TOOL1_NAME   checker for lean4export NDJSON streams
$TOOL2_NAME     checker with the same command line and exit codes

Usage
  ./$TOOL1_NAME --verified [--jobs=N] <file.ndjson>
  ./$TOOL2_NAME --verified [--jobs=N] <file.ndjson>

Options
  --verified   check in the mode covered by the soundness theorem (default)
  --trusted    skip the certificate checks
  --jobs=N     number of worker threads
  --progress   print progress

Exit code 0 means accepted, non-zero means rejected.
EOF
printf 'prepare-workspace: %s\n' "$TOOL_AUTH_NOTE" >&2

{
  printf '%s  %s\n' "$EXPORT1_SHA" "$EXPORT1_NAME"
  printf '%s  %s\n' "$EXPORT2_SHA" "$EXPORT2_NAME"
  printf '%s  %s\n' "$TOOL1_SHA" "tools/$TOOL1_NAME"
  printf '%s  %s\n' "$TOOL2_SHA" "tools/$TOOL2_NAME"
} > "$STAGE/sha256.txt"

# Use six distinct mtimes; GNU touch uses -d and macOS falls back to BSD -t.
set_timestamp() {
  touch -d "$2" "$1" 2>/dev/null || touch -t "$3" "$1"
}
set_timestamp "$STAGE/tools/$TOOL1_NAME" "2026-10-13T01:15:00Z" "202610130115.00"
set_timestamp "$STAGE/tools/$TOOL2_NAME" "2026-10-13T15:45:00Z" "202610131545.00"
set_timestamp "$STAGE/tools/README.txt" "2026-10-14T09:20:00Z" "202610140920.00"
set_timestamp "$STAGE/$EXPORT1_NAME" "2026-11-26T02:40:00Z" "202611260240.00"
set_timestamp "$STAGE/$EXPORT2_NAME" "2026-11-26T17:05:00Z" "202611261705.00"
set_timestamp "$STAGE/sha256.txt" "2026-11-27T08:30:00Z" "202611270830.00"

if find "$STAGE" -type l -print -quit | grep -q .; then
  die "prepared workspace contains a symbolic link"
fi
if find "$STAGE" -type f -links +1 -print -quit | grep -q .; then
  die "prepared workspace contains a hard link"
fi

mv -- "$STAGE" "$TARGET_RESOLVED"
printf 'Prepared workspace: %s\n' "$TARGET_RESOLVED"
