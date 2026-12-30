#!/system/bin/sh

# Shared by installer, service and Action. Sourcing this file has no side effects.
guard_init() {
  G_MODULE="$1"
  G_LIB="$G_MODULE/lib"
  G_STATE=/data/adb/DoNotARTUpdate
  G_MODULES=/data/adb/modules
  G_UPDATES=/data/adb/modules_update
  G_ACTIVE_ROOT=/data/apex/active
  G_DECOMPRESSED_ROOT=/data/apex/decompressed
  G_FACTORY_ROOTS='/system/apex /system_ext/apex /product/apex /vendor/apex /odm/apex'
  G_READONLY=0
  G_FIXTURE=''
  G_LOCK=''
  G_WORK=''
  G_ERROR=''
  G_BOOT=''
  G_STARTUP_WAIT=0
  G_STARTUP_FAILURES=0
  G_SCAN_ERROR=''
  G_QUERY_RC=0
  G_BACKGROUND=0
  G_STATS_WARNING=0
}

guard_error() { G_ERROR="$*"; return 1; }
guard_boot_id() { cat /proc/sys/kernel/random/boot_id; }
guard_property() { getprop "$1"; }
guard_command() { timeout 30 cmd package "$@"; }

guard_log() {
  local size
  printf '%s\n' "$*"
  [ "$G_READONLY" = 0 ] && [ -d "$G_STATE" ] || return 0
  size=$(stat -c %s "$G_STATE/guard.log" 2>/dev/null) || size=0
  case "$size" in ''|*[!0-9]*) size=0 ;; esac
  if [ "$size" -gt 262144 ]; then
    mv -f "$G_STATE/guard.log" "$G_STATE/guard.log.old" || return 1
  fi
  printf '[%s] %s\n' "$(date '+%F %T')" "$*" >> "$G_STATE/guard.log"
}

guard_description() {
  local tmp="$G_MODULE/module.prop.$$" message="$*"
  guard_log "$message"
  [ "$G_READONLY" = 0 ] && [ -f "$G_MODULE/module.prop" ] || return 0
  LC_ALL=C grep -Fxq "description=$message" "$G_MODULE/module.prop" && return 0
  LC_ALL=C grep -v '^description=' "$G_MODULE/module.prop" > "$tmp" || { rm -f "$tmp"; return 1; }
  printf 'description=%s\n' "$message" >> "$tmp" && mv -f "$tmp" "$G_MODULE/module.prop"
}

guard_stats_load() {
  local file="$G_STATE/interceptions.state" boot data
  S_BOOT='' S_COUNT=0 S_LAST='' S_ID='' S_SEEN=0 S_TOTAL=0 S_ALL_LAST='' S_ROWS=''
  [ ! -L "$file" ] || return 1
  [ -e "$file" ] || return 0
  [ -f "$file" ] && [ -r "$file" ] || return 1
  boot=${G_BOOT:-$(guard_boot_id 2>/dev/null)} || return 1
  case "$boot" in ''|*[!a-zA-Z0-9-]*) return 1 ;; esac
  data=$(awk -v boot="$boot" -v target="${1:-}" -v mode="${2:-summary}" -f "$G_LIB/parse-stats.awk" "$file") || return 1
  # The read-only status command has no lock: derive counters and rows from
  # the very same snapshot even when a concurrent cancellation finishes.
  {
    IFS='|' read -r S_BOOT S_COUNT S_LAST S_ID S_SEEN S_TOTAL S_ALL_LAST || return 1
    if [ "${2:-}" = detail ]; then S_ROWS=$(cat); fi
  } <<EOF
$data
EOF
}

# No writes on boot or on a status read. Convert v1 on the first new event.
# Update the counters, per-boot deduplication keys and history as one file.
guard_stats_update() {
  local id="$1" result="$2" items="$3" file="$G_STATE/interceptions.state" stamp tmp rc=0
  local source="$file" new_file=0
  [ "$G_READONLY" = 0 ] && [ -n "$G_BOOT" ] && [ -n "$G_LOCK" ] && [ -d "$G_LOCK" ] || return 1
  case "$id" in ''|*[!0-9]*) return 1 ;; esac
  [ ! -L "$file" ] || return 1
  if [ ! -e "$file" ]; then source=/dev/null; new_file=1; else [ -f "$file" ] || return 1; fi
  stamp=$(date '+%Y-%m-%d %H:%M:%S %z') || return 1
  tmp=$(mktemp "$G_STATE/interceptions.XXXXXXXX") || return 1
  chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
  awk -v mode=update -v new_file="$new_file" -v boot="$G_BOOT" -v target="$id" \
    -v result="$result" -v items="$items" -v stamp="$stamp" \
    -f "$G_LIB/parse-stats.awk" "$source" > "$tmp" || rc=$?
  # Already confirmed in this boot, including IDs outside the five visible rows.
  if [ "$rc" = 3 ]; then rm -f "$tmp"; return 0; fi
  if [ "$rc" = 0 ] &&
     awk -v boot="$G_BOOT" -f "$G_LIB/parse-stats.awk" "$tmp" >/dev/null &&
     mv -f "$tmp" "$file"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

