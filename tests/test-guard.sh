#!/usr/bin/env bash
set -eu
export PATH="/usr/bin:/bin:$PATH"
export TMPDIR="${TMPDIR:-/tmp}"
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
. "$ROOT/lib/art-guard.sh"
eval "$(declare -f guard_dump | sed '1s/guard_dump/guard_dump_real/')"
. "$ROOT/action.sh"
# Keep the real confirmation parser; fallback flow tests mock human decisions.
eval "$(declare -f action_confirm | sed '1s/action_confirm/action_confirm_real/')"
TEST_ROOT=$(mktemp -d "$TMPDIR/art-guard-tests.XXXXXXXX")
TEST_ROOT=$(cd "$TEST_ROOT" && pwd -P)
TMP_REAL=$(cd "$TMPDIR" && pwd -P)
case "$TEST_ROOT" in "$TMP_REAL"/art-guard-tests.*) ;; *) exit 1 ;; esac
trap 'rm -rf -- "$TEST_ROOT"' EXIT
TOTAL=0

expect_fail() { if "$@"; then echo "Expected failure: $*"; return 1; fi; }
assert_eq() { [ "$1" = "$2" ] || { printf 'Expected <%s>, got <%s>\n' "$2" "$1"; return 1; }; }

setup() {
  local base="$TEST_ROOT/$TOTAL"
  mkdir -p "$base/module" "$base/state" "$base/active" "$base/system/apex" "$base/modules" "$base/updates"
  guard_init "$base/module"
  G_LIB="$ROOT/lib"
  G_STATE="$base/state"
  G_MODULES="$base/modules"
  G_UPDATES="$base/updates"
  G_ACTIVE_ROOT="$base/active"
  G_DECOMPRESSED_ROOT="$base/decompressed"
  G_FACTORY_ROOTS="$base/system/apex"
  G_BOOT=boot-1
  G_LOCK="$G_STATE/lock-$G_BOOT"
  mkdir "$G_LOCK"
  printf 'test update\n' > "$G_ACTIVE_ROOT/com.google.android.art@340000000.apex"
  printf 'factory image\n' > "$base/system/apex/com.google.android.art.apex"
  cp "$ROOT/module.prop" "$G_MODULE/module.prop"
  sed -e "s|/data/apex/active|$G_ACTIVE_ROOT|g" -e "s|/system/apex|$G_FACTORY_ROOTS|g" \
    "$ROOT/tests/fixtures/state3-updated-art.dumpsys" > "$base/updated"
  sed "s|/system/apex|$G_FACTORY_ROOTS|g" "$ROOT/tests/fixtures/state1-factory-art.dumpsys" > "$base/factory"
  sed "s|/system/apex|$G_FACTORY_ROOTS|g" "$ROOT/tests/fixtures/pending-art-train.dumpsys" > "$base/pending"
  SNAPSHOT="$base/updated"
  CASE_DIR="$base"
  CANCEL_BEHAVIOR=complete
  UNINSTALL_BEHAVIOR=success
  QUERY_FAIL=0
  CONFIRM_COUNT=0
  CONFIRM_BEHAVIOR=accept
  SDK=34
  APEX_UPDATABLE=true
  BOOT_COMPLETED=1
  : > "$base/calls"
  guard_property() {
    case "$1" in
      ro.build.version.sdk) echo "$SDK" ;;
      ro.apex.updatable) echo "$APEX_UPDATABLE" ;;
      sys.boot_completed) echo "$BOOT_COMPLETED" ;;
    esac
  }
  guard_boot_id() { echo boot-1; }
  id() { echo 0; }
  sleep() { :; }
  timeout() { [ "$2" = sync ] || { echo "Unexpected external command: $*"; return 1; }; }
  guard_dump() {
    echo x >> "$CASE_DIR/dumps"
    [ "$QUERY_FAIL" = 0 ] || return 1
    if [ -f "$CASE_DIR/cancelled" ]; then cat "$CASE_DIR/factory"; else cat "$SNAPSHOT"; fi
  }
  guard_command() {
    printf '%s\n' "$*" >> "$CASE_DIR/calls"
    case "$1" in
      install-abandon)
        [ "$CANCEL_BEHAVIOR" != complete ] || touch "$CASE_DIR/cancelled"
        echo Success
        ;;
      uninstall)
        case "$UNINSTALL_BEHAVIOR" in
          success) echo Success ;;
          fail) echo 'Failure [DELETE_FAILED_ABORTED: Failed to uninstall apex com.google.android.art]'; return 1 ;;
          permission) echo 'SecurityException: permission denied'; return 1 ;;
          timeout) return 124 ;;
          ambiguous) echo 'unknown response' ;;
        esac
        ;;
      *) echo "Unexpected package command $*"; return 1 ;;
    esac
  }
  action_confirm() {
    CONFIRM_COUNT=$((CONFIRM_COUNT + 1))
    case "$CONFIRM_BEHAVIOR" in
      cancel) return 1 ;;
      cancel-second) [ "$CONFIRM_COUNT" != 2 ] || return 1 ;;
      change) SNAPSHOT="$CASE_DIR/factory" ;;
      pause) touch "$G_MODULE/disable_session_guard" ;;
    esac
  }
}

run() {
  # Focused local reruns can select a subset by function name.
  if [ -n "${TEST_FILTER:-}" ] && [[ ! "$2" =~ $TEST_FILTER ]]; then return 0; fi
  TOTAL=$((TOTAL + 1))
  # Each test gets a fresh process and a sandbox containing only synthetic files.
  local rc
  set +e
  (set -e; setup; "$2"; guard_cleanup) > "$TEST_ROOT/output" 2>&1
  rc=$?
  set -e
  if [ "$rc" = 0 ]; then
    printf 'PASS %02d %s\n' "$TOTAL" "$1"
  else
    printf 'FAIL %02d %s\n' "$TOTAL" "$1"
    cat "$TEST_ROOT/output"
    exit 1
  fi
}

