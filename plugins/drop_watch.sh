#!/bin/bash
export PATH="$HOME/.brew/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

CONTROL_CACHE="/tmp/sketchybar_island_ctrl"
TARGET_FILE="/tmp/sketchybar_drop_target"
DROP_DIR_DEFAULT="$HOME/Downloads/MyIslandDrop"
DROP_DIR="${USER_DROP_DIR:-$DROP_DIR_DEFAULT}"
STATE_FILE="/tmp/sketchybar_drop_state"

mkdir -p "$DROP_DIR"

# read target
TARGET=$(cat "$TARGET_FILE" 2>/dev/null)
[ -z "$TARGET" ] && TARGET="downloads"

set_control_cache() {
  local msg="$1"
  local icon="$2"
  echo "$(date +%s)|$msg|$icon" > "$CONTROL_CACHE"
}

# Pick a destination path that does not overwrite an existing file.
unique_dest() {
  local dir="$1" name="$2"
  local base="$name" ext="" n=1
  mkdir -p "$dir"
  if [ ! -e "$dir/$name" ]; then
    echo "$dir/$name"
    return
  fi
  case "$name" in
    ?*.*) base="${name%.*}"; ext=".${name##*.}" ;;
  esac
  while [ -e "$dir/$base ($n)$ext" ]; do n=$((n+1)); done
  echo "$dir/$base ($n)$ext"
}

# List files as "mtime path", one per line.
list_files() {
  find "$DROP_DIR" -maxdepth 1 -type f -print0 2>/dev/null | \
    xargs -0 -I{} stat -f "%m %N" "{}" 2>/dev/null | \
    LC_ALL=C sort -k1,1n -k2
}

files=$(list_files)
if [ -z "$files" ]; then
  : > "$STATE_FILE"
  exit 0
fi

# State = newline-separated list of "mtime|path" keys already handled.
seen_keys=""
first_run=1
if [ -f "$STATE_FILE" ]; then
  seen_keys=$(cat "$STATE_FILE" 2>/dev/null || true)
  first_run=0
fi

is_seen() {
  printf '%s\n' "$seen_keys" | grep -Fqx -- "$1"
}

new_state=""
moved_any=0

while IFS= read -r line; do
  [ -z "$line" ] && continue
  mtime="${line%% *}"
  file="${line#* }"
  key="$mtime|$file"

  # First run records existing files without touching them.
  if [ "$first_run" -eq 1 ] || is_seen "$key"; then
    new_state+="$key"$'\n'
    continue
  fi

  case "$TARGET" in
    downloads)
      dest_file=$(unique_dest "$HOME/Downloads" "$(basename "$file")")
      if mv "$file" "$dest_file" 2>/dev/null; then
        set_control_cache "Drop → Downloads" "📥"
        moved_any=1
      else
        set_control_cache "Drop failed" "⚠️"
        break
      fi
      ;;
    desktop)
      dest_file=$(unique_dest "$HOME/Desktop" "$(basename "$file")")
      if mv "$file" "$dest_file" 2>/dev/null; then
        set_control_cache "Drop → Desktop" "🖥️"
        moved_any=1
      else
        set_control_cache "Drop failed" "⚠️"
        break
      fi
      ;;
    clipboard)
      pbcopy < "$file" 2>/dev/null
      set_control_cache "Drop → Clipboard" "📋"
      moved_any=1
      ;;
    airdrop)
      open "x-apple.systempreferences:com.apple.AirDrop" >/dev/null 2>&1
      open -R "$file" >/dev/null 2>&1
      set_control_cache "Drop → AirDrop" "📡"
      moved_any=1
      ;;
    *)
      set_control_cache "Drop detected" "📦"
      moved_any=1
      ;;
  esac

  # Record the handled file (moved files disappear and drop out next run).
  new_state+="$key"$'\n'
done <<< "$files"

printf '%s' "$new_state" > "$STATE_FILE"

if [ "$moved_any" -eq 1 ] && command -v sketchybar >/dev/null 2>&1; then
  sketchybar --trigger island_update || true
fi
