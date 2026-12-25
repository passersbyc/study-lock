# 学习锁（StudyLock）

一个 macOS 菜单栏应用，用来按时段锁定指定账户的登录权限——考研期间用来管住娱乐账户的工具，现在做成了可视化应用。

## 功能

- **密码验证**：仅启用/解除管控总开关需要 macOS 系统身份验证（触控 ID 或登录密码）；其余操作自由修改；卸载服务走系统管理员授权弹窗
- **表盘式时间选择**：点时间块弹出 24 小时昼夜渐变表盘，拖动指针设定（吸附 5 分钟），±1/±5 微调，现在/整点/08:00/22:00 快捷键
- **总开关**：一键启用/停用管控，停用后立即放行账户
- **管控时段**：可视化编辑多个时段，支持跨零点（如 22:00–01:00）与全天（起止相同）
- **按星期重复**：每条时段可选周一到周日任意组合，不选 = 每天
- **单条时段开关**：临时停用某条时段而无需删除
- **添加预设**：自定义 / 全天 / 白天 / 夜间一键添加
- **临时放行**：管控中可放行 15/30/60/120 分钟，带剩余时间显示，可提前结束
- **下次切换预告**：状态区显示下一次锁定/放行的具体时间
- **目标账户**：任意选择本机账户
- **可选增强**：锁定时强制注销其残留会话
- **实时状态**：菜单栏图标区分锁定/放行，面板显示账户认证状态
- **服务管理**：面板内一键安装/卸载管控服务（系统授权弹窗确认）

## 配置格式

`/Users/Shared/StudyLock/config`，键值对文本：

```
enabled=true|false
target=账户名
windows=开始-结束:星期:开关,...   （如 0800-2200:12345:1 = 工作日白天；星期空=每天；开关0=停用该条；旧格式 开始-结束 兼容）
force_logout=true|false
pause_until=Unix秒（临时放行截止时间，0=无）
```

## 工作原理

```
学习锁.app（用户态，改配置）
        │ 写入
        ▼
/Users/Shared/StudyLock/config（键值对文本）
        ▲ 每 5 秒读取
        │
com.studylock.gate（root 守护进程，launchd 驱动）
        │ 执行
        ▼
pwpolicy disableuser / enableuser（禁用/恢复账户认证）
```

- 守护进程脚本：`/Library/PrivilegedHelperTools/studylock-gate`
- launchd 配置：`/Library/LaunchDaemons/com.studylock.gate.plist`
- 禁用标记：`/var/db/com.studylock.gate.disabled`（记录被本服务禁用的账户名，放行时只恢复它，不误伤其他账户）
- 查看状态（免 root）：`zsh /Library/PrivilegedHelperTools/studylock-gate --check`

## 安全设计

- 默认**全部关闭**，安装后不会锁定任何账户
- 守护进程对配置里的账户名、时间做严格格式校验，不执行配置中的任何代码
- 卸载服务时自动恢复被禁用的账户
- 切换目标账户时自动放行旧账户

## 重新编译

```zsh
cd 源码
swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -parse-as-library main.swift -o StudyLock
# 组装 bundle：StudyLock 放入 学习锁.app/Contents/MacOS/，
# Info.plist 放入 Contents/，其余脚本放入 Contents/Resources/
codesign --force -s - 学习锁.app
```

## 手动卸载（不用应用面板时）

```zsh
sudo launchctl bootout system/com.studylock.gate
sudo rm /Library/LaunchDaemons/com.studylock.gate.plist /Library/PrivilegedHelperTools/studylock-gate
sudo pwpolicy -u passersbyh enableuser   # 若账户处于禁用状态
sudo rm -f /var/db/com.studylock.gate.disabled
```

## 文件说明

- `源码/`：应用与守护进程全部源文件
- `学习锁-安装包.zip`：编译好的应用，解压后拖入 /Applications 即可（首次使用在面板里点"安装管控服务"）