modern_fields() {
  sed 's/mStagedSession/mSession/g' "$CASE_DIR/updated" > "$CASE_DIR/modern"
  SNAPSHOT="$CASE_DIR/modern"
  guard_scan
  assert_eq "$G_ART_STATE" updated
  assert_eq "$G_PENDING" ''
  assert_eq "$G_BUSY" 0
}
missing_flags() {
  sed 's/mDestroyed=false//g' "$CASE_DIR/pending" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_scan
}
missing_parent() {
  sed 's/mParentSessionId=100/mParentSessionId=999/' "$CASE_DIR/pending" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_scan
}
missing_child_link() {
  sed 's/mChildSessionIds=\[101\]/mChildSessionIds=[199]/' "$CASE_DIR/pending" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_scan
}
unresolved_package() {
  sed 's/appPackageName=com.google.android.art/appPackageName=null/' "$CASE_DIR/pending" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_scan
}
draft_setup() {
  sed "s|/system/apex|$G_FACTORY_ROOTS|g" "$ROOT/tests/fixtures/draft-unnamed-sessions.dumpsys" > "$CASE_DIR/draft"
  SNAPSHOT="$CASE_DIR/draft"
}
draft_sessions() {
  draft_setup
  guard_cycle
  assert_eq "$G_ART_STATE" factory
  assert_eq "$G_DRAFTS" 2
  assert_eq "$G_BUSY" 3
  assert_eq "$G_PENDING" ''
  [ ! -s "$CASE_DIR/calls" ]
  grep -q '監控中｜ART 330443060（原廠）.*待辨識 2 項' "$G_MODULE/module.prop"
  grep -q '\[準備中\] 2 筆' "$G_STATE/guard.log"
  G_READONLY=1
  guard_user_report > "$CASE_DIR/report"
  grep -q '目前使用出廠版本' "$CASE_DIR/report"
  grep -q '待辨識：2 項' "$CASE_DIR/report"
  grep -q '非 ART 更新：0 批' "$CASE_DIR/report"
  draft_with_pending
  guard_user_report > "$CASE_DIR/pending-report"
  grep -q '待套用的 ART 更新：.*100' "$CASE_DIR/pending-report"
  grep -q '待辨識：2 項' "$CASE_DIR/pending-report"
}
draft_standalone() {
  draft_setup
  sed -e '/  Active Session 400:/,/    Active Child Session 401:/{ /    Active Child Session 401:/!d; }' \
    -e '/    Active Child Session 402:/,/^Finalized install sessions:/{ /^Finalized install sessions:/!d; }' \
    -e 's/mParentSessionId=400/mParentSessionId=-1/' "$CASE_DIR/draft" > "$CASE_DIR/standalone"
  SNAPSHOT="$CASE_DIR/standalone"
  guard_scan
  assert_eq "$G_DRAFTS" 1
  assert_eq "$G_BUSY" 1
  assert_eq "$G_PENDING" ''
}
draft_with_pending() {
  draft_setup
  sed '/^Finalized install sessions:/,$d' "$CASE_DIR/draft" > "$CASE_DIR/mixed"
  sed '1d' "$CASE_DIR/pending" >> "$CASE_DIR/mixed"
  SNAPSHOT="$CASE_DIR/mixed"
  guard_scan
  assert_eq "$G_DRAFTS" 2
  assert_eq "$G_BUSY" 5
  assert_eq "$G_PENDING" ' 100'
}
draft_cancel_known_only() {
  draft_with_pending
  guard_command() {
    printf '%s\n' "$*" >> "$CASE_DIR/calls"
    [ "$*" = 'install-abandon 100' ] || return 1
    cp "$CASE_DIR/draft" "$CASE_DIR/mixed"
    echo Success
  }
  guard_cycle
  assert_eq "$(cat "$CASE_DIR/calls")" 'install-abandon 100'
  assert_eq "$G_DRAFTS" 2
  assert_eq "$G_BUSY" 3
  assert_eq "$G_PENDING" ''
  guard_stats_load
  assert_eq "$S_COUNT" 1
}
draft_blocks_restore() {
  draft_setup
  sed '/^Finalized install sessions:/,$d' "$CASE_DIR/draft" > "$CASE_DIR/mixed"
  sed '1d' "$CASE_DIR/updated" >> "$CASE_DIR/mixed"
  SNAPSHOT="$CASE_DIR/mixed"
  guard_scan
  assert_eq "$G_ART_STATE" updated
  assert_eq "$G_APEX_SAFE" true
  assert_eq "$G_DRAFTS" 2
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
  [ ! -e "$G_STATE/restore.state" ]
}
draft_count_resets() {
  draft_with_pending
  SNAPSHOT="$CASE_DIR/factory"
  guard_scan
  assert_eq "$G_DRAFTS" 0
  assert_eq "$G_BUSY" 0
}
draft_invalid() {
  draft_with_pending
  sed "$1" "$CASE_DIR/mixed" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
draft_missing_package() { draft_invalid '/Active Child Session 401:/,/Active Child Session 402:/{s/appPackageName=null//;}'; }
draft_empty_package() { draft_invalid '/Active Child Session 401:/,/Active Child Session 402:/{s/appPackageName=null/appPackageName=/;}'; }
draft_committed() { draft_invalid '/Active Child Session 401:/,/Active Child Session 402:/{s/mCommitted=false/mCommitted=true/;}'; }
draft_ready() { draft_invalid '/Active Child Session 401:/,/Active Child Session 402:/{s/mSessionReady=false/mSessionReady=true/;}'; }
draft_parent_committed() { draft_invalid '/Active Session 400:/,/Active Child Session 401:/{s/mCommitted=false/mCommitted=true/;}'; }
draft_parent_ready() { draft_invalid '/Active Session 400:/,/Active Child Session 401:/{s/mSessionReady=false/mSessionReady=true/;}'; }
draft_missing_parent() { draft_invalid 's/mParentSessionId=400/mParentSessionId=999/'; }
draft_bad_link() { draft_invalid 's/mChildSessionIds=\[401, 402\]/mChildSessionIds=[401]/'; }
draft_unknown_committed() { draft_invalid '/Active Child Session 401:/,/Active Child Session 402:/{s/mCommitted=false//;}'; }
draft_unknown_ready() { draft_invalid '/Active Child Session 401:/,/Active Child Session 402:/{s/mSessionReady=false//;}'; }
apk_setup() {
  sed "s|/system/apex|$G_FACTORY_ROOTS|g" "$ROOT/tests/fixtures/unnamed-apk-oppo.dumpsys" > "$CASE_DIR/apk"
  SNAPSHOT="$CASE_DIR/apk"
}
apk_with_pending() {
  apk_setup
  sed '/^Finalized install sessions:/,$d' "$CASE_DIR/apk" > "$CASE_DIR/mixed"
  sed '1d' "$CASE_DIR/pending" >> "$CASE_DIR/mixed"
  SNAPSHOT="$CASE_DIR/mixed"
}
apk_unnamed_sessions() {
  apk_setup
  guard_cycle
  assert_eq "$G_ART_STATE" factory
  assert_eq "$G_DRAFTS" 0
  assert_eq "$G_BUSY" 4
  assert_eq "$G_OTHER" 2
  assert_eq "$G_OTHER_READY" 2
  assert_eq "$G_PENDING" ''
  [ ! -s "$CASE_DIR/calls" ]
  grep -q '監控中｜ART 341913000（原廠）' "$G_MODULE/module.prop"
}
apk_cancel_art_only() {
  apk_with_pending
  guard_command() {
    printf '%s\n' "$*" >> "$CASE_DIR/calls"
    [ "$*" = 'install-abandon 100' ] || return 1
    sed '/^Finalized install sessions:/,$d' "$CASE_DIR/apk" > "$CASE_DIR/mixed"
    sed '1d' "$CASE_DIR/factory" >> "$CASE_DIR/mixed"
    echo Success
  }
  guard_cycle
  assert_eq "$(cat "$CASE_DIR/calls")" 'install-abandon 100'
  assert_eq "$G_PENDING" ''
  assert_eq "$G_OTHER" 2
  guard_stats_load
  assert_eq "$S_COUNT" 1
}
# Mutate one unnamed child while a real ART train is pending: a rejected dump
# must neither cancel nor report a healthy state.
apk_invalid() {
  apk_with_pending
  sed "/Active Child Session 1787915080:/,/Active Session 1171195468:/{$1;}" "$CASE_DIR/mixed" > "$CASE_DIR/bad"
  if cmp -s "$CASE_DIR/mixed" "$CASE_DIR/bad"; then echo 'Mutation did not apply'; return 1; fi
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_cycle
  case "$G_ERROR" in *'unresolved package 1787915080'*) ;; *) echo "Unexpected error: $G_ERROR"; return 1 ;; esac
  [ ! -s "$CASE_DIR/calls" ]
}
apk_apex_flag() {
  local flags
  for flags in 0x520012 0x530012 0x560012 0x570012 0x5a0012 0x5b0012 0x5e0012 0x5f0012 0x20000; do
    apk_invalid "s/installFlags=0x500012 /installFlags=$flags /"
  done
}
apk_wrapped_flag() { apk_invalid 's/installFlags=0x500012 /installFlags=0x500\n012 /'; }
apk_missing_flag() { apk_invalid 's/installFlags=0x500012 //'; }
apk_bad_flag() { apk_invalid 's/installFlags=0x500012 /installFlags=5242898 /'; }
apk_empty_package() { apk_invalid 's/appPackageName=null /appPackageName= /'; }
apk_missing_package() { apk_invalid 's/appPackageName=null //'; }
query_failure() {
  QUERY_FAIL=1
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
startup_query_threshold() {
  G_STARTUP_WAIT=1
  QUERY_FAIL=1
  local attempt
  for attempt in 1 2 3 4; do
    expect_fail guard_cycle
    if [ "$attempt" -lt 3 ]; then
      grep -q "等待系統服務.*30 秒後重試（$attempt/3）" "$G_MODULE/module.prop"
    else
      grep -q '無法確認 ART 狀態' "$G_MODULE/module.prop"
      assert_eq "$G_STARTUP_WAIT" 0
    fi
  done
  assert_eq "$G_STARTUP_FAILURES" 3
  [ ! -s "$CASE_DIR/calls" ]
  [ ! -e "$G_STATE/restore.state" ]
}
startup_query_recovery() {
  G_STARTUP_WAIT=1
  QUERY_FAIL=1
  expect_fail guard_cycle
  QUERY_FAIL=0
  SNAPSHOT="$CASE_DIR/factory"
  guard_cycle
  assert_eq "$G_STARTUP_WAIT" 0
  assert_eq "$G_STARTUP_FAILURES" 0
  grep -q '監控中｜ART' "$G_MODULE/module.prop"
  # Later failures must not get a new startup grace period.
  QUERY_FAIL=1
  expect_fail guard_cycle
  grep -q '無法確認 ART 狀態' "$G_MODULE/module.prop"
  [ ! -s "$CASE_DIR/calls" ]
}
startup_parse_immediate() {
  G_STARTUP_WAIT=1
  sed 's/appPackageName=com.google.android.art/appPackageName=null/' "$CASE_DIR/pending" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_cycle
  assert_eq "$G_SCAN_ERROR" parse
  assert_eq "$G_STARTUP_WAIT" 0
  grep -q '無法確認 ART 狀態.*解析失敗' "$G_MODULE/module.prop"
  [ ! -e "$G_STATE/query-error.log" ]
  QUERY_FAIL=1
  expect_fail guard_cycle
  grep -q '無法確認 ART 狀態' "$G_MODULE/module.prop"
  [ ! -s "$CASE_DIR/calls" ]
}
startup_other_immediate() {
  G_STARTUP_WAIT=1
  guard_prepare_work() { guard_error 'synthetic temp failure'; return 1; }
  expect_fail guard_cycle
  assert_eq "$G_SCAN_ERROR" other
  assert_eq "$G_STARTUP_WAIT" 0
  grep -q '無法確認 ART 狀態.*synthetic temp failure' "$G_MODULE/module.prop"
  [ ! -s "$CASE_DIR/calls" ]
}
startup_manual_error() {
  QUERY_FAIL=1
  expect_fail guard_cycle
  assert_eq "$G_STARTUP_WAIT" 0
  grep -q '無法確認 ART 狀態' "$G_MODULE/module.prop"
  [ ! -s "$CASE_DIR/calls" ]
}
query_stderr_recorded() {
  G_STARTUP_WAIT=1
  guard_dump() { cat "$CASE_DIR/pending"; printf 'SecurityException: synthetic denial\n' >&2; }
  expect_fail guard_cycle
  assert_eq "$G_SCAN_ERROR" query
  grep -q '等待系統服務' "$G_MODULE/module.prop"
  grep -qx 'exit_code=0' "$G_STATE/query-error.log"
  grep -qx 'SecurityException: synthetic denial' "$G_STATE/query-error.log"
  grep -qx 'boot=boot-1' "$G_STATE/query-error.log"
  [ ! -s "$CASE_DIR/calls" ]
}
query_stdout_recorded() {
  G_STARTUP_WAIT=1
  guard_dump() { printf "*** SERVICE 'package' DUMP TIMEOUT (25000ms) EXPIRED ***\n"; }
  expect_fail guard_cycle
  assert_eq "$G_SCAN_ERROR" query
  grep -q '等待系統服務' "$G_MODULE/module.prop"
  grep -Fq "*** SERVICE 'package' DUMP TIMEOUT (25000ms) EXPIRED ***" "$G_STATE/query-error.log"
  [ ! -s "$CASE_DIR/calls" ]
}
query_readonly_no_record() {
  printf 'previous diagnostic\n' > "$G_STATE/query-error.log"
  cp "$G_MODULE/module.prop" "$CASE_DIR/prop-before"
  G_READONLY=1
  QUERY_FAIL=1
  expect_fail guard_scan
  assert_eq "$(cat "$G_STATE/query-error.log")" 'previous diagnostic'
  cmp "$G_MODULE/module.prop" "$CASE_DIR/prop-before"
  [ ! -s "$CASE_DIR/calls" ]
}
query_log_bounded() {
  guard_dump() { head -c 40000 /dev/zero | tr '\000' x >&2; return 124; }
  expect_fail guard_cycle
  grep -qx 'exit_code=124' "$G_STATE/query-error.log"
  [ "$(wc -c < "$G_STATE/query-error.log")" -lt 17000 ]
  [ ! -s "$CASE_DIR/calls" ]
}
query_log_atomic_failure() {
  printf 'previous diagnostic\n' > "$G_STATE/query-error.log"
  mv() { case "$*" in *query-error.log*) return 1 ;; *) command mv "$@" ;; esac; }
  QUERY_FAIL=1
  expect_fail guard_cycle
  assert_eq "$(cat "$G_STATE/query-error.log")" 'previous diagnostic'
  grep -q '無法保存 PackageManager 原始查詢錯誤' "$G_STATE/guard.log"
  [ "$(find "$G_STATE" -name 'query-error.*' -type f | wc -l | tr -d ' ')" = 1 ]
  [ ! -s "$CASE_DIR/calls" ]
}
query_log_directory() {
  mkdir "$G_STATE/query-error.log"
  QUERY_FAIL=1
  expect_fail guard_cycle
  [ -z "$(find "$G_STATE/query-error.log" -type f)" ]
  grep -q '無法確認 ART 狀態' "$G_MODULE/module.prop"
  [ ! -s "$CASE_DIR/calls" ]
}
service_startup_setup() {
  cp "$ROOT/service.sh" "$G_MODULE/service.sh"
  mkdir "$G_MODULE/lib"
  # Exercise the actual service loop with deterministic query results and no adb.
  cat > "$G_MODULE/lib/art-guard.sh" <<'MOCK'
. "$TEST_REAL_LIB"
eval "$(declare -f guard_init | sed '1s/guard_init/guard_init_real/')"
guard_init() {
  guard_init_real "$1"
  G_LIB="${TEST_REAL_LIB%/*}"
  G_STATE="$TEST_CASE/service-state"
  G_MODULES="$TEST_CASE/modules"
  G_UPDATES="$TEST_CASE/updates"
}
guard_property() {
  case "$1" in
    ro.build.version.sdk) echo 34 ;;
    ro.apex.updatable) echo true ;;
    sys.boot_completed) echo 1 ;;
  esac
}
guard_boot_id() { echo boot-service; }
id() { echo 0; }
guard_dump() {
  local n=0
  [ ! -f "$TEST_CASE/service-count" ] || read -r n < "$TEST_CASE/service-count"
  n=$((n + 1))
  printf '%s\n' "$n" > "$TEST_CASE/service-count"
  if [ "$n" = 4 ]; then cat "$TEST_CASE/factory"; else echo 'synthetic query unavailable' >&2; return 1; fi
}
guard_command() {
  printf '%s\n' "$*" >> "$TEST_CASE/service-calls"
  echo "cmd: Can't find service: package" >&2
  return 255
}
sleep() {
  printf '%s\n' "$1" >> "$TEST_CASE/service-sleeps"
  grep '^description=' "$G_MODULE/module.prop" >> "$TEST_CASE/service-descriptions"
  [ "$(cat "$TEST_CASE/service-count")" -lt 5 ] || exit 0
}
MOCK
}
startup_service_loop() {
  service_startup_setup
  TEST_REAL_LIB="$ROOT/lib/art-guard.sh" TEST_CASE="$CASE_DIR" bash "$G_MODULE/service.sh"
  assert_eq "$(cat "$CASE_DIR/service-count")" 5
  assert_eq "$(wc -l < "$CASE_DIR/service-sleeps" | tr -d ' ')" 5
  expect_fail grep -qv '^30$' "$CASE_DIR/service-sleeps"
  assert_eq "$(grep -c '等待系統服務' "$CASE_DIR/service-descriptions")" 2
  assert_eq "$(grep -c '無法確認 ART 狀態' "$CASE_DIR/service-descriptions")" 2
  assert_eq "$(grep -c '監控中｜ART' "$CASE_DIR/service-descriptions")" 1
  # The ready query runs every loop; its failure always forces a full scan.
  assert_eq "$(sort -u "$CASE_DIR/service-calls")" 'list staged-sessions --only-ready --only-sessionid --only-parent'
  assert_eq "$(wc -l < "$CASE_DIR/service-calls" | tr -d ' ')" 5
}
startup_once_mode() {
  service_startup_setup
  expect_fail env TEST_REAL_LIB="$ROOT/lib/art-guard.sh" TEST_CASE="$CASE_DIR" bash "$G_MODULE/service.sh" --once
  assert_eq "$(cat "$CASE_DIR/service-count")" 1
  [ ! -e "$CASE_DIR/service-sleeps" ]
  assert_eq "$(wc -l < "$CASE_DIR/service-calls" | tr -d ' ')" 1
  grep -q '無法確認 ART 狀態' "$G_MODULE/module.prop"
}
service_ready_setup() {
  service_startup_setup
  # Every snapshot succeeds; the ready list for each loop comes from READY_n.
  cat >> "$G_MODULE/lib/art-guard.sh" <<'MOCK'
guard_dump() {
  local n=0
  [ ! -f "$TEST_CASE/service-count" ] || read -r n < "$TEST_CASE/service-count"
  printf '%s\n' "$((n + 1))" > "$TEST_CASE/service-count"
  cat "$TEST_CASE/factory"
}
guard_command() {
  local n=0
  [ ! -f "$TEST_CASE/service-loop" ] || read -r n < "$TEST_CASE/service-loop"
  n=$((n + 1))
  printf '%s\n' "$n" > "$TEST_CASE/service-loop"
  [ ! -f "$TEST_CASE/READY_$n" ] || cat "$TEST_CASE/READY_$n"
  [ -f "$TEST_CASE/READY_$n" ] || cat "$TEST_CASE/READY_default"
  # AOSP exits 1 even after printing a complete list.
  return 1
}
sleep() {
  [ "$(cat "$TEST_CASE/service-loop")" -lt 12 ] || exit 0
}
MOCK
}
service_ready_unchanged() {
  service_ready_setup
  printf '211439819\n1853444564\n' > "$CASE_DIR/READY_default"
  TEST_REAL_LIB="$ROOT/lib/art-guard.sh" TEST_CASE="$CASE_DIR" bash "$G_MODULE/service.sh"
  # Loop 1 scans, loops 2-10 see the same ready trains, loop 11 is periodic.
  assert_eq "$(cat "$CASE_DIR/service-count")" 2
}
service_ready_changed() {
  service_ready_setup
  printf '211439819\n' > "$CASE_DIR/READY_default"
  printf '1853444564\n211439819\n' > "$CASE_DIR/READY_4"
  TEST_REAL_LIB="$ROOT/lib/art-guard.sh" TEST_CASE="$CASE_DIR" bash "$G_MODULE/service.sh"
  # Loop 1, then one scan each time the ready set changes (loops 4 and 5);
  # the periodic counter restarts at loop 5, so 12 loops contain no other scan.
  assert_eq "$(cat "$CASE_DIR/service-count")" 3
}
ready_ids_parsing() {
  guard_command() { printf '%s' "$READY_OUT"; return "$READY_RC"; }
  READY_OUT='22
3
' READY_RC=1
  assert_eq "$(guard_ready_ids)" '3 22 '
  READY_OUT='' READY_RC=1
  assert_eq "$(guard_ready_ids)" ''
  READY_OUT='12' READY_RC=0
  assert_eq "$(guard_ready_ids)" '12 '
  READY_OUT="cmd: Can't find service: package" READY_RC=1
  expect_fail guard_ready_ids
  READY_OUT='12' READY_RC=255
  expect_fail guard_ready_ids
}
truncated_dump() {
  sed '/Historical install sessions:/d' "$CASE_DIR/updated" > "$CASE_DIR/bad"
  SNAPSHOT="$CASE_DIR/bad"
  expect_fail guard_scan
}
finalized_sessions() {
  SNAPSHOT="$ROOT/tests/fixtures/finalized-art-samsung.dumpsys"
  guard_scan
  assert_eq "$G_ART_STATE" factory
  assert_eq "$G_PENDING" ''
  assert_eq "$G_BUSY" 0
}
finalized_with_pending() {
  sed '/Historical install sessions:/i\Finalized install sessions:' "$CASE_DIR/pending" > "$CASE_DIR/finalized"
  SNAPSHOT="$CASE_DIR/finalized"
  guard_scan
  assert_eq "$G_PENDING" ' 100'
  assert_eq "$G_BUSY" 2
}
child_session_heading() {
  sed 's/Session 101:/Child Session 101:/' "$CASE_DIR/pending" > "$CASE_DIR/child"
  SNAPSHOT="$CASE_DIR/child"
  guard_scan
  assert_eq "$G_PENDING" ' 100'
}
samsung_active_sessions() {
  SNAPSHOT="$ROOT/tests/fixtures/pending-art-samsung.dumpsys"
  sed -e '/^  Session ID: 100$/,+1d' -e '/^  Active Session 100:/,/^Finalized install sessions:/{ /^Finalized install sessions:/!d; }' "$SNAPSHOT" > "$CASE_DIR/factory"
  guard_scan
  assert_eq "$G_ART_STATE" factory
  assert_eq "$G_PENDING" ' 100'
  assert_eq "$G_BUSY" 4
  assert_eq "$G_APEX_SAFE" false
  guard_cycle
  assert_eq "$(cat "$CASE_DIR/calls")" 'install-abandon 100'
}
samsung_broken_child() {
  sed 's/mParentSessionId=100/mParentSessionId=999/' "$ROOT/tests/fixtures/pending-art-samsung.dumpsys" > "$CASE_DIR/broken-samsung"
  SNAPSHOT="$CASE_DIR/broken-samsung"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
wrapped_child_sessions() {
  SNAPSHOT="$ROOT/tests/fixtures/pending-art-wrapped-children.dumpsys"
  sed -e '/^  Session ID: 100$/,+1d' -e '/^  Active Session 100:/,/^Finalized install sessions:/{ /^Finalized install sessions:/!d; }' "$SNAPSHOT" > "$CASE_DIR/factory"
  guard_scan
  assert_eq "$G_ART_STATE" factory
  assert_eq "$G_PENDING" ' 100'
  assert_eq "$G_BUSY" 6
  assert_eq "$G_APEX_SAFE" false
  guard_cycle
  assert_eq "$(cat "$CASE_DIR/calls")" 'install-abandon 100'
}
wrapped_child_legacy() {
  sed 's/mSession/mStagedSession/g' "$ROOT/tests/fixtures/pending-art-wrapped-children.dumpsys" > "$CASE_DIR/wrapped"
  SNAPSHOT="$CASE_DIR/wrapped"
  guard_scan
  assert_eq "$G_PENDING" ' 100'
  assert_eq "$G_BUSY" 6
}
wrapped_child_invalid() {
  local edit="$1"
  sed "$edit" "$ROOT/tests/fixtures/pending-art-wrapped-children.dumpsys" > "$CASE_DIR/wrapped"
  SNAPSHOT="$CASE_DIR/wrapped"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
wrapped_child_no_comma() { wrapped_child_invalid 's/102, 10000000/102 10000000/'; }
wrapped_child_bad_token() { wrapped_child_invalid 's/102, 10000000/102, invalid/'; }
wrapped_child_unclosed() { wrapped_child_invalid 's/01] mSession/01 mSession/'; }
wrapped_child_wrong_parent() { wrapped_child_invalid 's/mParentSessionId=100/mParentSessionId=999/'; }
wrapped_child_duplicate() { wrapped_child_invalid 's/102, 10000000/101, 10000000/'; }
wrapped_child_truncated() {
  awk '{print} /mChildSessionIds=\[101/ {exit}' "$ROOT/tests/fixtures/pending-art-wrapped-children.dumpsys" > "$CASE_DIR/wrapped"
  SNAPSHOT="$CASE_DIR/wrapped"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
wrapped_child_boundary() {
  wrapped_child_invalid '/01] mSession/d'
}
orphan_fixture() {
  # Same shape as Redmi K30 (Android 12): a staged child whose parent is gone.
  awk -v failed="$1" '/Historical install sessions:/ {
      print "Orphaned install sessions:"
      print "  Session 700:"
      print "    appPackageName=com.google.android.extservices params.isMultiPackage=false params.isStaged=true"
      print "    mParentSessionId=399 mChildSessionIds=[] mCommitted=true mDestroyed=false"
      print "    mStagedSessionApplied=false mStagedSessionFailed=" failed " mStagedSessionReady=false"
      print ""
    } { print }' "$CASE_DIR/factory" > "$CASE_DIR/orphan"
  SNAPSHOT="$CASE_DIR/orphan"
}
orphaned_failed_sessions() {
  orphan_fixture true
  guard_cycle
  assert_eq "$G_BUSY" 0
  assert_eq "$G_PENDING" ''
  [ ! -s "$CASE_DIR/calls" ]
}
orphaned_live_sessions() {
  orphan_fixture false
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
orphaned_after_history() {
  orphan_fixture true
  sed -e '/^Orphaned install sessions:/d' -e '/Historical install sessions:/a\Orphaned install sessions:' \
    "$CASE_DIR/orphan" > "$CASE_DIR/late-orphan"
  grep -A1 'Historical install sessions:' "$CASE_DIR/late-orphan" | grep -q '^Orphaned'
  SNAPSHOT="$CASE_DIR/late-orphan"
  expect_fail guard_cycle
}
flattened_apex_rejected() {
  for APEX_UPDATABLE in false ''; do
    expect_fail guard_platform
    case "$G_ERROR" in *flattened*) ;; *) return 1 ;; esac
    SNAPSHOT="$CASE_DIR/pending"
    expect_fail guard_cycle
    [ ! -s "$CASE_DIR/calls" ]
  done
}
cancel_snapshot_count() {
  SNAPSHOT="$CASE_DIR/pending"
  guard_scan
  : > "$CASE_DIR/dumps"
  # Installer path: one pre-scan reused by the cycle, one reread after abandon.
  guard_cycle scanned
  grep -qx 'install-abandon 100' "$CASE_DIR/calls"
  assert_eq "$(wc -l < "$CASE_DIR/dumps" | tr -d ' ')" 1
}
stdout_timeout() {
  cp "$CASE_DIR/pending" "$CASE_DIR/timed-out"
  printf "\n*** SERVICE 'package' DUMP TIMEOUT (10000ms) EXPIRED ***\n" >> "$CASE_DIR/timed-out"
  SNAPSHOT="$CASE_DIR/timed-out"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
dump_timeout_arguments() {
  guard_prepare_work
  sed -n '/APEX session state:/,$p' "$CASE_DIR/factory" > "$CASE_DIR/art-part"
  sed '/APEX session state:/,$d' "$CASE_DIR/factory" > "$CASE_DIR/installs-part"
  timeout() {
    printf '%s\n' "$*" >> "$CASE_DIR/dump-calls"
    case "$*" in
      '30 dumpsys -t 25 package installs') cat "$CASE_DIR/installs-part" ;;
      '30 dumpsys -t 25 package com.google.android.art') cat "$CASE_DIR/art-part" ;;
      '30 dumpsys -t 25 package com.android.art') echo 'Unable to find package: com.android.art' ;;
      *) echo "Unexpected: $*"; return 1 ;;
    esac
  }
  guard_dump_real > "$CASE_DIR/queried"
  cmp "$CASE_DIR/queried" "$CASE_DIR/factory"
  assert_eq "$(wc -l < "$CASE_DIR/dump-calls" | tr -d ' ')" 3
  SNAPSHOT="$CASE_DIR/queried"
  guard_scan
  assert_eq "$G_ART_STATE" factory
  [ ! -e "$G_WORK/art-dump" ]
}
dump_query_failure() {
  guard_prepare_work
  timeout() {
    case "$*" in *installs) echo 'Active install sessions:' ;; *) return 124 ;; esac
  }
  rc=0
  guard_dump_real > /dev/null || rc=$?
  assert_eq "$rc" 124
  [ ! -e "$G_WORK/art-dump" ]
}
dump_both_art_names() {
  guard_prepare_work
  sed -n '/APEX session state:/,$p' "$CASE_DIR/factory" > "$CASE_DIR/art-part"
  sed 's/com.google.android.art/com.android.art/g' "$CASE_DIR/art-part" > "$CASE_DIR/aosp-part"
  sed '/APEX session state:/,$d' "$CASE_DIR/factory" > "$CASE_DIR/installs-part"
  timeout() {
    case "$*" in
      *installs) cat "$CASE_DIR/installs-part" ;;
      *com.google.android.art) cat "$CASE_DIR/art-part" ;;
      *com.android.art) cat "$CASE_DIR/aosp-part" ;;
    esac
  }
  guard_dump_real > "$CASE_DIR/both"
  SNAPSHOT="$CASE_DIR/both"
  expect_fail guard_scan
}
ready_false() {
  sed 's/mStagedSessionReady=true/mStagedSessionReady=false/' "$CASE_DIR/pending" > "$CASE_DIR/not-ready"
  SNAPSHOT="$CASE_DIR/not-ready"
  guard_scan
  guard_report > "$CASE_DIR/report"
  grep -q 'ready=false' "$CASE_DIR/report"
}
cancel_complete() {
  SNAPSHOT="$CASE_DIR/pending"
  guard_cycle
  grep -qx 'install-abandon 100' "$CASE_DIR/calls"
  assert_eq "$G_PENDING" ''
  [ ! -f "$G_STATE/restore.state" ]
}
cancel_unconfirmed() {
  SNAPSHOT="$CASE_DIR/pending"
  CANCEL_BEHAVIOR=stuck
  for attempt in 1 2 3 4; do expect_fail guard_cycle; done
  assert_eq "$(wc -l < "$CASE_DIR/calls" | tr -d ' ')" 3
  [ ! -f "$G_STATE/restore.state" ]
}
pause_gate() {
  touch "$G_MODULE/disable_session_guard"
  guard_cycle
  expect_fail guard_restore
  [ ! -s "$CASE_DIR/calls" ]
}
disable_gate() {
  touch "$G_MODULE/disable"
  guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
conflict_gate() {
  mkdir "$G_UPDATES/ART_Uninstall"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
monitor_gate() {
  touch "$G_MODULE/monitor_only"
  guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
restore_disabled() {
  touch "$G_MODULE/disable_auto_restore"
  guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
uninstall_success() {
  guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
  grep -qx 'uninstall --versionCode 340000000 com.google.android.art' "$CASE_DIR/calls"
  guard_cycle
  assert_eq "$(wc -l < "$CASE_DIR/calls" | tr -d ' ')" 1
  expect_fail guard_fallback_eligible
  [ -f "$G_ACTIVE_PATH" ]
}
post_reboot_success() {
  guard_cycle
  G_BOOT=boot-2
  SNAPSHOT="$CASE_DIR/factory"
  guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" restored
}
post_reboot_failure() {
  guard_cycle
  G_BOOT=boot-2
  expect_fail guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" verify_failed
  guard_fallback_eligible
}
uninstall_failed() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" failed
  guard_fallback_eligible
  expect_fail guard_cycle
  assert_eq "$(wc -l < "$CASE_DIR/calls" | tr -d ' ')" 1
}
uninstall_timeout() {
  UNINSTALL_BEHAVIOR=timeout
  expect_fail guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" blocked
  expect_fail guard_fallback_eligible
}
permission_failure() {
  UNINSTALL_BEHAVIOR=permission
  expect_fail guard_cycle
  expect_fail guard_fallback_eligible
}
ambiguous_success() {
  UNINSTALL_BEHAVIOR=ambiguous
  expect_fail guard_cycle
  expect_fail guard_fallback_eligible
}
apex_unsettled() {
  sed 's/State: SUCCESS/State: ACTIVATED/' "$CASE_DIR/updated" > "$CASE_DIR/unsettled"
  SNAPSHOT="$CASE_DIR/unsettled"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
apex_unknown() {
  sed '/APEX session state:/d' "$CASE_DIR/updated" > "$CASE_DIR/unknown"
  SNAPSHOT="$CASE_DIR/unknown"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
factory_never_removed() {
  SNAPSHOT="$CASE_DIR/factory"
  guard_cycle
  expect_fail action_fallback
  [ -f "$G_FACTORY_PATH" ]
  [ ! -s "$CASE_DIR/calls" ]
}
no_backup_no_fallback() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  printf 'corrupt\n' > "$R_BACKUP/artifact.apex"
  expect_fail action_fallback
  [ -f "$G_ACTIVE_PATH" ]
  assert_eq "$CONFIRM_COUNT" 0
}
fallback_cancelled() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  CONFIRM_BEHAVIOR=cancel
  expect_fail action_fallback
  [ -f "$G_ACTIVE_PATH" ]
  assert_eq "$CONFIRM_COUNT" 1
}
fallback_second_cancelled() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  CONFIRM_BEHAVIOR=cancel-second
  expect_fail action_fallback
  [ -f "$G_ACTIVE_PATH" ]
  assert_eq "$CONFIRM_COUNT" 2
}
fallback_success() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  printf 'unrelated\n' > "$G_ACTIVE_ROOT/com.android.media@999.apex"
  action_fallback
  [ ! -e "$G_ACTIVE_PATH" ]
  [ -f "$G_FACTORY_PATH" ]
  [ -f "$G_ACTIVE_ROOT/com.android.media@999.apex" ]
  [ -f "$R_BACKUP/artifact.apex" ]
  assert_eq "$CONFIRM_COUNT" 2
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
  expect_fail action_fallback
}
fallback_changed() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  CONFIRM_BEHAVIOR=change
  expect_fail action_fallback
  [ -f "$G_ACTIVE_ROOT/com.google.android.art@340000000.apex" ]
}
fallback_paused() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  CONFIRM_BEHAVIOR=pause
  expect_fail action_fallback
  [ -f "$G_ACTIVE_PATH" ]
}
lock_contended() {
  (G_LOCK=''; expect_fail guard_lock; guard_cleanup)
  [ -d "$G_LOCK" ]
}
missing_tmpdir_fallback() {
  TMPDIR="$CASE_DIR/missing-manager-tmp"
  mktemp() {
    assert_eq "$*" '-d /data/local/tmp/art-guard.XXXXXXXX' || return 1
    command mktemp -d "$CASE_DIR/work.XXXXXXXX"
  }
  guard_prepare_work
  [ -d "$G_WORK" ]
  [ ! -e "$TMPDIR" ]
}
temp_creation_failure() {
  mktemp() { return 1; }
  expect_fail guard_prepare_work
  [ -n "$G_ERROR" ]
  assert_eq "$G_WORK" ''
}
temp_permission_failure() {
  chmod() { return 1; }
  expect_fail guard_prepare_work
  assert_eq "$G_ERROR" '無法限制暫存目錄權限。'
  [ -d "$G_WORK" ]
}
state_directory_failure() {
  mkdir() { return 1; }
  expect_fail guard_lock
  assert_eq "$G_ERROR" '無法建立或限制狀態目錄權限。'
}
boot_id_failure() {
  guard_boot_id() { return 1; }
  expect_fail guard_lock
  assert_eq "$G_ERROR" '無法讀取本次開機識別碼。'
}
readonly_lock_failure() {
  G_READONLY=1
  expect_fail guard_lock
  assert_eq "$G_ERROR" '唯讀模式不能取得寫入操作鎖。'
}
stats_empty() {
  guard_stats_load
  assert_eq "$S_COUNT" 0
  assert_eq "$S_LAST" ''
  printf '2\n' > "$G_STATE/cancel-$G_BOOT-100"
  guard_stats_load
  assert_eq "$S_COUNT" 0
  [ ! -e "$G_STATE/interceptions.state" ]
}
stats_confirmed_cancel() {
  SNAPSHOT="$CASE_DIR/pending"
  date() { printf '%s\n' '2026-12-20 04:05:06 +0800'; }
  guard_cycle
  guard_stats_load 100
  assert_eq "$S_COUNT" 1
  assert_eq "$S_SEEN" 1
  assert_eq "$S_ID" 100
  [ -n "$S_LAST" ]
  assert_eq "$(LC_ALL=C grep '^description=' "$G_MODULE/module.prop")" \
    'description=🟢 監控中｜ART 330443060（原廠）｜🛡 本次開機攔截 1 批｜最近 12/20 04:05'
  saved="$S_LAST"
  guard_cycle
  guard_stats_load
  assert_eq "$S_COUNT" 1
  assert_eq "$S_LAST" "$saved"
}
stats_duplicate() {
  NOW='2026-11-06 10:34:59 +0800'
  date() { printf '%s\n' "$NOW"; }
  guard_stats_update 100 verified 1
  NOW='2026-11-06 10:40:00 +0800'
  guard_stats_update 100 verified 1
  guard_stats_load
  assert_eq "$S_COUNT" 1
  assert_eq "$S_LAST" '2026-11-06 10:34:59 +0800'
  guard_stats_update 101 verified 1
  guard_stats_load
  assert_eq "$S_COUNT" 2
  assert_eq "$S_ID" 101
  assert_eq "$S_LAST" "$NOW"
}
stats_new_boot() {
  guard_stats_update 100 verified 1
  guard_stats_load
  saved="$S_LAST"
  G_BOOT=boot-2
  guard_stats_load
  assert_eq "$S_COUNT" 0
  assert_eq "$S_LAST" ''
  assert_eq "$S_TOTAL" 1
  assert_eq "$S_ALL_LAST" "$saved"
  guard_stats_update 100 verified 1
  guard_stats_load
  assert_eq "$S_COUNT" 1
  assert_eq "$S_TOTAL" 2
}
stats_unconfirmed() {
  SNAPSHOT="$CASE_DIR/pending"
  CANCEL_BEHAVIOR=stuck
  expect_fail guard_cycle
  guard_stats_load
  assert_eq "$S_COUNT" 0
  assert_eq "$S_LAST" ''
}
stats_failed_command() {
  SNAPSHOT="$CASE_DIR/pending"
  guard_command() {
    assert_eq "$1" install-abandon || return 1
    touch "$CASE_DIR/cancelled"
    echo Failure
    return 1
  }
  expect_fail guard_cycle
  expect_fail grep -q '取消完成' "$G_STATE/guard.log"
  grep -q '|rejected$' "$G_STATE/interceptions.state"
  guard_stats_load
  assert_eq "$S_COUNT" 0
}
stats_changed_art() {
  SNAPSHOT="$ROOT/tests/fixtures/pending-art-samsung.dumpsys"
  expect_fail guard_cycle
  expect_fail grep -q '取消完成' "$G_STATE/guard.log"
  grep -q '|changed$' "$G_STATE/interceptions.state"
  guard_stats_load
  assert_eq "$S_COUNT" 0
}
stats_corrupt() {
  printf 'invalid\n' > "$G_STATE/interceptions.state"
  SNAPSHOT="$CASE_DIR/pending"
  guard_cycle
  grep -qx 'install-abandon 100' "$CASE_DIR/calls"
  expect_fail guard_stats_load
  assert_eq "$(cat "$G_STATE/interceptions.state")" invalid
  grep -q '攔截統計異常' "$G_MODULE/module.prop"
}
stats_atomic_failure() {
  guard_stats_update 100 verified 1
  cp "$G_STATE/interceptions.state" "$CASE_DIR/history-before"
  mv() { return 1; }
  expect_fail guard_stats_update 101 verified 1
  cmp "$CASE_DIR/history-before" "$G_STATE/interceptions.state"
  for file in "$G_STATE"/interceptions.*; do
    assert_eq "$file" "$G_STATE/interceptions.state"
  done
}
stats_readonly_report() {
  SNAPSHOT="$CASE_DIR/factory"
  guard_scan
  cp "$G_MODULE/module.prop" "$CASE_DIR/prop-before"
  G_READONLY=1
  guard_user_report > "$CASE_DIR/report"
  grep -q '目前使用出廠版本' "$CASE_DIR/report"
  grep -q '本次開機：0 批｜累計：0 批' "$CASE_DIR/report"
  expect_fail guard_stats_update 100 verified 1
  [ ! -e "$G_STATE/interceptions.state" ]
  [ ! -s "$CASE_DIR/calls" ]
  cmp "$G_MODULE/module.prop" "$CASE_DIR/prop-before"
}
old_sdk() {
  SDK=30
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
boot_not_complete() {
  BOOT_COMPLETED=0
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
state_corrupt() {
  echo 'invalid' > "$G_STATE/restore.state"
  expect_fail guard_cycle
  expect_fail action_fallback
  [ ! -s "$CASE_DIR/calls" ]
}
pending_during_reboot_wait() {
  guard_cycle
  SNAPSHOT="$CASE_DIR/pending"
  guard_cycle
  grep -qx 'install-abandon 100' "$CASE_DIR/calls"
  assert_eq "$(wc -l < "$CASE_DIR/calls" | tr -d ' ')" 2
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
}
same_version_setup() {
  sed 's/340000000/330443060/g' "$CASE_DIR/updated" > "$CASE_DIR/same-version"
  printf 'same version is not a content hash\n' > "$G_ACTIVE_ROOT/com.google.android.art@330443060.apex"
  SNAPSHOT="$CASE_DIR/same-version"
}
same_version_copy() {
  same_version_setup
  guard_scan
  assert_eq "$G_ART_STATE" same_version
  local hash
  hash=$(guard_hash "$G_ACTIVE_PATH")
  guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
  [ ! -e "$G_STATE/restore.state" ]
  assert_eq "$(guard_hash "$G_ACTIVE_PATH")" "$hash"
  grep -q 'ART 330443060（同版本副本）' "$G_MODULE/module.prop"
  expect_fail guard_target
  expect_fail action_fallback
  assert_eq "$CONFIRM_COUNT" 0
}
same_version_pending() {
  same_version_setup
  cp "$CASE_DIR/same-version" "$CASE_DIR/factory"
  sed -e "/Active APEX packages:/,/Inactive APEX packages:/s|$G_FACTORY_ROOTS/com.google.android.art.apex|$G_ACTIVE_ROOT/com.google.android.art@330443060.apex|" \
    -e '0,/IsFactory: true/s/IsFactory: true/IsFactory: false/' \
    "$CASE_DIR/pending" > "$CASE_DIR/same-version-pending"
  SNAPSHOT="$CASE_DIR/same-version-pending"
  guard_cycle
  assert_eq "$G_ART_STATE" same_version
  grep -q '^install-abandon 100$' "$CASE_DIR/calls"
  ! grep -q '^uninstall ' "$CASE_DIR/calls"
  guard_stats_load
  assert_eq "$S_COUNT" 1
}
same_version_not_restored() {
  guard_cycle
  same_version_setup
  G_BOOT=boot-2
  guard_scan
  expect_fail guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
  expect_fail action_fallback
  assert_eq "$CONFIRM_COUNT" 0
}
same_version_samsung() {
  SNAPSHOT="$ROOT/tests/fixtures/same-version-art-samsung.dumpsys"
  guard_scan
  assert_eq "$G_ART_STATE" same_version
  assert_eq "$G_ACTIVE_VERSION" 341411300
  assert_eq "$G_ACTIVE_PATH" /data/apex/active/com.android.art@341411300.apex
  guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
  guard_user_report > "$CASE_DIR/status"
  grep -q '版本與出廠相同' "$CASE_DIR/status"
}
samsung_compressed_setup() {
  local name="${1:-com.google.android.art_compressed.apex}"
  printf 'Samsung compressed factory\n' > "$G_FACTORY_ROOTS/$name"
  sed "s|com.google.android.art.apex|$name|g" "$CASE_DIR/updated" > "$CASE_DIR/samsung-compressed"
  SNAPSHOT="$CASE_DIR/samsung-compressed"
  guard_scan
}
samsung_compressed_factory() {
  samsung_compressed_setup
  guard_target
  guard_cycle
  grep -q '^uninstall --versionCode 340000000 com.google.android.art$' "$CASE_DIR/calls"
  [ -f "$G_FACTORY_PATH" ] && [ -f "$G_ACTIVE_PATH" ]
}
samsung_android_compressed_factory() {
  samsung_compressed_setup com.android.art_compressed.apex
  guard_target
}
samsung_compressed_bad_name() {
  samsung_compressed_setup com.google.android.art_compressed_other.apex
  expect_fail guard_target
  [ ! -s "$CASE_DIR/calls" ]
}
samsung_compressed_wrong_root() {
  samsung_compressed_setup
  cp "$G_FACTORY_PATH" "$CASE_DIR/com.google.android.art_compressed.apex"
  G_FACTORY_PATH="$CASE_DIR/com.google.android.art_compressed.apex"
  expect_fail guard_target
  [ ! -s "$CASE_DIR/calls" ]
}
compressed_factory() {
  mkdir "$G_DECOMPRESSED_ROOT"
  printf 'decompressed factory\n' > "$G_DECOMPRESSED_ROOT/com.google.android.art@330443060.decompressed.apex"
  printf 'compressed source\n' > "$G_FACTORY_ROOTS/com.google.android.art.capex"
  sed "s|$G_FACTORY_ROOTS/com.google.android.art.apex|$G_DECOMPRESSED_ROOT/com.google.android.art@330443060.decompressed.apex|g" \
    "$CASE_DIR/updated" > "$CASE_DIR/compressed"
  SNAPSHOT="$CASE_DIR/compressed"
  guard_scan
  guard_target
  guard_cycle
  [ -f "$G_FACTORY_PATH" ]
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
}
compressed_source_missing() {
  compressed_factory
  rm "$G_FACTORY_ROOTS/com.google.android.art.capex"
  expect_fail guard_target
}
missing_factory_file() {
  rm "$G_FACTORY_ROOTS/com.google.android.art.apex"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
noncanonical_target() {
  sed "s|$G_ACTIVE_ROOT/|$G_ACTIVE_ROOT/../active/|g" "$CASE_DIR/updated" > "$CASE_DIR/aliased"
  SNAPSHOT="$CASE_DIR/aliased"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
apex_error_text() {
  sed '/APEX session state:/a\  Failed to communicate with apexservice' "$CASE_DIR/updated" > "$CASE_DIR/error"
  SNAPSHOT="$CASE_DIR/error"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}
unsupported_session_layout() {
  sed 's/Session 100:/InstallSession id=100/' "$CASE_DIR/pending" > "$CASE_DIR/layout"
  SNAPSHOT="$CASE_DIR/layout"
  expect_fail guard_scan
}
compressed_restore_setup() {
  samsung_compressed_setup "${1:-com.google.android.art_compressed.apex}"
  guard_cycle
  COMPRESSED_SOURCE="$G_FACTORY_PATH"
  mkdir -p "$G_DECOMPRESSED_ROOT"
  cp "$G_FACTORY_ROOTS/com.google.android.art.apex" "$CASE_DIR/expected-payload"
  cp "$CASE_DIR/expected-payload" "$G_DECOMPRESSED_ROOT/com.android.art@330443060.decompressed.apex"
  sed "s|$G_FACTORY_ROOTS/com.google.android.art.apex|$G_DECOMPRESSED_ROOT/com.android.art@330443060.decompressed.apex|g" \
    "$CASE_DIR/factory" > "$CASE_DIR/restored-compressed"
  SNAPSHOT="$CASE_DIR/restored-compressed"
  G_BOOT=boot-2
  timeout() {
    assert_eq "$1" 30
    [ "$2" = unzip ] || return 1
    shift
    "$@"
  }
  unzip() {
    assert_eq "$1" -p
    assert_eq "$2" "$COMPRESSED_SOURCE"
    assert_eq "$3" original_apex
    cat "$CASE_DIR/expected-payload"
  }
  guard_scan
}
compressed_restore_success() {
  compressed_restore_setup
  guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" restored
  assert_eq "$(wc -l < "$CASE_DIR/calls" | tr -d ' ')" 1
  [ ! -e "$G_WORK/factory-payload.apex" ]
}
capex_restore_success() {
  compressed_restore_setup com.google.android.art.capex
  guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" restored
}
compressed_restore_mismatch() {
  compressed_restore_setup
  printf 'different factory contents\n' > "$G_FACTORY_PATH"
  expect_fail guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
  [ ! -e "$G_WORK/factory-payload.apex" ]
}
compressed_restore_missing() {
  compressed_restore_setup
  rm "$COMPRESSED_SOURCE"
  expect_fail guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
}
compressed_restore_bad_name() {
  compressed_restore_setup
  G_FACTORY_PATH="$G_DECOMPRESSED_ROOT/not-art.decompressed.apex"
  G_ACTIVE_PATH="$G_FACTORY_PATH"
  cp "$CASE_DIR/expected-payload" "$G_FACTORY_PATH"
  expect_fail guard_verify_restore
}
compressed_restore_noncanonical() {
  compressed_restore_setup
  readlink() {
    if [ "$2" = "$COMPRESSED_SOURCE" ]; then printf '%s\n' "$CASE_DIR/elsewhere"; else command readlink "$@"; fi
  }
  expect_fail guard_verify_restore
}
compressed_restore_read_error() {
  compressed_restore_setup
  unzip() { cat "$CASE_DIR/expected-payload"; return 1; }
  expect_fail guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
  [ ! -e "$G_WORK/factory-payload.apex" ]
}
compressed_restore_timeout() {
  compressed_restore_setup
  timeout() { cat "$CASE_DIR/expected-payload"; return 124; }
  expect_fail guard_verify_restore
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
  [ ! -e "$G_WORK/factory-payload.apex" ]
}
new_rom_during_restore() {
  guard_cycle
  G_BOOT=boot-2
  sed 's/330443060/350000000/g' "$CASE_DIR/factory" > "$CASE_DIR/new-rom"
  SNAPSHOT="$CASE_DIR/new-rom"
  expect_fail guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" pending_reboot
}
no_auto_raw_delete() {
  UNINSTALL_BEHAVIOR=fail
  expect_fail guard_cycle
  expect_fail guard_cycle
  [ -f "$G_ACTIVE_PATH" ]
  assert_eq "$CONFIRM_COUNT" 0
}
interrupted_request() {
  guard_cycle
  guard_save_restore requested
  G_BOOT=boot-2
  expect_fail guard_cycle
  guard_load_restore
  assert_eq "$R_STATUS" blocked
  expect_fail guard_fallback_eligible
}
input_setup() {
  guard_prepare_work
  getevent() { printf '%s\n' "$INPUT_EVENT"; }
  timeout() { shift; "$@"; }
  sleep() { command sleep 0.01; }
}
input_volume_up() {
  input_setup
  INPUT_EVENT='/dev/input/event0: EV_KEY KEY_VOLUMEUP UP'
  action_confirm_real 'test up'
  assert_eq "$ACTION_INPUT_PID" ''
}
input_volume_down() {
  input_setup
  INPUT_EVENT='/dev/input/event0: EV_KEY KEY_VOLUMEDOWN UP'
  expect_fail action_confirm_real 'test down'
}
input_press_only() {
  input_setup
  INPUT_EVENT='/dev/input/event0: EV_KEY KEY_VOLUMEUP DOWN'
  expect_fail action_confirm_real 'test press without release'
}
input_unavailable() {
  input_setup
  INPUT_EVENT=''
  expect_fail action_confirm_real 'test no input'
}

stats_migrate_v1() {
  printf 'v1|boot-1\n100|2026-12-13 00:41:06 +0800\n101|2026-12-13 05:01:00 +0800\n' > "$G_STATE/interceptions.state"
  cp "$G_STATE/interceptions.state" "$CASE_DIR/original"
  guard_stats_load 101
  assert_eq "$S_COUNT:$S_TOTAL:$S_SEEN" '2:2:1'
  guard_stats_update 101 verified 99
  cmp "$G_STATE/interceptions.state" "$CASE_DIR/original"
  G_BOOT=boot-2
  SNAPSHOT="$CASE_DIR/factory"
  guard_cycle
  grep -q '本次開機攔截 0 批｜最近 12/13 05:01' "$G_MODULE/module.prop"
  cmp "$G_STATE/interceptions.state" "$CASE_DIR/original"
  guard_stats_update 102 verified 20
  guard_stats_load
  assert_eq "$S_COUNT:$S_TOTAL" '1:3'
  guard_history_report > "$CASE_DIR/history"
  grep -q '交易 ID 101｜同批項目數：舊版未記錄' "$CASE_DIR/history"
  grep -q '交易 ID 102｜同批 20 項（含 ART）' "$CASE_DIR/history"
}
stats_history_limit() {
  local id
  for id in 100 101 102 103 104 105 106; do
    guard_stats_update "$id" verified 4
  done
  guard_stats_update 100 verified 5
  guard_stats_update 107 pending 3
  guard_stats_update 107 query 3
  guard_stats_load 100
  assert_eq "$S_COUNT:$S_TOTAL:$S_SEEN" '7:7:1'
  guard_history_report > "$CASE_DIR/history"
  assert_eq "$(grep -c '交易 ID' "$CASE_DIR/history")" 5
  assert_eq "$(grep -c '已驗證攔截' "$CASE_DIR/history")" 4
  assert_eq "$(grep -c '複查失敗' "$CASE_DIR/history")" 1
  assert_eq "$(sed -n 's/^  交易 ID \([0-9]*\).*/\1/p' "$CASE_DIR/history" | tr '\n' ' ')" '107 106 105 104 103 '
  G_BOOT=boot-2
  guard_stats_update 100 still_live 3
  guard_stats_load
  assert_eq "$S_COUNT:$S_TOTAL" '0:7'
  guard_stats_update 100 verified 3
  guard_stats_load
  assert_eq "$S_COUNT:$S_TOTAL" '1:8'
  guard_history_report > "$CASE_DIR/history"
  assert_eq "$(grep -c '交易 ID 100' "$CASE_DIR/history")" 1
}
stats_broken_history() {
  guard_stats_update 100 verified 3
  sed '$d' "$G_STATE/interceptions.state" > "$CASE_DIR/truncated"
  cp "$CASE_DIR/truncated" "$G_STATE/interceptions.state"
  expect_fail guard_stats_load
  expect_fail guard_stats_update 101 verified 2
  cmp "$CASE_DIR/truncated" "$G_STATE/interceptions.state"
  guard_history_report > "$CASE_DIR/history"
  grep -q '攔截統計無法讀取' "$CASE_DIR/history"
  expect_fail grep -q '累計：0' "$CASE_DIR/history"
  # A plausible-looking history row must agree with the success index.
  printf 'event|boot-1|100|2019-12-13 01:02:03 +0800|3|verified\n' >> "$G_STATE/interceptions.state"
  expect_fail guard_stats_load
}
stats_retry() {
  SNAPSHOT="$CASE_DIR/pending"
  CANCEL_BEHAVIOR=stuck
  expect_fail guard_cycle
  grep -q '攔截未確認' "$G_MODULE/module.prop"
  grep -q '|still_live$' "$G_STATE/interceptions.state"
  expect_fail grep -q '取消完成' "$G_STATE/guard.log"
  CANCEL_BEHAVIOR=complete
  guard_cycle
  guard_history_report > "$CASE_DIR/history"
  assert_eq "$(grep -c '交易 ID 100' "$CASE_DIR/history")" 1
  grep -q '本次開機：1 批｜累計：1 批' "$CASE_DIR/history"
  grep -q '已驗證攔截' "$CASE_DIR/history"
  grep -q '正在確認取消結果' "$G_STATE/guard.log"
}
stats_pending_reread_failure() {
  SNAPSHOT="$CASE_DIR/pending"
  guard_dump() {
    if [ -f "$CASE_DIR/cancelled" ]; then
      grep -q '正在確認取消結果' "$G_MODULE/module.prop" || return 4
      cp "$G_STATE/interceptions.state" "$CASE_DIR/in-flight"
      return 124
    fi
    cat "$SNAPSHOT"
  }
  expect_fail guard_cycle
  grep -q '|pending$' "$CASE_DIR/in-flight"
  grep -q '|query$' "$G_STATE/interceptions.state"
  guard_stats_load
  assert_eq "$S_COUNT:$S_TOTAL" '0:0'
  expect_fail grep -q '取消完成' "$G_STATE/guard.log"
}
stats_reclassified_live() {
  SNAPSHOT="$CASE_DIR/pending"
  sed 's/appPackageName=com.google.android.art/appPackageName=com.google.android.media/' "$SNAPSHOT" > "$CASE_DIR/factory"
  expect_fail guard_cycle
  assert_eq "$G_PENDING" ''
  assert_eq "$G_OTHER_READY" 1
  guard_stats_load
  assert_eq "$S_TOTAL" 0
  grep -q '|still_live$' "$G_STATE/interceptions.state"
}
stats_unclear_response() {
  SNAPSHOT="$CASE_DIR/pending"
  guard_command() { touch "$CASE_DIR/cancelled"; printf 'Success\nException\n'; }
  expect_fail guard_cycle
  guard_stats_load
  assert_eq "$S_TOTAL" 0
  grep -q '|rejected$' "$G_STATE/interceptions.state"
}

stats_applied_history() {
  SNAPSHOT="$CASE_DIR/pending"
  sed '/Historical install sessions:/a\  Session 100:\n    mFinalMessage=null mSess\n    ionApplied=true mSessionReady=false' "$ROOT/tests/fixtures/state1-factory-art.dumpsys" |
    sed "s|/system/apex|$G_FACTORY_ROOTS|g" > "$CASE_DIR/factory"
  expect_fail guard_cycle
  assert_eq "$G_VERIFY" applied
  guard_stats_load
  assert_eq "$S_TOTAL" 0
  grep -q '|applied$' "$G_STATE/interceptions.state"
}
stats_apex_staged() {
  SNAPSHOT="$CASE_DIR/pending"
  sed '/APEX session state:/a\  Session ID: 100\n    State: STAGED' "$ROOT/tests/fixtures/state1-factory-art.dumpsys" |
    sed "s|/system/apex|$G_FACTORY_ROOTS|g" > "$CASE_DIR/factory"
  expect_fail guard_cycle
  assert_eq "$G_VERIFY" live
  guard_stats_load
  assert_eq "$S_TOTAL" 0
}
stats_historical_abandon() {
  SNAPSHOT="$CASE_DIR/pending"
  sed '/Historical install sessions:/a\  Session 100:\n    mDestroyed=true mFinalStatus=-115 mFinalMessage=Session was abandoned\n    mSessionReady=true mSessionApplied=false' "$ROOT/tests/fixtures/state1-factory-art.dumpsys" |
    sed "s|/system/apex|$G_FACTORY_ROOTS|g" > "$CASE_DIR/factory"
  guard_cycle
  assert_eq "$G_VERIFY" gone
  guard_stats_load
  assert_eq "$S_TOTAL" 1
}
stats_only_child_live() {
  SNAPSHOT="$CASE_DIR/pending"
  sed -e '/^  Session 100:/,/^  Session 101:/{ /^  Session 101:/!d; }' \
    -e 's/mParentSessionId=100/mParentSessionId=-1/' \
    -e 's/appPackageName=com.google.android.art/appPackageName=com.google.android.media/' \
    -e '/Session ID: 100/,+1d' "$SNAPSHOT" > "$CASE_DIR/factory"
  expect_fail guard_cycle
  assert_eq "$G_VERIFY" live
  guard_stats_load
  assert_eq "$S_TOTAL" 0
}
status_last_check() {
  SNAPSHOT="$CASE_DIR/factory"
  NOW='2026-12-20 02:00:00 +0800'
  date() { printf '%s\n' "$NOW"; }
  guard_cycle
  [ ! -e "$G_STATE/last-scan.state" ]
  G_BACKGROUND=1
  guard_cycle
  grep -Fxq "boot-1|$NOW" "$G_STATE/last-scan.state"
  cp "$G_STATE/last-scan.state" "$CASE_DIR/previous"
  NOW='2026-12-20 02:05:00 +0800'
  QUERY_FAIL=1
  expect_fail guard_cycle
  QUERY_FAIL=0
  guard_scan 1
  G_READONLY=1
  guard_scan
  cmp "$G_STATE/last-scan.state" "$CASE_DIR/previous"
  guard_user_report > "$CASE_DIR/report"
  grep -q '最近成功檢查：2026-12-20 02:00:00 +0800（本次開機）' "$CASE_DIR/report"
  G_BOOT=boot-2
  guard_history_report > "$CASE_DIR/report"
  grep -q '本次開機尚無成功檢查' "$CASE_DIR/report"
  G_READONLY=0
  guard_scan
  grep -Fxq "boot-2|$NOW" "$G_STATE/last-scan.state"
}
status_scan_write_error() {
  G_BACKGROUND=1
  SNAPSHOT="$CASE_DIR/factory"
  guard_scan
  cp "$G_STATE/last-scan.state" "$CASE_DIR/previous"
  mv() { case "$*" in *last-scan.state*) return 1 ;; *) command mv "$@" ;; esac; }
  guard_scan
  cmp "$G_STATE/last-scan.state" "$CASE_DIR/previous"
  grep -q '無法保存最近成功的背景檢查時間' "$G_STATE/guard.log"
  [ -z "$(find "$G_STATE" -name 'scan.*' -type f)" ]
}
status_other_batches() {
  # Three non-ART parents, one containing two children, one not ready.
  local source="$ROOT/tests/fixtures/pending-non-art-train.dumpsys"
  sed '/Historical install sessions:/,$d' "$source" > "$CASE_DIR/other"
  sed -e '1d' -e '/Historical install sessions:/,$d' -e 's/20\([01]\)/30\1/g' \
      -e 's/mStagedSessionReady=true/mStagedSessionReady=false/' "$source" >> "$CASE_DIR/other"
  sed -e '1d' -e '/Historical install sessions:/,$d' -e 's/20\([01]\)/50\1/g' \
      -e 's/mChildSessionIds=\[501\]/mChildSessionIds=[501, 502]/' "$source" >> "$CASE_DIR/other"
  sed -e '1,/Session 200:/d' -e '/Historical install sessions:/,$d' -e '/Session 201:/,$!d' \
      -e 's/201/502/g' -e 's/200/500/g' "$source" >> "$CASE_DIR/other"
  sed '1d' "$CASE_DIR/factory" >> "$CASE_DIR/other"
  SNAPSHOT="$CASE_DIR/other"
  guard_cycle
  assert_eq "$G_OTHER:$G_OTHER_READY:$G_DRAFTS" '3:2:0'
  [ ! -s "$CASE_DIR/calls" ]
  grep -q '非 ART 待重啟 2 批' "$G_MODULE/module.prop"
  guard_user_report > "$CASE_DIR/report"
  grep -q '非 ART 更新：3 批（2 批待重啟）' "$CASE_DIR/report"
  SNAPSHOT="$CASE_DIR/factory"
  guard_cycle
  assert_eq "$G_OTHER:$G_OTHER_READY" '0:0'
  expect_fail grep -q '非 ART 待重啟' "$G_MODULE/module.prop"
}
status_dump_stdout_failure() {
  guard_dump() { guard_dump_real; }
  timeout() {
    case "$*" in
      *installs) sed '/APEX session state:/,$d' "$CASE_DIR/pending" ;;
      *com.google.android.art) sed -n '/APEX session state:/,$p' "$CASE_DIR/pending" ;;
      *com.android.art) printf '%s\n' "$FAILURE" ;;
    esac
  }
  G_BACKGROUND=1
  for FAILURE in "*** SERVICE 'package' DUMP TIMEOUT (25000ms) EXPIRED ***" "Permission Denial: mock"; do
    expect_fail guard_cycle
    assert_eq "$G_SCAN_ERROR" query
    grep -Fxq "$FAILURE" "$G_STATE/query-error.log"
    [ ! -s "$CASE_DIR/calls" ]
    [ ! -e "$G_STATE/last-scan.state" ]
  done
}
status_orphan_headings() {
  local failed
  for failed in true false; do
    orphan_fixture "$failed"
    sed 's/  Session 700:/  Orphaned Child Session 700:/' "$CASE_DIR/orphan" > "$CASE_DIR/aosp"
    SNAPSHOT="$CASE_DIR/aosp"
    if [ "$failed" = true ]; then guard_scan; else expect_fail guard_scan; fi
  done
  sed '/Active install sessions:/a\Orphaned install sessions:' "$CASE_DIR/pending" > "$CASE_DIR/malformed"
  SNAPSHOT="$CASE_DIR/malformed"
  expect_fail guard_cycle
  [ ! -s "$CASE_DIR/calls" ]
}