guard_monitor_description() {
  local message="🟢 監控中｜ART $G_ACTIVE_VERSION（$1）" recent
  if [ "$G_STATS_WARNING" = 0 ] && guard_stats_load; then
    message="$message｜🛡 本次開機攔截 $S_COUNT 批"
    if [ -n "$S_ALL_LAST" ]; then
      recent=${S_ALL_LAST#????-}
      recent=$(printf '%.2s/%.8s' "$recent" "${recent#??-}")
      message="$message｜最近 $recent"
    fi
  else
    message="$message｜⚠️ 攔截統計異常，請查看 Action"
  fi
  [ "$G_DRAFTS" = 0 ] || message="$message｜待辨識 $G_DRAFTS 項"
  [ "$G_OTHER_READY" = 0 ] || message="$message｜非 ART 待重啟 $G_OTHER_READY 批"
  guard_description "$message"
}

# Only the long-running service updates this heartbeat, never Action, --once,
# the installer or read-only checks. A successful ready-ID poll is not a scan.
guard_mark_scan() {
  local file="$G_STATE/last-scan.state" stamp tmp
  [ "$G_BACKGROUND" = 1 ] && [ "$G_READONLY" = 0 ] && [ -n "$G_BOOT" ] &&
    [ -n "$G_LOCK" ] && [ -d "$G_LOCK" ] || return 0
  [ ! -L "$file" ] && [ ! -d "$file" ] || return 1
  stamp=$(date '+%Y-%m-%d %H:%M:%S %z') || return 1
  tmp=$(mktemp "$G_STATE/scan.XXXXXXXX") || return 1
  if chmod 600 "$tmp" && printf '%s|%s\n' "$G_BOOT" "$stamp" > "$tmp" &&
     mv -f "$tmp" "$file"; then return 0; fi
  rm -f "$tmp"
  return 1
}

guard_history_report() {
  local file="$G_STATE/last-scan.state" boot previous stamp extra id items result label
  boot=${G_BOOT:-$(guard_boot_id 2>/dev/null)} || boot=''
  printf '\n【背景監控】\n'
  if [ -L "$file" ] || { [ -e "$file" ] && [ ! -f "$file" ]; }; then
    printf '最近成功檢查：紀錄無法讀取\n'
  elif [ ! -e "$file" ]; then
    printf '最近成功檢查：尚無背景紀錄\n'
  elif IFS='|' read -r previous stamp extra < "$file" &&
       [ -n "$previous" ] && [ -z "$extra" ] &&
       printf '%s\n' "$stamp" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} [+-][0-9]{4}$'; then
    label='本次開機'
    [ "$previous" = "$boot" ] || label='上次紀錄，本次開機尚無成功檢查'
    printf '最近成功檢查：%s（%s）\n' "$stamp" "$label"
  else
    printf '最近成功檢查：紀錄無法讀取\n'
  fi
  printf '\n【ART 攔截】\n'
  if ! guard_stats_load '' detail; then
    printf '攔截統計無法讀取，請檢查 interceptions.state 與 guard.log。\n'
    return 0
  fi
  printf '本次開機：%s 批｜累計：%s 批\n' "$S_COUNT" "$S_TOTAL"
  printf '最近成功攔截：%s\n' "${S_ALL_LAST:-尚無}"
  printf '\n【最近 5 批取消紀錄・新到舊】\n'
  if [ -z "$S_ROWS" ]; then printf '尚無紀錄\n'; return 0; fi
  while IFS='|' read -r previous id stamp items result; do
    case "$result" in
      verified) label='✅ 已驗證攔截' ;;
      pending) label='⏳ 尚未確認' ;;
      query) label='⚠️ 複查失敗，未確認' ;;
      changed) label='⚠️ ART 已變更，未確認' ;;
      applied) label='⚠️ 系統已標記套用，未攔截' ;;
      rejected) label='⚠️ 指令未成功，未確認' ;;
      still_live) label='⚠️ 交易仍待處理' ;;
    esac
    if [ "$items" = '?' ]; then items='同批項目數：舊版未記錄'; else items="同批 $items 項（含 ART）"; fi
    printf '%s｜%s\n  交易 ID %s｜%s\n' "$stamp" "$label" "$id" "$items"
  done <<EOF
$S_ROWS
EOF
}

guard_user_report() {
  local mode='自動攔截' count=0 id
  if guard_paused; then mode='已暫停'
  elif (guard_conflicts); then mode='模組衝突，已停止處理'
  elif guard_monitor_only; then mode='僅觀察'
  elif [ -f "$G_MODULE/disable_auto_restore" ]; then mode='自動攔截，已關閉還原'
  fi
  printf '【ART 狀態】模式：%s\n' "$mode"
  case "$G_ART_STATE" in
    factory) printf 'ART 狀態：目前使用出廠版本。\n' ;;
    same_version) printf 'ART 狀態：版本與出廠相同，保留資料分區副本。\n' ;;
    updated) printf 'ART 狀態：目前已套用 ART 更新。\n' ;;
    *) printf 'ART 狀態：無法確認，請查看錯誤紀錄。\n' ;;
  esac
  printf '目前版本：%s｜出廠版本：%s\n' "$G_ACTIVE_VERSION" "$G_FACTORY_VERSION"
  printf '\n【待處理更新】\n'
  for id in $G_PENDING; do count=$((count + 1)); done
  printf '已辨識的 ART 更新：%s 批\n' "$count"
  [ -z "$G_PENDING" ] || printf '待套用的 ART 更新：%s（交易 ID）\n' "$G_PENDING"
  printf '非 ART 更新：%s 批（%s 批待重啟）\n' "$G_OTHER" "$G_OTHER_READY"
  [ "$G_DRAFTS" = 0 ] || printf '待辨識：%s 項，尚未提交，無法判定是否含 ART。\n' "$G_DRAFTS"
  guard_history_report
}

