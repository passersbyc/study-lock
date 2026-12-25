import SwiftUI
import AppKit
import LocalAuthentication

// MARK: - 工具函数

@discardableResult
func run(_ path: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

func runAdmin(_ shellCommand: String) -> (Int32, String) {
    let escaped = shellCommand
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return run("/usr/bin/osascript", ["-e", "do shell script \"\(escaped)\" with administrator privileges"])
}

// 系统身份验证（触控 ID 或登录密码）
func authenticate(reason: String, completion: @escaping (Bool) -> Void) {
    let ctx = LAContext()
    ctx.localizedFallbackTitle = "使用密码"
    var err: NSError?
    if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async { completion(ok) }
        }
    } else {
        DispatchQueue.global().async {
            let (code, _) = runAdmin("/usr/bin/true")
            DispatchQueue.main.async { completion(code == 0) }
        }
    }
}

func listUsers() -> [String] {
    let (_, out) = run("/usr/bin/dscl", [".", "-list", "/Users"])
    let skip: Set<String> = ["daemon", "nobody", "root", "Guest", "_mbsetupuser"]
    return out.split(separator: "\n").map(String.init)
        .filter { !$0.hasPrefix("_") && !skip.contains($0) }
        .sorted()
}

func hhmm(_ date: Date) -> String {
    let c = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d%02d", c.hour ?? 0, c.minute ?? 0)
}

func dowMon1(_ date: Date) -> Int {
    let wd = Calendar.current.component(.weekday, from: date)
    return ((wd + 5) % 7) + 1
}

let dayNames = ["一", "二", "三", "四", "五", "六", "日"]

func pretty(_ s: String) -> String {
    guard s.count == 4 else { return s }
    return "\(s.prefix(2)):\(s.suffix(2))"
}

// MARK: - 配置模型

struct TimeWindow: Identifiable, Equatable {
    var id = UUID()
    var start: String
    var end: String
    var days: Set<Int> = []
    var isOn: Bool = true

    var serialized: String {
        let d = days.sorted().map(String.init).joined()
        return "\(start)-\(end):\(d):\(isOn ? "1" : "0")"
    }

    static func parse(_ s: String) -> TimeWindow? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let t = parts[0].split(separator: "-")
        guard t.count == 2, t[0].count == 4, t[1].count == 4 else { return nil }
        var days: Set<Int> = []
        if parts.count > 1 {
            for ch in parts[1] {
                if let d = Int(String(ch)), (1...7).contains(d) { days.insert(d) }
            }
        }
        let on = parts.count > 2 ? parts[2] == "1" : true
        return TimeWindow(start: String(t[0]), end: String(t[1]), days: days, isOn: on)
    }

    func active(dow: Int, now: String) -> Bool {
        guard isOn else { return false }
        if !days.isEmpty && !days.contains(dow) { return false }
        if start == end { return true }
        if start < end { return now >= start && now < end }
        return now >= start || now < end
    }
}

final class AppConfig: ObservableObject {
    static let shared = AppConfig()
    static let dir = "/Users/Shared/StudyLock"
    static let path = dir + "/config"

    @Published var enabled = false { didSet { saveIfLoaded() } }
    @Published var target = "passersbyh" { didSet { saveIfLoaded() } }
    @Published var windows: [TimeWindow] = [
        TimeWindow(start: "0100", end: "0500"),
        TimeWindow(start: "0800", end: "2200")
    ] { didSet { saveIfLoaded() } }
    @Published var forceLogout = false { didSet { saveIfLoaded() } }
    @Published var pauseUntil: Double = 0 { didSet { saveIfLoaded() } }

    private var loaded = false

    init() { load() }

