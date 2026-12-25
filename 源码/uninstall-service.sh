#!/bin/zsh
# 卸载学习锁管控服务（需 root）：停服务、删文件、恢复被禁用的账户
set -e
/bin/launchctl bootout system/com.studylock.gate 2>/dev/null || true
/bin/rm -f /Library/LaunchDaemons/com.studylock.gate.plist
/bin/rm -f /Library/PrivilegedHelperTools/studylock-gate

if [[ -f /var/db/com.studylock.gate.disabled ]]; then
  target="$(/bin/cat /var/db/com.studylock.gate.disabled 2>/dev/null)"
  if [[ -n "$target" && "$target" == [a-zA-Z_]* ]] && /usr/bin/id -u "$target" >/dev/null 2>&1; then
    /usr/bin/pwpolicy -u "$target" enableuser || true
  fi
  /bin/rm -f /var/db/com.studylock.gate.disabled
fi
echo "UNINSTALL_OK"