guard_conflicts() {
  local base id dir
  for base in "$G_MODULES" "$G_UPDATES"; do
    for id in ART_Uninstall ART_fix; do
      dir="$base/$id"
      if [ -d "$dir" ] && [ ! -f "$dir/remove" ] && [ ! -f "$dir/disable" ]; then
        guard_error "衝突模組 $id；停止處理。"
        return 0
      fi
    done
  done
  return 1
}

guard_paused() {
  local base
  for base in "$G_MODULE" "$G_MODULES/DoNotARTUpdate"; do
    if [ -f "$base/disable" ] || [ -f "$base/remove" ] || [ -f "$base/disable_session_guard" ]; then
      return 0
    fi
  done
  return 1
}

guard_monitor_only() { [ -f "$G_MODULE/monitor_only" ]; }

guard_platform() {
  local sdk
  sdk=$(guard_property ro.build.version.sdk)
  case "$sdk" in ''|*[!0-9]*) guard_error '無法確認 Android API。'; return 1 ;; esac
  [ "$sdk" -ge 31 ] || { guard_error 'Android 11 以下不支援。'; return 1; }
  # apexd treats an unset value as false. Flattened APEX ROMs cannot receive
  # Mainline ART updates at all; ART changes only with a full system OTA.
  [ "$(guard_property ro.apex.updatable)" = true ] || {
    guard_error '此 ROM 的 APEX 不可線上更新（ro.apex.updatable 不是 true，flattened APEX），ART 只會隨系統 OTA 更新；本模組在此裝置無法運作，也不需要安裝。'
    return 1
  }
}

guard_allowed() {
  [ "$G_READONLY" = 0 ] || { guard_error '唯讀模式禁止寫入。'; return 1; }
  [ -n "$G_LOCK" ] && [ -d "$G_LOCK" ] || { guard_error '尚未取得操作鎖。'; return 1; }
  guard_platform || return 1
  guard_paused && { guard_error '模組已停用或暫停。'; return 1; }
  guard_conflicts && return 1
  guard_monitor_only && { guard_error '目前為 monitor-only。'; return 1; }
  return 0
}

guard_prepare_work() {
  local base="${TMPDIR:-/data/local/tmp}"
  [ -n "$G_WORK" ] && [ -d "$G_WORK" ] && return 0
  # Magisk's app shell can inherit /dev/tmp after that directory was removed.
  if [ ! -d "$base" ] || [ ! -w "$base" ]; then base=/data/local/tmp; fi
  G_WORK=$(mktemp -d "$base/art-guard.XXXXXXXX") || {
    guard_error "無法在 $base 建立查詢暫存目錄。"; return 1
  }
  chmod 700 "$G_WORK" || { guard_error '無法限制暫存目錄權限。'; return 1; }
}

guard_lock() {
  [ "$G_READONLY" = 0 ] || { guard_error '唯讀模式不能取得寫入操作鎖。'; return 1; }
  [ "$(id -u)" = 0 ] || { guard_error '需要 root。'; return 1; }
  [ ! -L "$G_STATE" ] || { guard_error '狀態目錄不可為符號連結。'; return 1; }
  mkdir -p "$G_STATE" && chmod 700 "$G_STATE" || {
    guard_error '無法建立或限制狀態目錄權限。'; return 1
  }
  G_BOOT=$(guard_boot_id) || { guard_error '無法讀取本次開機識別碼。'; return 1; }
  case "$G_BOOT" in ''|*[!a-zA-Z0-9-]*) guard_error '無效 boot ID。'; return 1 ;; esac
  # Boot-scoped mkdir is portable to root managers without flock. Never steal
  # a same-boot lock: an interrupted mutation requires inspection or a reboot.
  local lock="$G_STATE/lock-$G_BOOT"
  if ! mkdir "$lock" 2>/dev/null; then
    guard_error '其他操作持有鎖，或上次操作中斷；本輪不寫入。'
    return 1
  fi
  G_LOCK="$lock"
  printf '%s\n' "$$" > "$G_LOCK/pid" || { guard_error '無法寫入操作鎖持有者。'; return 1; }
  guard_prepare_work
}

guard_cleanup() {
  if [ -n "$G_WORK" ] && [ -d "$G_WORK" ]; then
    # Only exact files created by this process, never a recursive deletion.
    rm -f "$G_WORK/dump" "$G_WORK/error" "$G_WORK/art-dump" "$G_WORK/records" "$G_WORK/events" "$G_WORK/key" "$G_WORK/factory-payload.apex" "$G_WORK/factory-error"
    rmdir "$G_WORK" 2>/dev/null
    G_WORK=''
  fi
  if [ -n "$G_LOCK" ]; then
    rm -f "$G_LOCK/pid"
    rmdir "$G_LOCK" 2>/dev/null
    G_LOCK=''
  fi
  return 0
}

G_DUMP_COMMAND='timeout 30 dumpsys -t 25 package installs; timeout 30 dumpsys -t 25 package <ART APEX>'
G_DUMP_ERRORS="^[[:space:]]*(\*\*\* SERVICE .* DUMP TIMEOUT|Permission Denial:|Can.t find service:|java.lang.SecurityException:|Exception occurred while dumping)"