    func load() {
        loaded = false
        defer { loaded = true; save() }
        guard let text = try? String(contentsOfFile: Self.path, encoding: .utf8) else { return }
        var dict: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { dict[String(parts[0])] = String(parts[1]) }
        }
        enabled = dict["enabled"] == "true"
        if let t = dict["target"], !t.isEmpty { target = t }
        forceLogout = dict["force_logout"] == "true"
        pauseUntil = Double(dict["pause_until"] ?? "") ?? 0
        if let ws = dict["windows"] {
            windows = ws.split(separator: ",").compactMap { TimeWindow.parse(String($0)) }
        }
    }

    private func saveIfLoaded() { if loaded { save() } }

    func save() {
        let w = windows.map { $0.serialized }.joined(separator: ",")
        let text = """
        enabled=\(enabled ? "true" : "false")
        target=\(target)
        windows=\(w)
        force_logout=\(forceLogout ? "true" : "false")
        pause_until=\(Int(pauseUntil))

        """
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        try? text.write(toFile: Self.path, atomically: true, encoding: .utf8)
    }

    func isBlocked(at date: Date) -> Bool {
        guard enabled else { return false }
        if pauseUntil > date.timeIntervalSince1970 { return false }
        let now = hhmm(date)
        let dow = dowMon1(date)
        return windows.contains { $0.active(dow: dow, now: now) }
    }

    func nextTransition() -> (Date, Bool)? {
        let cal = Calendar.current
        let cur = isBlocked(at: Date())
        guard var t = cal.date(byAdding: .minute, value: 1, to: Date()) else { return nil }
        for _ in 0..<(7 * 24 * 60) {
            let b = isBlocked(at: t)
            if b != cur { return (t, b) }
            guard let nt = cal.date(byAdding: .minute, value: 1, to: t) else { break }
            t = nt
        }
        return nil
    }
}

// MARK: - 昼夜表盘时间选择器

struct ClockDialPicker: View {
    let value: String
    let rangeStart: String
    let rangeEnd: String
    let isStart: Bool
    let onChange: (String) -> Void

    var totalMinutes: Int { (Int(value.prefix(2)) ?? 0) * 60 + (Int(value.suffix(2)) ?? 0) }

    func emit(_ minutes: Int) {
        let m = ((minutes % 1440) + 1440) % 1440
        onChange(String(format: "%02d%02d", m / 60, m % 60))
    }

    func snap5(_ minutes: Int) -> Int { Int(round(Double(minutes) / 5.0)) * 5 }

    func angle(_ minutes: Int) -> Double { Double(minutes) / 1440.0 * 2 * .pi - .pi / 2 }

    func frac(_ s: String) -> Double {
        Double((Int(s.prefix(2)) ?? 0) * 60 + (Int(s.suffix(2)) ?? 0)) / 1440.0
    }

