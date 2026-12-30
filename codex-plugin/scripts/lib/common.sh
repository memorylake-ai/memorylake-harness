#!/usr/bin/env bash
# Shared helpers for the memorylake Codex plugin.
#
# Trimmed sibling of claude-plugin/scripts/lib/common.sh (the canonical copy of
# the shared parts lives there). Both harnesses deliberately share ONE identity
# and data tree — ~/.memorylake/harness/ — so a single /init (from either
# client) configures both, the privately downloaded CLI is installed once, and
# caches are not duplicated. The Codex-specific pieces are the memories
# directory helpers at the bottom.

set -uo pipefail

# ---------- path normalization -------------------------------------------------
#
# Under Git for Windows / Cygwin bash the same directory arrives in three
# shapes: `C:\Users\me\repo` (what the harness hands a hook),
# `C:/Users/me/repo` (what `git rev-parse --show-toplevel` prints), and
# `/c/Users/me/repo` (what the shell itself understands). Only the last one
# walks up to `/` and matches the `*/.claude/projects/*` path patterns, so
# every path entering these helpers is folded to it.
#
# Confined to Windows shells on purpose: a backslash is a legal character in a
# POSIX filename, so folding it on Linux or macOS would corrupt real paths.
# $OSTYPE is a bash builtin (`msys`/`cygwin` under Git for Windows), so the
# guard costs no process.
ml_posix_path() {
  case "${OSTYPE:-}" in
    msys*|cygwin*|win32*) : ;;
    *) printf '%s' "$1"; return 0 ;;
  esac
  local p="${1//\\//}"
  case "$p" in
    [A-Za-z]:|[A-Za-z]:/*)
      command -v cygpath >/dev/null 2>&1 && p=$(cygpath -u "$p" 2>/dev/null || printf '%s' "$p")
      ;;
  esac
  printf '%s' "$p"
}

# The parent of a directory, or empty when there is no further up to go.
#
# The walk-up loops below used to end only at `/`, which a Windows path never
# reaches: `dirname C:/Users/me` bottoms out at `C:` and then returns `C:` for
# ever (measured), so the loop spun at 100% CPU until the hook's timeout killed
# it — 5s for PreToolUse, 300s for the async PostToolUse, on every memory
# write. Ending on "dirname made no progress" terminates on any platform and
# leaves POSIX behaviour untouched, since `dirname /` is already `/`.
ml_parent_dir() {
  local p
  p=$(dirname -- "$1")
  [ "$p" != "$1" ] && [ "$p" != "." ] && printf '%s' "$p"
}

# Root of the plugin family's shared cache/state tree.
#
# Lives under ~/.memorylake — the product's home on this machine, shared with
# the Claude Code harness so one setup serves both. Deliberately a fixed
# home-relative path, not PLUGIN_DATA: that variable is only injected into
# hook processes, and the model invoking ml-recall through the shell does not
# reliably see it (measured on the Claude Code side, where the equivalent
# variable carried another plugin's directory). A fixed path is the only
# location hooks and shell commands always agree on.
# MEMORYLAKE_PLUGIN_DATA overrides it for tests.
ml_data_dir() {
  printf '%s' "${MEMORYLAKE_PLUGIN_DATA:-$HOME/.memorylake/harness}"
}

# Directory for the privately installed CLI and ml-recall.
#
# The sibling of the data tree (~/.memorylake/bin by default), so a test that
# overrides MEMORYLAKE_PLUGIN_DATA with .../harness gets an isolated bin too.
ml_bin_dir() {
  printf '%s' "$(dirname -- "$(ml_data_dir)")/bin"
}

# Read one scalar key out of a YAML frontmatter block.
#
# Deliberately not a YAML parser: the config is written by us and documented in
# the README, so a line-oriented read is enough and keeps the dependency list at
# zero. Values may be quoted; surrounding quotes are stripped.
ml_frontmatter_get() {
  local file="$1" key="$2" value
  value=$(
    awk -v k="$key" '
      NR == 1 && $0 != "---" { exit }
      NR > 1 && $0 == "---" { exit }
      NR > 1 {
        pos = index($0, ":")
        if (pos == 0) next
        name = substr($0, 1, pos - 1)
        gsub(/^[ \t]+|[ \t]+$/, "", name)
        if (name != k) next
        val = substr($0, pos + 1)
        gsub(/^[ \t]+|[ \t]+$/, "", val)
        print val
        exit
      }
    ' "$file" 2>/dev/null
  )
  value="${value%\"}"
  value="${value#\"}"
  value="${value%\'}"
  value="${value#\'}"
  printf '%s' "$value"
}

# True when a config flag is anything other than an explicit false.
ml_flag_enabled() {
  case "$1" in
    false|no|off|0) return 1 ;;
    *) return 0 ;;
  esac
}

# Read one key with project-over-global precedence.
#
# Callers set ML_PROJECT_CONFIG / ML_GLOBAL_CONFIG (either may be empty).
ml_cfg_get() {
  local key="$1" v=""
  [ -n "${ML_PROJECT_CONFIG:-}" ] && v=$(ml_frontmatter_get "$ML_PROJECT_CONFIG" "$key")
  if [ -z "$v" ] && [ -n "${ML_GLOBAL_CONFIG:-}" ]; then
    v=$(ml_frontmatter_get "$ML_GLOBAL_CONFIG" "$key")
  fi
  printf '%s' "$v"
}

# Populate ML_* by MERGING the two config layers, or return non-zero to mean
# "not configured" — which every caller treats as "exit 0, do nothing".
#
# Merging, not shadowing: a project file exists to override a field or two
# (sync_on_write: false is the canonical case) and must not have to repeat
# workspace and actor to stay functional. Before this, a one-line project
# file silently knocked out the whole config — recall included — because the
# project file replaced the global one wholesale and then failed the
# workspace check (found while testing the sync_deny override path).
ml_load_config() {
  local cwd="${1:-$PWD}" dir
  ML_PROJECT_CONFIG=""
  ML_GLOBAL_CONFIG=""
  dir=$(ml_posix_path "$cwd")
  while [ -n "$dir" ] && [ "$dir" != "/" ]; do
    if [ -f "$dir/.claude/memorylake.local.md" ]; then
      ML_PROJECT_CONFIG="$dir/.claude/memorylake.local.md"
      break
    fi
    dir=$(ml_parent_dir "$dir")
  done
  [ -f "$(ml_data_dir)/config.md" ] && ML_GLOBAL_CONFIG="$(ml_data_dir)/config.md"
  { [ -n "$ML_PROJECT_CONFIG" ] || [ -n "$ML_GLOBAL_CONFIG" ]; } || return 1

  ML_ENABLED=$(ml_cfg_get enabled)
  ml_flag_enabled "$ML_ENABLED" || return 1

  ML_WORKSPACE=$(ml_cfg_get workspace)
  [ -n "$ML_WORKSPACE" ] || return 1
  ML_PROJECTS=$(ml_cfg_get projects)
  ML_ACTOR=$(ml_cfg_get actor)
  ML_SYNC_ON_WRITE=$(ml_cfg_get sync_on_write)
  ML_SYNC_DENY=$(ml_cfg_get sync_deny)
  ML_STATUS_LINE=$(ml_cfg_get status_line)

  ML_CONFIG="${ML_PROJECT_CONFIG:-$ML_GLOBAL_CONFIG}"

  export ML_CONFIG ML_PROJECT_CONFIG ML_GLOBAL_CONFIG ML_WORKSPACE ML_PROJECTS ML_SYNC_DENY ML_ACTOR
  return 0
}

# True when a directory falls under any sync_deny prefix.
#
# Verbatim twin of the claude-plugin implementation (canonical copy there) —
# here it filters Codex session summaries by the cwd baked into their
# metadata headers.
ml_sync_denied() {
  local dir list="${ML_SYNC_DENY:-}" entry
  dir=$(ml_posix_path "$1")
  [ -n "$list" ] || return 1
  # Resolve to the PHYSICAL repo root: git rev-parse returns physical paths,
  # and on macOS /tmp-style symlinks a logical prefix would silently miss it
  # (found in e2e: /tmp/... vs /private/tmp/...). Both sides of the match are
  # physicalized so the comparison is apples to apples.
  dir=$(ml_posix_path "$(cd -- "$dir" 2>/dev/null && { git rev-parse --show-toplevel 2>/dev/null || pwd -P; } || printf '%s' "$dir")")
  local IFS=','
  for entry in $list; do
    # Trim surrounding whitespace, expand a leading ~.
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    case "$entry" in "~"*) entry="$HOME${entry#\~}" ;; esac
    # A user on Windows writes the prefix the way their shell shows it
    # (`C:\work`); both sides of the comparison have to speak one dialect.
    entry=$(ml_posix_path "$entry")
    [ -n "$entry" ] || continue
    # Physicalize existing prefixes too; a not-yet-existing path stays as-is.
    if [ -d "$entry" ]; then
      entry=$(cd -- "$entry" 2>/dev/null && pwd -P || printf '%s' "$entry")
    fi
    case "$dir" in
      "$entry"|"$entry"/*) return 0 ;;
    esac
  done
  return 1
}

# ---------- project identity ---------------------------------------------------
#
# What is "the project" a memory belongs to? The rule, most intentional first:
#
#   1. explicit `project_custom_id` in the project's own config file — the
#      user's word beats any inference
#   2. the normalized git remote URL — every clone of a repo, on any machine
#      and under any path, points back to the same origin, which matches how
#      developers themselves decide "same project or not"
#   3. the physical repo-root path — a repo with no remote has no way to
#      exist on another device, so its location IS its identity
#
# The identity is the ML project custom_id; humans see only the display name
# (repo basename). Both harnesses share these helpers, so a repo gets ONE
# cloud project no matter which assistant wrote the memory.

# Normalize a git remote URL to `host/path`: protocol, credentials, and a
# trailing .git stripped, host lowercased, scp-style `host:path` folded to
# `host/path`. Prints nothing when no path remains. Deliberately textual —
# the goal is that the SAME configured URL yields the same identity
# everywhere, not full URL semantics (a nonstandard port folds into the
# path, which stays deterministic).
ml_normalize_remote() {
  local url="$1" host rest
  url="${url%%\?*}"
  url="${url%/}"
  url="${url%.git}"
  case "$url" in *://*) url="${url#*://}" ;; esac
  url="${url##*@}"
  host="${url%%[:/]*}"
  rest="${url#"$host"}"
  rest="${rest#:}"
  rest="${rest#/}"
  rest="${rest%/}"
  [ -n "$host" ] && [ -n "$rest" ] || return 1
  printf '%s/%s' "$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')" "$rest"
}

# The physical root of the project containing a directory (the directory
# itself, physicalized, when it is not in a git repo; the normalized input
# when gone), always in the POSIX form the walk-up loops can consume.
ml_repo_root() {
  local dir root
  dir=$(ml_posix_path "$1")
  root=$( (cd -- "$dir" 2>/dev/null && { git rev-parse --show-toplevel 2>/dev/null || pwd -P; }) )
  # git prints `C:/Users/me/repo` under Git for Windows, which is no more
  # walkable than the backslash form — fold the answer too, not just the input.
  ml_posix_path "${root:-$dir}"
}

# The stable identity (= ML project custom_id) of the project at a directory,
# by the three-level rule above — always in slug form: the API stores a
# custom_id containing slashes fine, but `project get --by-custom-id` routes
# it through the URL path and 404s (measured 2026-08-14), so slashes and
# colons are folded to dashes at the source. The fold is deterministic, which
# is all identity needs; the human-readable original is recoverable enough
# (github.com-acme-alpha). Applies to the explicit override too, as a
# guardrail — a verbatim slash would break every lookup after the create.
ml_project_identity() {
  local root d explicit="" url="" norm first_remote
  root=$(ml_repo_root "$1")
  d="$root"
  while [ -n "$d" ] && [ "$d" != "/" ]; do
    if [ -f "$d/.claude/memorylake.local.md" ]; then
      explicit=$(ml_frontmatter_get "$d/.claude/memorylake.local.md" project_custom_id)
      break
    fi
    d=$(ml_parent_dir "$d")
  done
  if [ -n "$explicit" ]; then
    ml_cid_slug "$explicit"
    return 0
  fi
  url=$(git -C "$root" remote get-url origin 2>/dev/null)
  if [ -z "$url" ]; then
    first_remote=$(git -C "$root" remote 2>/dev/null | head -n 1)
    [ -n "$first_remote" ] && url=$(git -C "$root" remote get-url "$first_remote" 2>/dev/null)
  fi
  if [ -n "$url" ]; then
    norm=$(ml_normalize_remote "$url") && [ -n "$norm" ] && { ml_cid_slug "$norm"; return 0; }
  fi
  ml_cid_slug "$root"
}

# The name humans see for that project: the repo folder's basename.
ml_project_display() {
  basename -- "$(ml_repo_root "$1")"
}

# Filesystem- and Drive-safe form of an identity (slashes and colons folded
# to dashes) — identities are used as state directory and folder names.
ml_cid_slug() {
  local s
  s=$(printf '%s' "$1" | tr '/:' '--')
  # Strip leading dashes. A non-repo identity is the physical path, which slugs
  # to a string that BEGINS with one (/home/me/notes -> -home-me-notes,
  # C:\WINDOWS\system32 -> -c-WINDOWS-system32); the CLI then reads
  # `--custom-id -home-me-notes` as an option rather than its value, the
  # project is never created, and every sync for that directory fails with
  # `could not resolve or create ML project`. An identity only has to be
  # deterministic, so the leading dashes cost nothing to drop.
  while [ "${s#-}" != "$s" ]; do s="${s#-}"; done
  printf '%s' "${s:-root}"
}

# Path to the memorylake binary, or empty when it is not installed.
#
# A user-installed binary on PATH always wins; the shared private install
# location is only a fallback.
ml_cli() {
  local found
  found=$(command -v memorylake 2>/dev/null)
  if [ -n "$found" ]; then
    printf '%s' "$found"
    return 0
  fi
  local private="$(ml_bin_dir)/memorylake"
  if [ -x "$private" ]; then
    printf '%s' "$private"
    return 0
  fi
  return 1
}

# Comma-separated project ids to scope a search to, or empty when the workspace
# has none.
#
# MEASURED (2026-08-07): the search endpoint treats a missing project_ids as
# "match no documents", not "match every project". Facts still come back, but
# document hits are silently always empty. Cached for ten minutes; the write
# path invalidates the cache outright when it creates a project.
ml_project_ids() {
  if [ -n "${ML_PROJECTS:-}" ]; then
    printf '%s' "$ML_PROJECTS"
    return 0
  fi

  local cli cache_dir cache_file ids
  cli=$(ml_cli)
  [ -n "$cli" ] || return 0

  cache_dir="$(ml_data_dir)/projects"
  cache_file="$cache_dir/${ML_WORKSPACE}.txt"

  if [ -f "$cache_file" ]; then
    local now mtime
    now=$(date +%s)
    # GNU first: `stat -f` is file-SYSTEM mode there, so it SUCCEEDS on a real
    # file and prints filesystem stats rather than failing over to the BSD
    # form. The subtraction below then aborts this $() under set -u with
    # `File: unbound variable`, PROJECTS comes back empty, and every recall
    # inside the cache window silently loses its whole FILES section.
    mtime=$(stat -c %Y "$cache_file" 2>/dev/null || stat -f %m "$cache_file" 2>/dev/null || printf '0')
    if [ $((now - mtime)) -lt 600 ]; then
      cat "$cache_file"
      return 0
    fi
  fi

  ids=$("$cli" project list --workspace "$ML_WORKSPACE" 2>/dev/null \
    | jq -r '[(.items // [])[].id] | join(",")' 2>/dev/null)
  [ -n "$ids" ] || return 0

  mkdir -p "$cache_dir" 2>/dev/null && printf '%s' "$ids" >"$cache_file" 2>/dev/null
  printf '%s' "$ids"
}

# ---------- Codex-specific -----------------------------------------------------

# Codex's global memory tree. Unlike Claude Code's per-repo auto-memory, this
# is engine-managed: session rollouts are summarized into
# rollout_summaries/*.md and aggregated into MEMORY.md by a background
# pipeline, not written by the model through tool calls — which is why the
# write side hooks Stop and scans for changes instead of intercepting writes.
#
# The tree has two generations in sibling directories: `memories` (v1) and
# `memories_v2`. This mirrors the choice Codex itself makes (measured on
# 0.180.0): an explicit `[memories] version` wins; otherwise a home that has no
# v1 directory runs v2, unless `dual_write = false` opts out; everything else
# stays on v1. Reading only `memories` made sync a silent no-op for every
# profile created after v2 became the default.
#
# Exactly ONE directory is returned, never both: under `dual_write` Codex
# summarizes the same sessions into each, so scanning both would upload every
# session twice.
ml_codex_memories_dir() {
  local home="${CODEX_HOME:-$HOME/.codex}" version
  version=$(ml_codex_memories_setting "$home/config.toml" version)
  if [ -z "$version" ] && [ ! -e "$home/memories" ] \
      && [ "$(ml_codex_memories_setting "$home/config.toml" dual_write)" != "false" ]; then
    version=v2
  fi
  case "$version" in
    v2) printf '%s' "$home/memories_v2" ;;
    *) printf '%s' "$home/memories" ;;
  esac
}

# Read one scalar from the `memories` table of Codex's config.toml, or nothing.
#
# Not a TOML parser: it knows the three ways to spell a key in one top-level
# table (`[memories]` section, `memories.key = ...`, `memories = { ... }`),
# which is all the caller needs without adding a dependency.
ml_codex_memories_setting() { # $1=config.toml $2=key
  [ -f "$1" ] || return 0
  awk -v want="$2" '
    function scalar(v) {
      sub(/^[ \t]+/, "", v)
      if (v ~ /^"/) { v = substr(v, 2); sub(/".*/, "", v) }
      else if (v ~ /^\047/) { v = substr(v, 2); sub(/\047.*/, "", v) }
      else { sub(/[ \t]*[#,}].*/, "", v); sub(/[ \t]+$/, "", v) }
      return v
    }
    { sub(/\r$/, "") }
    /^[ \t]*(#|$)/ { next }
    /^[ \t]*\[\[?[^],]*\]\]?[ \t]*(#.*)?$/ {
      section = $0
      sub(/\][ \t]*(#.*)?$/, "", section)
      sub(/^[ \t]*\[/, "", section)
      gsub(/[ \t"\047]/, "", section)
      next
    }
    {
      eq = index($0, "=")
      if (eq == 0) next
      key = substr($0, 1, eq - 1)
      gsub(/[ \t"\047]/, "", key)
      val = substr($0, eq + 1)
      if ((section == "memories" && key == want) \
          || (section == "" && key == "memories." want)) {
        print scalar(val)
        exit
      }
      if (section == "" && key == "memories" && val ~ /^[ \t]*\{/) {
        sub(/^[ \t]*\{/, "", val)
        n = split(val, parts, ",")
        for (i = 1; i <= n; i++) {
          eq = index(parts[i], "=")
          key = substr(parts[i], 1, eq - 1)
          gsub(/[ \t"\047]/, "", key)
          if (key == want) { print scalar(substr(parts[i], eq + 1)); exit }
        }
      }
    }
  ' "$1" 2>/dev/null
}

# Per-session scratch directory (shared with the Claude Code plugin).
ml_state_dir() {
  printf '%s/state' "$(ml_data_dir)"
}

# Say out loud that jq is missing, then exit — never exit in silence.
#
# Mirrors claude-plugin/scripts/lib/common.sh (the canonical copy); keep the
# two in sync. Every hook parses its stdin with jq, so without it they do
# nothing, and the old bare `exit 0` meant a host with no jq (nixos, alpine, a
# slim container) ran a plugin that looked healthy while memories quietly
# stopped syncing. That contradicts the rule this plugin already states on the
# sync path: a failed sync is said out loud, never silently swallowed.
#
# The notice is a FIXED string precisely because a JSON encoder is the thing
# we are missing; nothing here interpolates untrusted input, so printf is safe.
ml_exit_without_jq() {
  local event="${1:-}" marker now mtime

  # Only speak up for someone who actually configured MemoryLake — an
  # unconfigured project must see no trace of this plugin. ml_load_config reads
  # frontmatter with awk, so it works without the jq we are missing.
  ml_load_config "$PWD" || exit 0

  if [ "$event" = "SessionStart" ]; then
    printf '%s\n' '{"systemMessage":"[MemoryLake] jq is not installed, so the plugin is inert: memories are NOT syncing and recall is unavailable. Install jq (brew install jq / apt-get install jq), then start a new session.","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"MemoryLake is installed but inoperative this session: its jq dependency is missing. Memory recall is UNAVAILABLE — if a search returns nothing, say the memory backend could not be reached rather than concluding the memory does not exist."}}'
    exit 0
  fi

  # stat's flags differ between BSD and GNU; try both, GNU FIRST. The order is
  # load-bearing: `-f` on GNU is file-SYSTEM mode, so it succeeds on a real file
  # and prints a block of filesystem stats instead of failing over to `-c %Y`,
  # and the arithmetic below then dies with `File: unbound variable`.
  marker="$(ml_state_dir)/no-jq-notice"
  now=$(date +%s)
  if [ -f "$marker" ]; then
    mtime=$(stat -c %Y "$marker" 2>/dev/null || stat -f %m "$marker" 2>/dev/null || printf '0')
    [ $((now - mtime)) -lt 14400 ] && exit 0
  fi
  mkdir -p "$(ml_state_dir)" 2>/dev/null && : >"$marker" 2>/dev/null
  printf '%s\n' '{"systemMessage":"[MemoryLake] jq is not installed, so memories are NOT being synced to MemoryLake. Local memory files are intact. Install jq (brew install jq / apt-get install jq) to enable syncing."}'
  exit 0
}