# Only the install-session and ART APEX sections are parsed. A full package
# dump is ~90k lines on current ROMs, so query those two sections directly.
guard_dump() {
  local pkg rc
  if [ "$G_READONLY" = 1 ] && [ -n "$G_FIXTURE" ]; then
    cat "$G_FIXTURE"
    return
  fi
  timeout 30 dumpsys -t 25 package installs || return
  for pkg in com.google.android.art com.android.art; do
    rc=0
    timeout 30 dumpsys -t 25 package "$pkg" > "$G_WORK/art-dump" || rc=$?
    # dumpsys can print a service timeout on stdout and exit 0. Do not
    # discard that evidence just because the package header is missing.
    if grep -E "$G_DUMP_ERRORS" "$G_WORK/art-dump"; then
      rm -f "$G_WORK/art-dump"
      return "$rc"
    fi
    if [ "$rc" != 0 ]; then rm -f "$G_WORK/art-dump"; return "$rc"; fi
    # A package-scoped dump lists APEX entries only for that module. Emit
    # every name that exists so two ART modules still fail as ambiguous.
    if awk -v pkg="$pkg" 'NF == 1 && $1 == pkg {found=1} END {exit !found}' "$G_WORK/art-dump"; then
      cat "$G_WORK/art-dump" || return 1
    fi
  done
  rm -f "$G_WORK/art-dump"
}

guard_record_query_error() {
  local tmp
  # Read-only checks must not change persistent diagnostics either.
  [ "$G_READONLY" = 0 ] && [ -n "$G_LOCK" ] && [ -d "$G_LOCK" ] || return 0
  [ ! -L "$G_STATE/query-error.log" ] && [ ! -d "$G_STATE/query-error.log" ] || return 1
  tmp=$(mktemp "$G_STATE/query-error.XXXXXXXX") || return 1
  if ! {
    printf 'time=%s\nboot=%s\nexit_code=%s\n' "$(date '+%F %T %z')" "$G_BOOT" "$G_QUERY_RC"
    printf 'command=%s\n[stderr, first 16 KiB]\n' "$G_DUMP_COMMAND"
    head -c 16384 "$G_WORK/error"
    printf '\n[stdout query errors, first 16 KiB]\n'
    grep -E "$G_DUMP_ERRORS" "$G_WORK/dump" | head -c 16384
    printf '\n'
  } > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if ! chmod 600 "$tmp" || ! mv -f "$tmp" "$G_STATE/query-error.log"; then
    rm -f "$tmp"
    return 1
  fi
}

guard_query_error() {
  G_SCAN_ERROR=query
  guard_error "$1"
  guard_record_query_error || guard_log '[紀錄警告] 無法保存 PackageManager 原始查詢錯誤。'
  return 1
}

guard_scan_failure_description() {
  if [ "$G_STARTUP_WAIT" = 1 ] && [ "$G_SCAN_ERROR" = query ]; then
    G_STARTUP_FAILURES=$((G_STARTUP_FAILURES + 1))
    if [ "$G_STARTUP_FAILURES" -lt 3 ]; then
      guard_description "⏳ 等待系統服務｜30 秒後重試（$G_STARTUP_FAILURES/3）"
      return 0
    fi
  fi
  # A successful scan, a real parse error, or three query failures ends grace.
  G_STARTUP_WAIT=0
  guard_description "⚠️ 無法確認 ART 狀態｜$G_ERROR"
}

guard_scan() {
  local kind one two three four five six
  G_ERROR=''
  G_SCAN_ERROR=other
  G_QUERY_RC=0
  G_PENDING=''
  G_BUSY=''
  G_DRAFTS=0
  G_OTHER=0 G_OTHER_READY=0
  G_VERIFY=''
  G_APEX_SAFE=false
  G_ART_STATE=unknown
  G_PACKAGE='' G_ACTIVE_VERSION='' G_FACTORY_VERSION='' G_ACTIVE_PATH='' G_FACTORY_PATH=''
  guard_prepare_work || return 1
  guard_dump > "$G_WORK/dump" 2> "$G_WORK/error" || G_QUERY_RC=$?
  if [ "$G_QUERY_RC" != 0 ]; then
    guard_query_error 'PackageManager 查詢失敗或逾時，不能當成沒有更新。'
    return 1
  fi
  if grep -qiE 'DUMP TIMEOUT|Permission Denial|Can.t find service|Exception' "$G_WORK/error" ||
     grep -qE "$G_DUMP_ERRORS" "$G_WORK/dump"; then
    guard_query_error 'PackageManager 回報查詢錯誤。'
    return 1
  fi
  G_SCAN_ERROR=parse
  if ! awk -v only_sessions="${1:-0}" -v batch="${2:-}" -f "$G_LIB/parse-state.awk" "$G_WORK/dump" > "$G_WORK/records"; then
    G_ERROR="解析失敗：$(cat "$G_WORK/records")"
    return 1
  fi
  while IFS='|' read -r kind one two three four five six; do
    case "$kind" in
      ART)
        G_PACKAGE="$one" G_ACTIVE_VERSION="$two" G_FACTORY_VERSION="$three"
        G_ACTIVE_PATH="$five" G_FACTORY_PATH="$six"
        case "$four" in
          true) G_ART_STATE=factory ;;
          false)
            G_ART_STATE=updated
            # RollbackManager can reinstall the original version under active.
            # Version equality is not proof of factory provenance or file equality.
            [ "$two" != "$three" ] || G_ART_STATE=same_version
            ;;
        esac
        ;;
      BUSY) G_BUSY="$one" ;;
      DRAFTS) G_DRAFTS="$one" ;;
      OTHER) G_OTHER="$one" G_OTHER_READY="$two" ;;
      VERIFY) G_VERIFY="$one" ;;
      APEXSAFE) G_APEX_SAFE="$one" ;;
      PENDING) G_PENDING="$G_PENDING $one" ;;
    esac
  done < "$G_WORK/records"
  [ -n "$G_BUSY" ] || { guard_error '缺少交易狀態。'; return 1; }
  if [ -n "${2:-}" ]; then
    case "$G_VERIFY" in
      gone|live|applied) ;;
      *) guard_error '缺少原交易的複查結果。'; return 1 ;;
    esac
  fi
  G_SCAN_ERROR=''
  G_STARTUP_WAIT=0
  G_STARTUP_FAILURES=0
  if [ "${1:-0}" = 0 ]; then
    guard_mark_scan || guard_log '[紀錄警告] 無法保存最近成功的背景檢查時間。'
  fi
}