status_action_entry() {
  # Real entry points, synthetic PM and synthetic module root. In particular
  # Action must never refresh the service's last successful scan.
  service_ready_setup
  cp "$ROOT/action.sh" "$G_MODULE/action.sh"
  guard_cleanup
  G_STATE="$CASE_DIR/service-state"
  guard_boot_id() { echo boot-service; }
  guard_lock
  G_BACKGROUND=1
  date() { printf '%s\n' '2026-12-20 04:05:06 +0800'; }
  SNAPSHOT="$CASE_DIR/pending"
  guard_cycle
  G_BACKGROUND=0
  guard_stats_update 200 query 20
  guard_cleanup
  cp "$G_STATE/interceptions.state" "$CASE_DIR/previous"
  cp "$G_STATE/last-scan.state" "$CASE_DIR/last"
  TEST_REAL_LIB="$ROOT/lib/art-guard.sh" TEST_CASE="$CASE_DIR" bash "$G_MODULE/service.sh" --status > "$CASE_DIR/status"
  TEST_REAL_LIB="$ROOT/lib/art-guard.sh" TEST_CASE="$CASE_DIR" bash "$G_MODULE/action.sh" > "$CASE_DIR/action"
  grep -q '最近成功檢查：2026-12-20 04:05:06 +0800（本次開機）' "$CASE_DIR/status"
  grep -q '本次開機：1 批｜累計：1 批' "$CASE_DIR/status"
  grep -q '交易 ID 100｜同批 1 項（含 ART）' "$CASE_DIR/status"
  grep -q '交易 ID 200｜同批 20 項（含 ART）' "$CASE_DIR/status"
  grep -q '複查失敗，未確認' "$CASE_DIR/status"
  grep -q '無需手動救援' "$CASE_DIR/action"
  sed '/無需手動救援/d' "$CASE_DIR/action" > "$CASE_DIR/action-detail"
  cmp "$CASE_DIR/status" "$CASE_DIR/action-detail"
  cmp "$G_STATE/interceptions.state" "$CASE_DIR/previous"
  cmp "$G_STATE/last-scan.state" "$CASE_DIR/last"
  [ ! -e "$CASE_DIR/service-loop" ]
}