    var otherEnd: String { isStart ? rangeEnd : rangeStart }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 3) {
                Text(isStart ? "开始时间" : "结束时间")
                    .font(.caption2).foregroundColor(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(pretty(value))
                        .font(.system(size: 40, weight: .light, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("24H")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                        .foregroundColor(.accentColor)
                }
            }

            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let cx = geo.size.width / 2
                let cy = geo.size.height / 2
                let ringR = side / 2 - 12
                let f0 = frac(rangeStart)
                let f1 = frac(rangeEnd)
                ZStack {
                    // 表盘底
                    Circle()
                        .fill(RadialGradient(colors: [Color(white: 0.17), Color(white: 0.10)], center: .center, startRadius: 0, endRadius: ringR))
                        .frame(width: (ringR - 8) * 2, height: (ringR - 8) * 2)
                        .position(x: cx, y: cy)
                    // 昼夜渐变环
                    Circle()
                        .stroke(
                            AngularGradient(gradient: Gradient(stops: [
                                .init(color: Color(red: 0.16, green: 0.20, blue: 0.55), location: 0.0),
                                .init(color: Color(red: 0.95, green: 0.62, blue: 0.35), location: 0.25),
                                .init(color: Color(red: 0.55, green: 0.80, blue: 1.0), location: 0.5),
                                .init(color: Color(red: 0.60, green: 0.38, blue: 0.85), location: 0.75),
                                .init(color: Color(red: 0.16, green: 0.20, blue: 0.55), location: 1.0)
                            ]), center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)),
                            lineWidth: 10
                        )
                        .frame(width: ringR * 2, height: ringR * 2)
                        .position(x: cx, y: cy)
                    // 管控区间弧
                    if f0 == f1 {
                        Circle().stroke(Color.red.opacity(0.5), lineWidth: 10)
                            .frame(width: ringR * 2, height: ringR * 2).position(x: cx, y: cy)
                    } else if f0 < f1 {
                        Circle().trim(from: f0, to: f1).stroke(Color.red.opacity(0.5), lineWidth: 10)
                            .rotationEffect(.degrees(-90))
                            .frame(width: ringR * 2, height: ringR * 2).position(x: cx, y: cy)
                    } else {
                        Circle().trim(from: f0, to: 1).stroke(Color.red.opacity(0.5), lineWidth: 10)
                            .rotationEffect(.degrees(-90))
                            .frame(width: ringR * 2, height: ringR * 2).position(x: cx, y: cy)
                        Circle().trim(from: 0, to: f1).stroke(Color.red.opacity(0.5), lineWidth: 10)
                            .rotationEffect(.degrees(-90))
                            .frame(width: ringR * 2, height: ringR * 2).position(x: cx, y: cy)
                    }
                    // 分钟细刻度
                    ForEach(0..<96, id: \.self) { i in
                        if i % 4 != 0 {
                            let a = angle(i * 15)
                            Path { p in
                                p.move(to: CGPoint(x: cx + cos(a) * (ringR - 9), y: cy + sin(a) * (ringR - 9)))
                                p.addLine(to: CGPoint(x: cx + cos(a) * (ringR - 6), y: cy + sin(a) * (ringR - 6)))
                            }.stroke(Color.primary.opacity(0.14), lineWidth: 1)
                        }
                    }
                    // 小时刻度
                    ForEach(0..<24, id: \.self) { h in
                        let a = angle(h * 60)
                        let major = h % 6 == 0
                        Path { p in
                            p.move(to: CGPoint(x: cx + cos(a) * (ringR - (major ? 18 : 13)), y: cy + sin(a) * (ringR - (major ? 18 : 13))))
                            p.addLine(to: CGPoint(x: cx + cos(a) * (ringR - 6), y: cy + sin(a) * (ringR - 6)))
                        }
                        .stroke(Color.primary.opacity(major ? 0.7 : 0.3), lineWidth: major ? 2 : 1)
                    }
                    // 数字
                    ForEach([0, 6, 12, 18], id: \.self) { h in
                        let a = angle(h * 60)
                        Text(String(h))
                            .font(.callout.weight(.medium))
                            .foregroundColor(.primary.opacity(0.8))
                            .position(x: cx + cos(a) * (ringR - 32), y: cy + sin(a) * (ringR - 32))
                    }
                    // 另一端点幽灵标记
                    Circle()
                        .stroke(Color.white.opacity(0.85), lineWidth: 2)
                        .frame(width: 9, height: 9)
                        .position(x: cx + cos(angle((Int(otherEnd.prefix(2)) ?? 0) * 60 + (Int(otherEnd.suffix(2)) ?? 0))) * ringR,
                                  y: cy + sin(angle((Int(otherEnd.prefix(2)) ?? 0) * 60 + (Int(otherEnd.suffix(2)) ?? 0))) * ringR)
                    // 指针：剑形渐细针 + 配重尾 + 发光针尖
                    let ha = angle(totalMinutes)
                    let dir = CGPoint(x: cos(ha), y: sin(ha))
                    let perp = CGPoint(x: -sin(ha), y: cos(ha))
                    let tipLen = ringR - 22
                    let tip = CGPoint(x: cx + dir.x * tipLen, y: cy + dir.y * tipLen)
                    let tail = CGPoint(x: cx - dir.x * 24, y: cy - dir.y * 24)
                    let midL = CGPoint(x: cx + dir.x * tipLen * 0.45 + perp.x * 2.8, y: cy + dir.y * tipLen * 0.45 + perp.y * 2.8)
                    let midR = CGPoint(x: cx + dir.x * tipLen * 0.45 - perp.x * 2.8, y: cy + dir.y * tipLen * 0.45 - perp.y * 2.8)
                    let baseL = CGPoint(x: cx + perp.x * 3.6, y: cy + perp.y * 3.6)
                    let baseR = CGPoint(x: cx - perp.x * 3.6, y: cy - perp.y * 3.6)
                    let tailL = CGPoint(x: tail.x + perp.x * 2.6, y: tail.y + perp.y * 2.6)
                    let tailR = CGPoint(x: tail.x - perp.x * 2.6, y: tail.y - perp.y * 2.6)
                    let tailCtl = CGPoint(x: tail.x - dir.x * 5, y: tail.y - dir.y * 5)
                    Path { p in
                        p.move(to: tip)
                        p.addQuadCurve(to: baseL, control: midL)
                        p.addLine(to: tailL)
                        p.addQuadCurve(to: tailR, control: tailCtl)
                        p.addLine(to: baseR)
                        p.addQuadCurve(to: tip, control: midR)
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(
                        colors: [Color(red: 0.55, green: 0.80, blue: 1.0), Color.accentColor, Color.accentColor.opacity(0.55)],
                        startPoint: UnitPoint(x: 0.5 + dir.x * 0.5, y: 0.5 + dir.y * 0.5),
                        endPoint: UnitPoint(x: 0.5 - dir.x * 0.5, y: 0.5 - dir.y * 0.5)))
                    .shadow(color: Color.accentColor.opacity(0.55), radius: 6)
                    // 发光针尖
                    Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                        .shadow(color: .accentColor.opacity(0.9), radius: 6)
                        .position(x: tip.x, y: tip.y)
                    Circle().fill(Color.white.opacity(0.95)).frame(width: 3, height: 3)
                        .position(x: tip.x, y: tip.y)
                    // 中心轴帽
                    Circle().fill(Color(red: 0.10, green: 0.10, blue: 0.12)).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                        .position(x: cx, y: cy)
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).position(x: cx, y: cy)
                    Circle().fill(Color.white.opacity(0.9)).frame(width: 2, height: 2).position(x: cx, y: cy)
                }
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let dx = g.location.x - cx
                            let dy = g.location.y - cy
                            var a = atan2(dy, dx) + .pi / 2
                            if a < 0 { a += 2 * .pi }
                            emit(snap5(Int(a / (2 * .pi) * 1440)))
                        }
                )
            }
            .frame(width: 232, height: 232)

            // 分段微调
            HStack(spacing: 0) {
                tuneButton("−5") { emit(totalMinutes - 5) }
                tuneButton("−1") { emit(totalMinutes - 1) }
                Text(pretty(value))
                    .font(.callout.bold().monospacedDigit())
                    .frame(width: 72)
                tuneButton("+1") { emit(totalMinutes + 1) }
                tuneButton("+5") { emit(totalMinutes + 5) }
            }
            .background(Capsule().fill(Color.white.opacity(0.08)))

            // 快捷预设
            HStack(spacing: 8) {
                preset("现在", "clock") {
                    let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
                    emit((c.hour ?? 0) * 60 + (c.minute ?? 0))
                }
                preset("整点", "clock.badge.checkmark") { emit(Int(round(Double(totalMinutes) / 60.0)) * 60) }
                preset("08:00", nil) { emit(480) }
                preset("22:00", nil) { emit(1320) }
            }
        }
        .padding(18)
        .frame(width: 300)
        .presentationBackground(Color(red: 0.10, green: 0.10, blue: 0.12))
    }

    func tuneButton(_ text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.callout.weight(.medium))
                .frame(width: 46, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(.primary.opacity(0.85))
    }

    func preset(_ text: String, _ icon: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let icon = icon { Image(systemName: icon).font(.caption2) }
                Text(text).font(.caption.weight(.medium))
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(Color.accentColor.opacity(0.16)))
            .foregroundColor(.accentColor)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 主界面