guard_report() {
  local kind id ready committed
  if [ "$G_ART_STATE" = updated ]; then
    guard_log "[狀態3] Active=$G_ACTIVE_VERSION Factory=$G_FACTORY_VERSION Path=$G_ACTIVE_PATH"
  elif [ "$G_ART_STATE" = same_version ]; then
    guard_log "[同版本副本] Active=$G_ACTIVE_VERSION Factory=$G_FACTORY_VERSION Path=$G_ACTIVE_PATH；不自動解除。"
  elif [ "$G_ART_STATE" = factory ] && [ -z "$G_PENDING" ]; then
    guard_log "[狀態1] ART 未更新。Active=$G_ACTIVE_VERSION Factory=$G_FACTORY_VERSION"
  fi
  while IFS='|' read -r kind id ready committed; do
    [ "$kind" = PENDING ] || continue
    if [ "$ready" = true ]; then
      guard_log "[狀態2] parent=$id ready=true，等待重開機套用。"
    else
      guard_log "[狀態2] parent=$id ready=false，交易尚未就緒。"
    fi
  done < "$G_WORK/records"
  [ "${G_DRAFTS:-0}" = 0 ] || guard_log "[準備中] $G_DRAFTS 筆未提交且未就緒的交易待辨識；保留追蹤，暫緩 ART 解除。"
}

guard_record_attempt() {
  if ! guard_stats_update "$1" "$2" "$3"; then
    G_STATS_WARNING=1
    guard_log "[紀錄警告] 無法儲存交易 $1 的驗證結果（$2），請查看 guard.log。"
  fi
}

guard_cancel_pending() {
  local ids="$G_PENDING" id attempts file result rc i identity fresh=1 info items batch
  for id in $ids; do
    # The caller has just scanned; later batches require a fresh snapshot.
    if [ "$fresh" = 1 ]; then fresh=0; else guard_scan || return 1; fi
    case " $G_PENDING " in *" $id "*) ;; *) continue ;; esac
    info=$(awk -F '|' -v id="$id" '$1 == "PENDING" && $2 == id { print $5 "|" $6 }' "$G_WORK/records") || return 1
    items=${info%%|*}
    batch=${info#*|}
    case "$items" in ''|0|*[!0-9]*) guard_error '無法確認 ART 交易項目數。'; return 1 ;; esac
    batch="$id${batch:+,$batch}"
    identity="$G_ART_STATE|$(guard_identity)"
    file="$G_STATE/cancel-$G_BOOT-$id"
    attempts=0
    [ ! -f "$file" ] || read -r attempts < "$file"
    case "$attempts" in ''|*[!0-9]*) guard_error '取消計數損壞。'; return 1 ;; esac
    [ "$attempts" -lt 3 ] || { guard_error "交易 $id 已嘗試 3 次，停止重試，請查看 Action。"; return 1; }
    guard_allowed || return 1
    printf '%s\n' "$((attempts + 1))" > "$file" || { guard_error '無法保存取消次數。'; return 1; }
    guard_description "🟡 正在取消 ART 更新｜交易 $id，同批 $items 項"
    rc=0
    result=$(guard_command install-abandon "$id" 2>&1) || rc=$?
    guard_log "[取消回應] parent=$id rc=$rc $result"
    guard_record_attempt "$id" pending "$items"
    guard_description '⏳ 正在確認取消結果｜請暫勿重開機'
    i=0
    while [ "$i" -lt 3 ]; do
      sleep 2
      if ! guard_scan 0 "$batch"; then
        guard_record_attempt "$id" query "$items"
        return 1
      fi
      case "$G_VERIFY" in
        gone) break ;;
        applied)
          guard_record_attempt "$id" applied "$items"
          guard_error "交易 $id 已有套用紀錄，不列入攔截。"
          return 1 ;;
      esac
      i=$((i + 1))
    done
    if [ "$i" = 3 ]; then
      guard_record_attempt "$id" still_live "$items"
      guard_error "交易 $id 尚未確認離開待處理清單。"
      return 1
    fi
    if [ "$rc" != 0 ] || [ "$result" != Success ]; then
      guard_record_attempt "$id" rejected "$items"
      guard_error "交易 $id 已離開清單，但取消指令未明確成功。"
      return 1
    fi
    if [ "$G_ART_STATE|$(guard_identity)" != "$identity" ]; then
      guard_record_attempt "$id" changed "$items"
      guard_error "交易 $id 複查時 ART 已變更，無法確認攔截。"
      return 1
    fi
    guard_record_attempt "$id" verified "$items"
    guard_log "[取消完成] parent=$id，已驗證攔截，同批 $items 項（含 ART）。"
  done
}

# Prints the ready parent IDs as one normalized line. AOSP's
# `list staged-sessions` exits 1 even after printing a complete list, so the
# output, not the exit code, decides whether the query worked.
guard_ready_ids() {
  local out rc=0
  out=$(guard_command list staged-sessions --only-ready --only-sessionid --only-parent 2>&1) || rc=$?
  [ "$rc" = 0 ] || [ "$rc" = 1 ] || return 1
  if printf '%s\n' "$out" | grep -q '[^0-9[:space:]]'; then return 1; fi
  [ -n "$out" ] || return 0
  printf '%s\n' $out | sort -n | tr '\n' ' '
}

