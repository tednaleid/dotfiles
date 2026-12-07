#!/usr/bin/env bash
# ABOUTME: Claude Code status line script that displays directory, git branch,
# ABOUTME: model name, and color-coded context usage with a progress bar.

# Reads JSON from stdin (piped by Claude Code) and renders a status line.
# Format: directory branch ✔/✘ | Model Name | tokens [progress bar] pct%
#
# Context color: ANSI green -> yellow -> red based on percentage used.
# Uses terminal palette colors so the bar matches the active theme.
# Env var (optional):
#   CLAUDE_CONTEXT_GRADIENT  three comma-separated pcts (default 15,40,70)

set -euo pipefail

input=$(cat)

# --- Context gradient thresholds ---
# shellcheck disable=SC2034  # green_pct is documented in the env var format but the gradient starts green
IFS=',' read -r green_pct yellow_pct red_pct <<< "${CLAUDE_CONTEXT_GRADIENT:-15,40,70}"

# Returns the ANSI color code for a given percentage on the gradient
ansi_color_at() {
  local pct=$1
  if [ "$pct" -le "$yellow_pct" ]; then
    echo "32"  # green
  elif [ "$pct" -le "$red_pct" ]; then
    echo "33"  # yellow
  else
    echo "31"  # red
  fi
}

# --- Working directory (yellow, truncated for long paths) ---
cwd=$(echo "$input" | jq -r '.workspace.current_dir')
dir_display="${cwd/#$HOME/\~}"
depth=$(echo "$dir_display" | awk -F'/' '{print NF-1}')

if [ "$depth" -gt 5 ]; then
  dir_display=$(echo "$dir_display" | awk -F'/' '{printf "%s/%s/.../%s/%s", $1, $2, $(NF-1), $NF}')
elif [ "$depth" -gt 4 ]; then
  dir_display=$(echo "$dir_display" | awk -F'/' '{
    result=""
    for (i=NF-3; i<=NF; i++) {
      if (result!="") result=result"/"
      result=result $i
    }
    print result
  }')
fi

# --- Git branch + clean/dirty indicator ---
git_branch=""
if git -C "$cwd" rev-parse --git-dir > /dev/null 2>&1; then
  branch=$(git -C "$cwd" --no-optional-locks symbolic-ref --short HEAD 2>/dev/null \
        || git -C "$cwd" --no-optional-locks rev-parse --short HEAD 2>/dev/null)
  if [ -n "$branch" ]; then
    if [ -z "$(git -C "$cwd" --no-optional-locks status --porcelain 2>/dev/null)" ]; then
      git_branch=" \033[32m${branch} ✔\033[0m"
    else
      git_branch=" \033[32m${branch}\033[31m ✘\033[0m"
    fi
  fi
fi

# --- Model name ---
model=$(echo "$input" | jq -r '.model.display_name')

# --- Context usage (color-coded progress bar) ---
# total_input_tokens is the current context size. used_percentage is that size as a share of the
# auto-compact window (about 400k on 1M models by default), so 100% is where auto-compact fires.
used_pct=$(echo "$input" | jq -r '.context_window.used_percentage // empty')
window_size=$(echo "$input" | jq -r '.context_window.context_window_size // 200000')
used_tokens=$(echo "$input" | jq -r '.context_window.total_input_tokens // empty')

# Shows 150000 as 150k and 1000000 as 1M
short_tokens() {
  local tokens=$1
  if [ "$tokens" -ge 1000000 ] && [ $((tokens % 1000000)) -eq 0 ]; then
    echo "$((tokens / 1000000))M"
  elif [ "$tokens" -ge 1000 ]; then
    echo "$((tokens / 1000))k"
  else
    echo "$tokens"
  fi
}

has_pct=false
if [ -n "$used_pct" ] && [ "$used_pct" != "null" ]; then
  has_pct=true
fi

if [ -z "$used_tokens" ]; then
  if $has_pct; then
    used_tokens=$(awk "BEGIN {printf \"%.0f\", $used_pct / 100 * $window_size}")
  else
    used_tokens=0
  fi
fi

token_display=$(short_tokens "$used_tokens")

# The auto-compact window is not in the input. CLAUDE_CODE_AUTO_COMPACT_WINDOW names it when set;
# otherwise it is worked out from tokens / percentage and rounded to the nearest 100k.
compact_display=""
if [ -n "${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}" ]; then
  compact_display=" of ${CLAUDE_CODE_AUTO_COMPACT_WINDOW}"
elif $has_pct && [ "$used_tokens" -gt 0 ] && awk "BEGIN {exit !($used_pct > 0)}"; then
  compact_window=$(awk "BEGIN {printf \"%.0f\", int($used_tokens * 100 / $used_pct / 100000 + 0.5) * 100000}")
  if [ "$compact_window" -gt 0 ]; then
    compact_display=" of $(short_tokens "$compact_window")"
  fi
fi

if $has_pct; then
  used_int=$(printf "%.0f" "$used_pct")
else
  used_int=0
fi

color_code="\033[$(ansi_color_at "$used_int")m"

if $has_pct; then
  filled=$((used_int / 5))
  bar=""
  for ((i=0; i<20; i++)); do
    if [ "$i" -lt "$filled" ]; then
      bar+="${color_code}█"
    else
      # Unfilled cells show their position's color, dimmed
      bar+="\033[2;$(ansi_color_at $((i * 5)))m░\033[22m"
    fi
  done
  context_display="${color_code}${token_display} [${bar}${color_code}] ${used_pct}%${compact_display}\033[0m"
else
  context_display="${color_code}${token_display}\033[0m"
fi

# --- Render ---
printf "\033[33m%s\033[0m%b | %s | %b" "$dir_display" "$git_branch" "$model" "$context_display"
