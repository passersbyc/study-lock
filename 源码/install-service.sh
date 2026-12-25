#!/bin/zsh
# 安装学习锁管控服务（需 root，由应用通过系统授权弹窗调用）
set -e
RES="$1"
[[ -n "$RES" && -f "$RES/studylock-gate" ]] || { echo "resource missing"; exit 1; }

mkdir -p /Users/Shared/StudyLock
# 配置目录归当前登录用户所有，应用才能写配置
console_user="$(/usr/bin/stat -f '%Su' /dev/console)"
/usr/sbin/chown "$console_user":staff /Users/Shared/StudyLock
/bin/chmod 755 /Users/Shared/StudyLock

/bin/cp "$RES/studylock-gate" /Library/PrivilegedHelperTools/studylock-gate
/usr/sbin/chown root:wheel /Library/PrivilegedHelperTools/studylock-gate
/bin/chmod 755 /Library/PrivilegedHelperTools/studylock-gate

/bin/cp "$RES/com.studylock.gate.plist" /Library/LaunchDaemons/com.studylock.gate.plist
/usr/sbin/chown root:wheel /Library/LaunchDaemons/com.studylock.gate.plist
/bin/chmod 644 /Library/LaunchDaemons/com.studylock.gate.plist

/bin/launchctl bootout system/com.studylock.gate 2>/dev/null || true
/bin/launchctl bootstrap system /Library/LaunchDaemons/com.studylock.gate.plist
echo "INSTALL_OK"