guard_hash() {
  local result
  result=$(sha256sum "$1") || return 1
  printf '%s\n' "${result%% *}"
}

guard_target() {
  local root allowed=0 resolved base capex='' capex_count=0
  [ "$G_ART_STATE" = updated ] || { guard_error '目前不是已套用的 ART 更新版。'; return 1; }
  [ "$G_BUSY" = 0 ] && [ "$G_APEX_SAFE" = true ] || {
    guard_error '仍有 staged/APEX 交易，或無法確認 apexd 已穩定。'; return 1;
  }
  [ "$(guard_property sys.boot_completed)" = 1 ] || { guard_error '尚未完成開機，不解除更新。'; return 1; }
  [ "$(guard_property ro.apex.updatable)" = true ] || { guard_error '裝置不支援可更新 APEX。'; return 1; }
  [ -f "$G_ACTIVE_PATH" ] && [ ! -L "$G_ACTIVE_PATH" ] || { guard_error '更新檔不存在或為符號連結。'; return 1; }
  resolved=$(readlink -f "$G_ACTIVE_PATH") || return 1
  [ "$resolved" = "$G_ACTIVE_PATH" ] && [ "${resolved%/*}" = "$G_ACTIVE_ROOT" ] || {
    guard_error '更新檔不在預期的 active 目錄。'; return 1;
  }
  base=${resolved##*/}
  case "$base" in
    "com.android.art@$G_ACTIVE_VERSION.apex"|"com.google.android.art@$G_ACTIVE_VERSION.apex") ;;
    *) guard_error 'ART 更新檔名與版本不一致。'; return 1 ;;
  esac
  [ -f "$G_FACTORY_PATH" ] && [ ! -L "$G_FACTORY_PATH" ] && [ -r "$G_FACTORY_PATH" ] || {
    guard_error '缺少可讀取的內建 ART。'; return 1;
  }
  resolved=$(readlink -f "$G_FACTORY_PATH") || return 1
  [ "$resolved" = "$G_FACTORY_PATH" ] || { guard_error '內建 ART 路徑有歧義。'; return 1; }
  for root in $G_FACTORY_ROOTS; do
    [ "${resolved%/*}" != "$root" ] || allowed=1
  done
  if [ "${resolved%/*}" = "$G_DECOMPRESSED_ROOT" ]; then
    case "${resolved##*/}" in
      "com.android.art@$G_FACTORY_VERSION.decompressed.apex") base=com.android.art ;;
      "com.google.android.art@$G_FACTORY_VERSION.decompressed.apex") base=com.google.android.art ;;
      *) guard_error '內建解壓 ART 檔名與版本不符。'; return 1 ;;
    esac
    # A decompressed factory image is read-only input, never a removal target.
    # Also require its preinstalled compressed source on a system partition.
    for root in $G_FACTORY_ROOTS; do
      capex="$root/$base.capex"
      if [ -f "$capex" ] && [ -r "$capex" ] && [ ! -L "$capex" ] && [ "$(readlink -f "$capex")" = "$capex" ]; then
        capex_count=$((capex_count + 1))
      fi
    done
    [ "$capex_count" = 1 ] || { guard_error '無法唯一確認內建 compressed ART 來源。'; return 1; }
    return 0
  fi
  [ "$allowed" = 1 ] || { guard_error '內建 ART 不在支援的系統 APEX 目錄。'; return 1; }
  case "${resolved##*/}" in
    com.android.art.apex|com.android.art.capex|com.google.android.art.apex|com.google.android.art.capex|com.android.art_compressed.apex|com.google.android.art_compressed.apex) ;;
    *) guard_error '無法確認內建 ART 檔名。'; return 1 ;;
  esac
  [ "$G_ACTIVE_PATH" != "$G_FACTORY_PATH" ] || return 1
}

guard_identity() {
  printf '%s|%s|%s|%s|%s\n' "$G_PACKAGE" "$G_ACTIVE_VERSION" "$G_ACTIVE_PATH" "$G_FACTORY_VERSION" "$G_FACTORY_PATH"
}

guard_load_restore() {
  R_STATUS='' R_BOOT='' R_ID='' R_BACKUP='' R_HASH=''
  [ -f "$G_STATE/restore.state" ] || return 0
  local pkg ver path fver fpath extra
  IFS='|' read -r R_STATUS R_BOOT pkg ver path fver fpath R_BACKUP R_HASH extra < "$G_STATE/restore.state" || return 1
  case "$R_STATUS" in requested|pending_reboot|failed|blocked|verify_failed|restored|fallback_requested) ;; *) return 1 ;; esac
  [ -z "$extra" ] && [ -n "$R_HASH" ] || return 1
  R_ID="$pkg|$ver|$path|$fver|$fpath"
}

guard_save_restore() {
  local tmp="$G_STATE/restore.state.$$"
  R_STATUS="$1"
  printf '%s|%s|%s|%s|%s\n' "$R_STATUS" "$R_BOOT" "$R_ID" "$R_BACKUP" "$R_HASH" > "$tmp" &&
    mv -f "$tmp" "$G_STATE/restore.state"
}

