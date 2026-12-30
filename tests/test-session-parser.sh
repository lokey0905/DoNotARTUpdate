#!/usr/bin/env bash

set -eu

PATH="/usr/bin:/bin:$PATH"
export PATH
export TMPDIR="${TMPDIR:-/tmp}"

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
module_prop_before="$(cksum "$ROOT/module.prop")"

art_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/pending-art-train.dumpsys" \
    bash "$ROOT/service.sh" --check-sessions
)"

printf '%s\n' "$art_output" \
  | grep -q 'parent=100.*ready=true'

non_art_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/pending-non-art-train.dumpsys" \
    bash "$ROOT/service.sh" --check-sessions
)"

[ -z "$non_art_output" ]

state1_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/state1-factory-art.dumpsys" \
    bash "$ROOT/service.sh" --check-state
)"

printf '%s\n' "$state1_output" | grep -q '\[狀態1\]'
if printf '%s\n' "$state1_output" | grep -q '\[狀態2\]\|\[狀態3\]'; then
  exit 1
fi

state2_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/pending-art-train.dumpsys" \
    bash "$ROOT/service.sh" --check-state
)"

printf '%s\n' "$state2_output" | grep -q '\[狀態2\].*parent=100.*ready=true'

state3_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/state3-updated-art.dumpsys" \
    bash "$ROOT/service.sh" --check-state
)"

printf '%s\n' "$state3_output" | grep -q '\[狀態3\].*Active=340000000.*Factory=330443060'
if printf '%s\n' "$state3_output" | grep -q '\[狀態2\]'; then
  exit 1
fi

module_prop_after="$(cksum "$ROOT/module.prop")"
[ "$module_prop_before" = "$module_prop_after" ]

status_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/state1-factory-art.dumpsys" \
    bash "$ROOT/service.sh" --status
)"
printf '%s\n' "$status_output" | grep -q 'ART 狀態：目前使用出廠版本'
printf '%s\n' "$status_output" | grep -q '最近成功檢查：'
printf '%s\n' "$status_output" | grep -q '最近 5 批取消紀錄'
[ "$module_prop_before" = "$(cksum "$ROOT/module.prop")" ]

mixed_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/pending-art-wrapped-children.dumpsys" \
    bash "$ROOT/service.sh" --status
)"
printf '%s\n' "$mixed_output" | grep -q '已辨識的 ART 更新：1 批'
printf '%s\n' "$mixed_output" | grep -q '非 ART 更新：1 批（1 批待重啟）'
draft_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/draft-unnamed-sessions.dumpsys" \
    bash "$ROOT/service.sh" --status
)"
printf '%s\n' "$draft_output" | grep -q '待辨識：2 項'
printf '%s\n' "$draft_output" | grep -q '非 ART 更新：0 批'

same_version_output="$(
  SESSION_GUARD_DUMPSYS_FILE="$ROOT/tests/fixtures/same-version-art-samsung.dumpsys" \
    bash "$ROOT/service.sh" --status
)"
printf '%s\n' "$same_version_output" | grep -q '版本與出廠相同'
if printf '%s\n' "$same_version_output" | grep -q '目前已套用 ART 更新'; then exit 1; fi
[ "$module_prop_before" = "$(cksum "$ROOT/module.prop")" ]

printf '%s\n' "$art_output"
printf '%s\n' 'non-ART fixture: no match'
printf '%s\n' 'state 1: factory ART with no pending session'
printf '%s\n' 'state 2: pending ART train waiting for reboot'
printf '%s\n' 'state 3: updated ART already active'
printf '%s\n' 'same version: non-factory active copy is preserved'
printf '%s\n' 'status: separate ART, non-ART and unknown drafts, with background and history sections'