struct ContentView: View {
    @EnvironmentObject var config: AppConfig
    @State private var users: [String] = []
    @State private var serviceInstalled = false
    @State private var authAllowed: Bool? = nil
    @State private var blockedNow = false
    @State private var paused = false
    @State private var nextText: String? = nil
    @State private var busy = false
    @State private var message: String? = nil
    @State private var editingStart: Int? = nil
    @State private var editingEnd: Int? = nil

    let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var statusColor: Color {
        if !serviceInstalled { return .orange }
        if !config.enabled { return .gray }
        if paused { return .orange }
        return blockedNow ? .red : .green
    }

    var statusText: String {
        if !serviceInstalled { return "服务未安装" }
        if !config.enabled { return "管控已停用" }
        if paused { return "临时放行中" }
        return blockedNow ? "管控中" : "放行中"
    }

    var pauseRemaining: String {
        let secs = max(0, Int(config.pauseUntil - Date().timeIntervalSince1970))
        if secs >= 3600 { return "\(secs / 3600) 小时 \((secs % 3600) / 60) 分" }
        return "\(max(1, secs / 60)) 分钟"
    }

    var enabledBinding: Binding<Bool> {
        Binding(
            get: { config.enabled },
            set: { v in
                guard v != config.enabled else { return }
                authenticate(reason: v ? "启用管控需要验证身份" : "解除管控需要验证身份") { ok in
                    if ok {
                        config.enabled = v
                        flash(v ? "管控已启用" : "管控已解除")
                        refresh()
                    } else {
                        flash("验证未通过，操作已取消")
                    }
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 头部
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.title)
                    .foregroundColor(.accentColor)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.15)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("学习锁").font(.headline)
                    Text("账户时段管控").font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
                Text(statusText)
                    .font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(statusColor.opacity(0.18)))
                    .foregroundColor(statusColor)
            }

