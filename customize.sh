#MAGISK
#!/system/bin/sh

SKIPUNZIP=0
. "$MODPATH/lib/art-guard.sh"
guard_init "$MODPATH"

ui_print "- Do Not ART Update $(sed -n 's/^version=//p' "$MODPATH/module.prop")"
ui_print '- 預設取消 ART 更新交易，並在檢查通過後嘗試解除已套用更新。'
ui_print '- 取消父交易也會取消同批其他 Mainline 更新；不自動重開機。'

guard_platform || abort "! $G_ERROR"
if guard_conflicts; then abort "! $G_ERROR 請移除後重開機再安裝。"; fi
[ "$BOOTMODE" = true ] || abort '! 請在已啟動的 Android 系統內安裝；recovery 無法完成交易預檢。'

for flag in monitor_only disable_session_guard disable_auto_restore; do
  if [ -f "$G_MODULES/DoNotARTUpdate/$flag" ]; then
    touch "$MODPATH/$flag" || abort '! 無法保留模組設定。'
  fi
done

set_perm_recursive "$MODPATH/lib" 0 0 0755 0644
for script in post-fs-data.sh service.sh action.sh; do
  set_perm "$MODPATH/$script" 0 0 0755
done
set_perm "$MODPATH/module.prop" 0 0 0644

# v2.1.x disabled this overlay with `pm disable-user` and relied on an
# uninstall.sh that runs at post-fs-data, before PackageManager exists, so it
# never re-enabled it. 2.2+ does not use the overlay; restore it here.
overlay=com.google.android.overlay.modules.modulemetadata.forframework
if pm list packages -d 2>/dev/null | grep -qx "package:$overlay"; then
  if pm enable --user 0 "$overlay" >/dev/null 2>&1; then
    ui_print '- 已重新啟用舊版（2.1.x）停用的 modulemetadata overlay。'
  else
    ui_print "! 無法重新啟用 $overlay；請手動執行 pm enable --user 0 $overlay"
  fi
fi

# Inspect before recommending a reboot: apexd can activate a ready update
# before this module's first service invocation. The running service holds the
# lock only for one scan, so wait briefly instead of failing the install.
tries=0
until guard_lock; do
  guard_cleanup
  tries=$((tries + 1))
  [ "$tries" -lt 10 ] || abort "! $G_ERROR 請待其他操作結束後再安裝。"
  [ "$tries" != 1 ] || ui_print '- 背景監控正在執行，等待操作鎖釋放…'
  sleep 2
done
if ! guard_scan; then
  install_error="$G_ERROR"
  guard_cleanup
  abort "! $install_error"
fi
install_rc=0
guard_cycle scanned || install_rc=$?
install_error="$G_ERROR"
guard_cleanup
if [ "$install_rc" != 0 ]; then
  ui_print "! 安裝完成，但保護流程未完成：$install_error"
  ui_print '! 不代表已阻擋更新；請先查看 Action/診斷紀錄，再決定是否重開機。'
fi
ui_print '- 持續監控於下次開機啟動；安裝後至重開機前沒有新背景監控程序。'
ui_print '- 最後刪檔備援只在 Action 通過檢查並兩次確認後執行。'
ui_print '- 紀錄與備份：/data/adb/DoNotARTUpdate（移除模組時仍保留）。'