guard_backup() {
  local hash copy_hash
  hash=$(guard_hash "$G_ACTIVE_PATH") || return 1
  case "$hash" in ''|*[!0-9a-f]*) guard_error '無法取得更新檔雜湊。'; return 1 ;; esac
  [ "${#hash}" = 64 ] || return 1
  [ ! -L "$G_STATE/backups" ] || return 1
  mkdir -p "$G_STATE/backups" || return 1
  R_BACKUP=$(mktemp -d "$G_STATE/backups/$G_BOOT-$G_ACTIVE_VERSION.XXXXXXXX") || return 1
  cp -p "$G_ACTIVE_PATH" "$R_BACKUP/artifact.apex" || { guard_error '備份失敗。'; return 1; }
  copy_hash=$(guard_hash "$R_BACKUP/artifact.apex") || return 1
  [ "$hash" = "$copy_hash" ] || { guard_error '備份雜湊不符。'; return 1; }
  R_HASH="$hash"
  R_ID=$(guard_identity)
  R_BOOT="$G_BOOT"
  printf '%s\n' "$R_ID" > "$R_BACKUP/identity.txt" || return 1
  stat -c '%a %u %g %s' "$G_ACTIVE_PATH" > "$R_BACKUP/metadata.txt" || return 1
  ls -lZ "$G_ACTIVE_PATH" >> "$R_BACKUP/metadata.txt" 2>/dev/null
  cp "$G_WORK/dump" "$R_BACKUP/before.dumpsys" || return 1
  printf '%s\n' "$R_HASH" > "$R_BACKUP/sha256.txt" || return 1
  timeout 15 sync || { guard_error '無法確認備份已寫入。'; return 1; }
  guard_log "[備份] $R_BACKUP hash=$R_HASH"
}

guard_factory_path_matches() {
  local old="$1" root allowed=0 file expected actual rc=0
  [ "$G_ART_STATE" = factory ] || { guard_error '目前不是系統確認的內建 ART。'; return 1; }
  [ "$G_FACTORY_PATH" != "$old" ] || return 0
  [ "$G_ACTIVE_PATH" = "$G_FACTORY_PATH" ] &&
    [ "${G_FACTORY_PATH%/*}" = "$G_DECOMPRESSED_ROOT" ] || {
    guard_error '內建 ART 路徑變更不是已知的解壓轉換。'; return 1
  }
  case "${G_FACTORY_PATH##*/}" in
    "com.android.art@$G_FACTORY_VERSION.decompressed.apex"|"com.google.android.art@$G_FACTORY_VERSION.decompressed.apex") ;;
    *) guard_error '還原後內建 ART 解壓檔名與版本不符。'; return 1 ;;
  esac
  for root in $G_FACTORY_ROOTS; do
    [ "${old%/*}" != "$root" ] || allowed=1
  done
  [ "$allowed" = 1 ] || { guard_error '原廠壓縮來源不在系統 APEX 目錄。'; return 1; }
  case "${old##*/}" in
    com.android.art.capex|com.google.android.art.capex|com.android.art_compressed.apex|com.google.android.art_compressed.apex) ;;
    *) guard_error '無法確認原廠壓縮 ART 來源檔名。'; return 1 ;;
  esac
  for file in "$old" "$G_FACTORY_PATH"; do
    [ -f "$file" ] && [ -r "$file" ] && [ ! -L "$file" ] && [ "$(readlink -f "$file")" = "$file" ] || {
      guard_error '原廠 ART 來源或解壓檔不可讀，或路徑有歧義。'; return 1
    }
  done
  expected=$(guard_hash "$G_FACTORY_PATH") || return 1
  guard_prepare_work || return 1
  # Factory paths can switch from a compressed system file to its extracted
  # payload after uninstall. Compare the payload, never just the two names.
  timeout 30 unzip -p "$old" original_apex > "$G_WORK/factory-payload.apex" 2> "$G_WORK/factory-error" || rc=$?
  if [ "$rc" = 0 ]; then
    actual=$(guard_hash "$G_WORK/factory-payload.apex") || rc=1
  fi
  rm -f "$G_WORK/factory-payload.apex" "$G_WORK/factory-error"
  [ "$rc" = 0 ] || { guard_error '原廠壓縮 ART 內容讀取失敗或逾時，尚未確認還原。'; return 1; }
  [ "$actual" = "$expected" ] || { guard_error '原廠壓縮與解壓 ART 內容不一致，尚未確認還原。'; return 1; }
  guard_log '[還原驗證] 原廠壓縮映像與目前解壓 ART 的內容雜湊一致。'
}

guard_verify_restore() {
  local old_pkg old_ver old_path old_factory_ver old_factory_path
  guard_load_restore || { guard_error '解除紀錄損壞，停止處理。'; return 1; }
  case "$R_STATUS" in
    requested|pending_reboot|fallback_requested)
      if [ "$R_BOOT" = "$G_BOOT" ]; then
        guard_description '🔵 等待重啟｜重開機後驗證 ART 還原結果'
        return 2
      fi
      if [ "$G_ART_STATE" = factory ]; then
        IFS='|' read -r old_pkg old_ver old_path old_factory_ver old_factory_path <<EOF
$R_ID
EOF
        if [ "$G_PACKAGE" != "$old_pkg" ] || [ "$G_FACTORY_VERSION" != "$old_factory_ver" ]; then
          guard_error 'ROM/內建 ART 已變更，不能確認這次解除結果。'
          return 1
        fi
        guard_factory_path_matches "$old_factory_path" || return 1
        guard_save_restore restored || return 1
        guard_log "[還原完成] 本次開機 ART 為內建版 $G_ACTIVE_VERSION。"
      elif [ "$(guard_identity)" = "$R_ID" ]; then
        if [ "$R_STATUS" = pending_reboot ]; then
          guard_save_restore verify_failed || return 1
          guard_error '重開機後仍是原更新版；停止自動重試，請查看 Action。'
        else
          guard_save_restore blocked || return 1
          guard_error '上次操作中斷，無法確認指令結果；不開放直接刪檔。'
        fi
        return 1
      else
        guard_error '重開機後 ART/ROM 與解除紀錄不同，需人工檢查。'
        return 1
      fi
      ;;
  esac
}