status_multiple_art_batches() {
  # One three-item ART batch and a second independent ART session.
  sed '/^  Active Session 200:/,/^  Active Session 100:/{ /^  Active Session 100:/!d; }' \
    "$ROOT/tests/fixtures/pending-art-wrapped-children.dumpsys" > "$CASE_DIR/batch"
  sed '/^  Active Session 100:/,/^Finalized install sessions:/{ /^Finalized install sessions:/!d; }' \
    "$CASE_DIR/batch" > "$CASE_DIR/blank"
  sed -n '/Session 101:/,/Historical install sessions:/{ /Historical install sessions:/!p; }' "$CASE_DIR/pending" |
    sed -e 's/Session 101:/Session 900:/' -e 's/mParentSessionId=100/mParentSessionId=-1/' > "$CASE_DIR/single"
  guard_dump() {
    if ! grep -qx 'install-abandon 100' "$CASE_DIR/calls"; then
      sed '/^Finalized install sessions:/,$d' "$CASE_DIR/batch"
    else
      printf 'Active install sessions:\n'
    fi
    if ! grep -qx 'install-abandon 900' "$CASE_DIR/calls"; then cat "$CASE_DIR/single"; fi
    sed -n '/^Finalized install sessions:/,$p' "$CASE_DIR/blank" | sed '/^  Session ID:/,+1d'
  }
  guard_cycle
  guard_stats_load
  assert_eq "$S_COUNT:$S_TOTAL" '2:2'
  guard_history_report > "$CASE_DIR/history"
  grep -q '交易 ID 100｜同批 3 項（含 ART）' "$CASE_DIR/history"
  grep -q '交易 ID 900｜同批 1 項（含 ART）' "$CASE_DIR/history"
  assert_eq "$(grep -c '已驗證攔截' "$CASE_DIR/history")" 2
}