            if !serviceInstalled {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text("管控服务未安装，时段设置不会生效").font(.caption)
                    Spacer()
                    Button("安装") { install() }.controlSize(.small)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
            }

            // 开关区
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: enabledBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用管控").font(.body.bold())
                        Text("按时段禁止 \(config.target) 登录，启用/解除需验证身份")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }.toggleStyle(.switch)
                if config.enabled, let nt = nextText {
                    Label(nt, systemImage: "clock.arrow.2.circlepath")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }

            // 时段区
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("管控时段").font(.subheadline.bold())
                    Spacer()
                    Menu {
                        Button("自定义时段") { config.windows.append(TimeWindow(start: "0800", end: "2200")) }
                        Button("全天锁定") { config.windows.append(TimeWindow(start: "0000", end: "0000")) }
                        Button("白天 08:00–22:00") { config.windows.append(TimeWindow(start: "0800", end: "2200")) }
                        Button("夜间 22:00–08:00") { config.windows.append(TimeWindow(start: "2200", end: "0800")) }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3).foregroundColor(.accentColor)
                    }.menuStyle(.borderlessButton).frame(width: 30)
                }
                if config.windows.isEmpty {
                    Text("暂无时段，点 + 添加").font(.caption).foregroundColor(.secondary)
                }
                ForEach(Array(config.windows.enumerated()), id: \.element.id) { idx, w in
                    windowCard(idx: idx, w: w)
                }
                Text("起止相同 = 全天 · 不选星期 = 每天 · 点时间块拖动表盘设定")
                    .font(.caption2).foregroundColor(.secondary)
            }

            // 选项区
            VStack(alignment: .leading, spacing: 8) {
                Toggle("锁定时强制注销其会话", isOn: $config.forceLogout).font(.callout)
                if config.enabled {
                    if paused {
                        HStack {
                            Image(systemName: "cup.and.saucer.fill").foregroundColor(.orange)
                            Text("临时放行 · 剩余 \(pauseRemaining)").font(.callout)
                            Spacer()
                            Button("结束放行") {
                                config.pauseUntil = 0
                                flash("已恢复管控")
                                refresh()
                            }.controlSize(.small)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                    } else {
                        Menu {
                            Button("15 分钟") { requestPause(15) }
                            Button("30 分钟") { requestPause(30) }
                            Button("1 小时") { requestPause(60) }
                            Button("2 小时") { requestPause(120) }
                        } label: {
                            Label("临时放行", systemImage: "cup.and.saucer")
                                .font(.callout)
                        }
                    }
                }
            }

            Divider()

            // 底部状态栏
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("账户认证").font(.caption2).foregroundColor(.secondary)
                    Text(authAllowed == nil ? "未知" : (authAllowed! ? "允许登录" : "已禁止"))
                        .font(.caption.bold())
                        .foregroundColor(authAllowed == false ? .red : .green)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("卸载服务") { uninstall() }
                    .font(.caption).foregroundColor(.red)
                Button("退出") { NSApp.terminate(nil) }.font(.caption)
            }

            if let msg = message {
                Text(msg).font(.caption).foregroundColor(.secondary)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onAppear { users = listUsers(); refresh() }
        .onReceive(timer) { _ in refresh() }
    }

    @ViewBuilder
    func windowCard(idx: Int, w: TimeWindow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                timeChip(idx: idx, kp: \.start, value: w.start, editing: $editingStart, isStart: true, w: w)
                Text("–").foregroundColor(.secondary)
                timeChip(idx: idx, kp: \.end, value: w.end, editing: $editingEnd, isStart: false, w: w)
                if w.start == w.end {
                    badge("全天", .orange)
                } else if w.start > w.end {
                    badge("跨零点", .orange)
                }
                Spacer()
                Button {
                    guard idx < config.windows.count else { return }
                    config.windows[idx].isOn.toggle()
                    refresh()
                } label: {
                    Image(systemName: "power.circle.fill")
                        .font(.title3)
                        .foregroundColor(w.isOn ? .green : .gray)
                }.buttonStyle(.plain)
                Button {
                    guard idx < config.windows.count else { return }
                    config.windows.remove(at: idx)
                    refresh()
                } label: {
                    Image(systemName: "trash.circle.fill")
                        .font(.title3)
                        .foregroundColor(.red.opacity(0.85))
                }.buttonStyle(.plain)
            }
            HStack(spacing: 5) {
                ForEach(1...7, id: \.self) { d in
                    Button {
                        guard idx < config.windows.count else { return }
                        if config.windows[idx].days.contains(d) { config.windows[idx].days.remove(d) }
                        else { config.windows[idx].days.insert(d) }
                        refresh()
                    } label: {
                        let sel = idx < config.windows.count && config.windows[idx].days.contains(d)
                        Text(dayNames[d - 1]).font(.caption.bold())
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(sel ? Color.accentColor : Color.gray.opacity(0.22)))
                            .foregroundColor(sel ? .white : .primary)
                    }.buttonStyle(.plain)
                }
                if w.days.isEmpty {
                    Text("每天").font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.gray.opacity(0.18)))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        .opacity(w.isOn ? 1 : 0.45)
    }

    func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundColor(color)
    }

    @ViewBuilder
    func timeChip(idx: Int, kp: WritableKeyPath<TimeWindow, String>, value: String, editing: Binding<Int?>, isStart: Bool, w: TimeWindow) -> some View {
        Button {
            editing.wrappedValue = (editing.wrappedValue == idx ? nil : idx)
        } label: {
            Text(pretty(value))
                .font(.body.bold().monospacedDigit())
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .popover(isPresented: Binding(
            get: { editing.wrappedValue == idx },
            set: { if !$0 { editing.wrappedValue = nil } }
        ), arrowEdge: .bottom) {
            ClockDialPicker(value: value, rangeStart: w.start, rangeEnd: w.end, isStart: isStart) { newVal in
                applyTime(idx: idx, kp: kp, newVal: newVal)
            }
        }
    }

    func applyTime(idx: Int, kp: WritableKeyPath<TimeWindow, String>, newVal: String) {
        guard idx < config.windows.count else { return }
        config.windows[idx][keyPath: kp] = newVal
        refresh()
    }

    func requestPause(_ minutes: Int) {
        config.pauseUntil = Date().timeIntervalSince1970 + Double(minutes * 60)
        flash("已临时放行 \(minutes) 分钟")
        refresh()
    }

    func flash(_ msg: String) {
        message = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if message == msg { message = nil }
        }
    }

    func refresh() {
        serviceInstalled = FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/com.studylock.gate.plist")
        blockedNow = config.isBlocked(at: Date())
        paused = config.pauseUntil > Date().timeIntervalSince1970
        if config.enabled, let (d, b) = config.nextTransition() {
            let cal = Calendar.current
            let day = cal.isDateInToday(d) ? "今天" : (cal.isDateInTomorrow(d) ? "明天" : "周" + dayNames[dowMon1(d) - 1])
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            nextText = "下次切换：\(day) \(f.string(from: d)) \(b ? "锁定" : "放行")"
        } else {
            nextText = nil
        }
        let (code, out) = run("/usr/bin/pwpolicy", ["-u", config.target, "authentication-allowed"])
        if code == 0 || out.contains("allows user") || out.contains("not allowed") {
            authAllowed = out.contains("allows user")
        } else {
            authAllowed = nil
        }
    }

    func install() {
        busy = true; message = nil
        DispatchQueue.global().async {
            let res = Bundle.main.resourcePath ?? ""
            let (code, out) = runAdmin("'/bin/zsh' '\(res)/install-service.sh' '\(res)'")
            DispatchQueue.main.async {
                busy = false
                flash(code == 0 ? "管控服务已安装" : "安装失败：\(out.prefix(120))")
                refresh()
            }
        }
    }

    func uninstall() {
        busy = true; message = nil
        DispatchQueue.global().async {
            let res = Bundle.main.resourcePath ?? ""
            let (code, out) = runAdmin("'/bin/zsh' '\(res)/uninstall-service.sh'")
            DispatchQueue.main.async {
                busy = false
                flash(code == 0 ? "服务已卸载，账户认证已恢复" : "卸载失败：\(out.prefix(120))")
                refresh()
            }
        }
    }
}

// MARK: - 主窗口管理

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        showWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func showWindow() {
        if window == nil {
            let hosting = NSHostingController(rootView: ContentView().environmentObject(AppConfig.shared))
            let w = NSWindow(contentViewController: hosting)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = "学习锁"
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - 应用入口

@main
struct StudyLockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var config = AppConfig.shared

    var body: some Scene {
        MenuBarExtra {
            ContentView().environmentObject(config)
        } label: {
            Image(systemName: config.enabled ? "lock.fill" : "lock.open.fill")
        }
        .menuBarExtraStyle(.window)
    }
}