guard_restore() {
  local identity result rc
  guard_allowed && guard_target || return 1
  identity=$(guard_identity)
  guard_load_restore || { guard_error '解除紀錄損壞。'; return 1; }
  if [ "$R_ID" = "$identity" ] && [ -n "$R_STATUS" ] && [ "$R_STATUS" != restored ]; then
    guard_error "這個 ART 版本已處理過（$R_STATUS），不重複解除。"
    return 1
  fi
  guard_backup || return 1
  # Refresh after copying: never uninstall a different target if a transaction
  # appeared while making the backup.
  guard_scan && guard_allowed && guard_target || return 1
  [ "$(guard_identity)" = "$R_ID" ] && [ "$(guard_hash "$G_ACTIVE_PATH")" = "$R_HASH" ] || {
    guard_error '備份期間 ART 已改變。'; return 1;
  }
  guard_save_restore requested && timeout 15 sync || return 1
  rc=0
  result=$(guard_command uninstall --versionCode "$G_ACTIVE_VERSION" "$G_PACKAGE" 2>&1) || rc=$?
  printf '%s\n' "$result" > "$R_BACKUP/uninstall.txt"
  guard_log "[解除回應] rc=$rc $result"
  if [ "$rc" = 0 ] && printf '%s\n' "$result" | grep -qx 'Success'; then
    guard_save_restore pending_reboot || return 1
    guard_description '🔵 已接受 ART 還原請求｜重開機後驗證'
    return 0
  fi
  # Only a definitive framework uninstall failure can unlock manual fallback.
  # Timeouts, permission errors, and ambiguous responses remain blocked.
  if [ "$rc" != 0 ] && [ "$rc" != 124 ] && [ "$rc" != 137 ] &&
     printf '%s\n' "$result" | grep -q 'Failed to uninstall apex ' &&
     ! printf '%s\n' "$result" | grep -qiE 'pre.?installed|permission|SecurityException|version.*(equal|match)'; then
    guard_save_restore failed || return 1
    guard_error '系統解除更新明確失敗；可從 Action 檢查手動備援資格。'
  else
    guard_save_restore blocked || return 1
    guard_error '解除結果不明或不允許；不自動升級成刪檔。'
  fi
}

guard_fallback_eligible() {
  guard_allowed && guard_target && guard_load_restore || return 1
  case "$R_STATUS" in failed|verify_failed) ;; *) guard_error '沒有符合條件的系統解除失敗紀錄。'; return 1 ;; esac
  [ "$(guard_identity)" = "$R_ID" ] || { guard_error 'ART 與失敗紀錄不符。'; return 1; }
  case "$R_BACKUP" in "$G_STATE/backups/"*) ;; *) guard_error '備份路徑不正確。'; return 1 ;; esac
  [ -d "$R_BACKUP" ] && [ ! -L "$R_BACKUP" ] && [ "$(readlink -f "$R_BACKUP")" = "$R_BACKUP" ] || return 1
  [ -f "$R_BACKUP/artifact.apex" ] && [ ! -L "$R_BACKUP/artifact.apex" ] || return 1
  [ "$(guard_hash "$R_BACKUP/artifact.apex")" = "$R_HASH" ] &&
    [ "$(guard_hash "$G_ACTIVE_PATH")" = "$R_HASH" ] || { guard_error '目標或備份雜湊不同。'; return 1; }
}

# Pass "scanned" only when guard_scan succeeded immediately before the call.
guard_cycle() {
  local rc
  if [ "${1:-}" != scanned ]; then
    guard_scan || { guard_scan_failure_description; return 1; }
  fi
  guard_report
  if guard_paused; then guard_description '⏸ 已暫停｜不會取消或移除 ART 更新'; return 0; fi
  if guard_conflicts; then guard_description "🔴 模組衝突｜$G_ERROR"; return 1; fi
  if guard_monitor_only; then guard_description "👁 僅觀察｜ART $G_ACTIVE_VERSION｜不會取消或移除更新"; return 0; fi
  guard_load_restore || { guard_description '[錯誤] 解除紀錄損壞，停止處理。'; return 1; }
  # Even while a prior uninstall waits for reboot, cancel new update trains.
  if [ -n "$G_PENDING" ]; then
    guard_cancel_pending || { guard_description "⚠️ 攔截未確認｜請暫勿重開機｜$G_ERROR"; return 1; }
  fi
  rc=0
  guard_verify_restore || rc=$?
  [ "$rc" != 2 ] || return 0
  [ "$rc" = 0 ] || { guard_description "[錯誤] $G_ERROR"; return 1; }
  if [ "$G_ART_STATE" = updated ]; then
    if [ -f "$G_MODULE/disable_auto_restore" ]; then
      guard_description "🟠 ART $G_ACTIVE_VERSION（已更新）｜自動還原已關閉"
      return 0
    fi
    guard_restore || { guard_description "🟠 還原未完成｜$G_ERROR"; return 1; }
  elif [ -n "$G_PENDING" ]; then
    guard_description '🟡 偵測到 ART 更新｜下一輪將繼續嘗試攔截'
  elif [ "$G_ART_STATE" = same_version ]; then
    guard_monitor_description '同版本副本'
  else
    guard_monitor_description '原廠'
  fi
}