run 'real Action and read-only status agree without touching service time' status_action_entry
run 'multi-item and standalone ART batches retain separate sizes' status_multiple_art_batches
run 'v1 successes migrate without fabricating item counts' stats_migrate_v1
run 'history is newest first, bounded, and deduplicated across retries' stats_history_limit
run 'truncated history cannot silently reset the counters' stats_broken_history
run 'failed retry and later success are one batch' stats_retry
run 'failed verification query leaves no successful entry' stats_pending_reread_failure
run 'a renamed live batch cannot count as cancelled' stats_reclassified_live
run 'mixed response text is not confirmed success' stats_unclear_response
run 'an applied history entry contradicts a successful command' stats_applied_history
run 'a matching staged APEX prevents confirmation' stats_apex_staged
run 'historical abandoned session can retain a stale ready flag' stats_historical_abandon
run 'a surviving child prevents false confirmation' stats_only_child_live
run 'only successful full background scans update freshness' status_last_check
run 'failed timestamp write preserves previous check' status_scan_write_error
run 'non-ART counts are grouped by parent and distinguish ready' status_other_batches
run 'package-scoped dumpsys stdout errors do not disappear' status_dump_stdout_failure
run 'orphan headers and live orphans are handled separately' status_orphan_headings

run 'modern fields and terminal parent' modern_fields
run 'missing boolean rejected' missing_flags
run 'orphan child rejected' missing_parent
run 'parent child list validated' missing_child_link
run 'unresolved package rejected' unresolved_package
run 'unnamed drafts are shown separately from recognized ART' draft_sessions
run 'standalone unnamed draft remains busy' draft_standalone
run 'drafts coexist with a recognized pending ART train' draft_with_pending
run 'only the known ART train is cancelled; drafts remain' draft_cancel_known_only
run 'unresolved drafts still block applied ART restore' draft_blocks_restore
run 'draft count resets on each snapshot' draft_count_resets
run 'missing draft package field blocks all mutations' draft_missing_package
run 'empty draft package field blocks all mutations' draft_empty_package
run 'committed unnamed child blocks all mutations' draft_committed
run 'ready unnamed child blocks all mutations' draft_ready
run 'committed unnamed parent train blocks all mutations' draft_parent_committed
run 'ready unnamed parent train blocks all mutations' draft_parent_ready
run 'draft parent must exist' draft_missing_parent
run 'draft child list still requires complete topology' draft_bad_link
run 'draft committed flag must be explicit' draft_unknown_committed
run 'draft ready flag must be explicit' draft_unknown_ready
run 'OPPO unnamed APK trains count as ready non-ART updates' apk_unnamed_sessions
run 'only the ART train is cancelled beside unnamed APK trains' apk_cancel_art_only
run 'unnamed committed APEX session still blocks all mutations' apk_apex_flag
run 'install flags truncated by wrapping are never trusted' apk_wrapped_flag
run 'unnamed session without install flags is rejected' apk_missing_flag
run 'unparseable install flags are rejected' apk_bad_flag
run 'empty package name is not an unnamed APK' apk_empty_package
run 'missing package field is not an unnamed APK' apk_missing_package
run 'query error never means empty' query_failure
run 'startup query grace ends on the third failure' startup_query_threshold
run 'successful scan ends grace permanently' startup_query_recovery
run 'startup parse errors remain immediate and end grace' startup_parse_immediate
run 'startup local errors are never masked as service readiness' startup_other_immediate
run 'non-service callers do not enable startup grace' startup_manual_error
run 'stderr query error is retained even with exit zero' query_stderr_recorded
run 'stdout timeout is a query error even on truncated output' query_stdout_recorded
run 'read-only query failure cannot overwrite diagnostics' query_readonly_no_record
run 'raw query diagnostics are bounded and retain exit code' query_log_bounded
run 'failed diagnostic replacement preserves prior record and fails closed' query_log_atomic_failure
run 'diagnostic destination directory is not overwritten' query_log_directory
run 'actual service loop retries at 30 seconds and recovers' startup_service_loop
run 'actual once entry point reports failure without waiting' startup_once_mode
run 'unchanged ready non-ART trains do not force full scans' service_ready_unchanged
run 'a changed ready set triggers one full scan' service_ready_changed
run 'ready IDs accept exit 1 output and reject error text' ready_ids_parsing
run 'truncated dump rejected' truncated_dump
run 'finalized Samsung ART trains are not pending' finalized_sessions
run 'finalized boundary preserves active train' finalized_with_pending
run 'child session heading supported' child_session_heading
run 'Samsung active headers select only the ART train' samsung_active_sessions
run 'Samsung child topology remains mandatory' samsung_broken_child
run 'wrapped child IDs select only the ART parent' wrapped_child_sessions
run 'wrapped child IDs support legacy state fields' wrapped_child_legacy
run 'missing child separator blocks mutations' wrapped_child_no_comma
run 'invalid child continuation blocks mutations' wrapped_child_bad_token
run 'unclosed child list blocks mutations' wrapped_child_unclosed
run 'wrapped child topology remains mandatory' wrapped_child_wrong_parent
run 'duplicate child ID blocks mutations' wrapped_child_duplicate
run 'truncated child list blocks mutations' wrapped_child_truncated
run 'child list cannot continue into the next session' wrapped_child_boundary
run 'finished orphaned sessions are tolerated' orphaned_failed_sessions
run 'live orphaned sessions block mutations' orphaned_live_sessions
run 'orphaned section after history is rejected' orphaned_after_history
run 'flattened APEX ROM is rejected before any query' flattened_apex_rejected
run 'installer and cancel reuse the fresh snapshot' cancel_snapshot_count
run 'stdout timeout blocks mutations' stdout_timeout
run 'dumpsys queries only installs and ART APEX sections' dump_timeout_arguments
run 'ART section query failure is a query failure' dump_query_failure
run 'two ART APEX names remain ambiguous' dump_both_art_names
run 'not-ready is not reboot-ready' ready_false
run 'cancel confirmed by reread' cancel_complete
run 'cancel retries bounded, no uninstall' cancel_unconfirmed
run 'pause applies to first operation' pause_gate
run 'module disable applies immediately' disable_gate
run 'staged conflicting module blocks' conflict_gate
run 'monitor-only does not mutate' monitor_gate
run 'auto restore can be disabled' restore_disabled
run 'uninstall is version-pinned and once only' uninstall_success
run 'new boot verifies factory' post_reboot_success
run 'new boot detects failed restore' post_reboot_failure
run 'definite uninstall failure enables Action only' uninstall_failed
run 'timeout does not enable raw fallback' uninstall_timeout
run 'permission failure does not enable raw fallback' permission_failure
run 'ambiguous response is not success' ambiguous_success
run 'apex activation in progress blocks restore' apex_unsettled
run 'unknown apexd state blocks restore' apex_unknown
run 'factory never removed' factory_never_removed
run 'corrupt backup blocks Action' no_backup_no_fallback
run 'first confirmation can cancel' fallback_cancelled
run 'second confirmation can cancel' fallback_second_cancelled
run 'manual fallback touches one sandbox file' fallback_success
run 'state rechecked after confirmation' fallback_changed
run 'pause rechecked after confirmation' fallback_paused
run 'lock cannot be stolen' lock_contended
run 'missing manager TMPDIR uses existing safe directory' missing_tmpdir_fallback
run 'temp creation failure has a reason' temp_creation_failure
run 'temp permission failure has a reason' temp_permission_failure
run 'state directory failure has a reason' state_directory_failure
run 'boot ID failure has a reason' boot_id_failure
run 'read-only lock failure has a reason' readonly_lock_failure
run 'old attempt counters are not successful cancellations' stats_empty
run 'only confirmed cancellation updates module description and time' stats_confirmed_cancel
run 'duplicate success does not increment or change time' stats_duplicate
run 'new boot resets session count but retains total and last success' stats_new_boot
run 'unconfirmed cancellation does not count' stats_unconfirmed
run 'failed command with vanished session does not count' stats_failed_command
run 'changed ART identity does not count as interception' stats_changed_art
run 'bad statistics cannot stop ART protection' stats_corrupt
run 'failed stats write preserves last good record' stats_atomic_failure
run 'human-readable status does not mutate anything' stats_readonly_report
run 'Android 11 rejected' old_sdk
run 'restore waits for completed boot' boot_not_complete
run 'corrupt journal blocks mutations' state_corrupt
run 'pending reboot still blocks subsequent updates' pending_during_reboot_wait
run 'same-version active copy is preserved without uninstall or fallback' same_version_copy
run 'same-version active copy still cancels later ART updates' same_version_pending
run 'version equality alone cannot verify a previous restore' same_version_not_restored
run 'real Samsung same-version layout is not called a newer ART' same_version_samsung
run 'Samsung compressed factory permits pinned system restore' samsung_compressed_factory
run 'Android-named compressed factory is supported' samsung_android_compressed_factory
run 'unrecognized compressed factory name remains blocked' samsung_compressed_bad_name
run 'compressed factory outside system roots remains blocked' samsung_compressed_wrong_root
run 'compressed factory is preserved' compressed_factory
run 'compressed factory needs preinstalled source' compressed_source_missing
run 'missing factory blocks uninstall' missing_factory_file
run 'noncanonical update target rejected' noncanonical_target
run 'apex service errors cannot mean settled' apex_error_text
run 'unsupported session layout rejected' unsupported_session_layout
run 'Samsung compressed-to-decompressed restore verifies payload hash' compressed_restore_success
run 'standard capex-to-decompressed restore verifies payload hash' capex_restore_success
run 'different factory payload cannot be called restored' compressed_restore_mismatch
run 'missing compressed source blocks restore verification' compressed_restore_missing
run 'unknown decompressed filename blocks restore verification' compressed_restore_bad_name
run 'noncanonical compressed source blocks restore verification' compressed_restore_noncanonical
run 'unzip failure cannot verify even matching partial output' compressed_restore_read_error
run 'unzip timeout cannot verify even matching partial output' compressed_restore_timeout
run 'ROM change is not claimed as verified restore' new_rom_during_restore
run 'background failure never raw-deletes ART' no_auto_raw_delete
run 'interrupted request is not a confirmed uninstall failure' interrupted_request
run 'real key parser accepts volume-up release' input_volume_up
run 'real key parser cancels on volume-down release' input_volume_down
run 'key press without release cannot confirm' input_press_only
run 'unavailable key input cancels' input_unavailable
[ "$TOTAL" -gt 0 ] || { printf 'No matching tests\n'; exit 1; }
printf '%s tests passed; no device commands were executed.\n' "$TOTAL"
