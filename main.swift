import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import Foundation

final class SoundPlayer {
    private static let supportedExts = ["wav", "m4a", "mp3", "caf", "aiff", "aif", "ogg"]

    private let engine = AVAudioEngine()
    private var nodes: [AVAudioPlayerNode] = []
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var nextNode = 0
    private let queue = DispatchQueue(label: "key_echo.audio", qos: .userInteractive)

    init(soundsDir: URL, fallbackDir: URL?, volume: Float) throws {
        guard let mixerFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else {
            throw NSError(domain: "KeyEcho", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法初始化 48kHz 立体声音频格式"])
        }

        guard let mainURL = Self.findAudioFile(named: "key_main", in: soundsDir) else {
            throw NSError(domain: "KeyEcho", code: 2, userInfo: [NSLocalizedDescriptionKey: "目录中未找到 key_main.(wav/mp3/m4a/caf/aiff/ogg)"])
        }
        let mainBuffer = try Self.loadBuffer(from: mainURL, targetFormat: mixerFormat)
        buffers["key_main"] = mainBuffer

        for name in ["key_punct", "key_space", "key_mod"] {
            if let url = Self.findAudioFile(named: name, in: soundsDir) {
                buffers[name] = try Self.loadBuffer(from: url, targetFormat: mixerFormat)
            } else {
                buffers[name] = mainBuffer
            }
        }

        let hasCustomMouse = Self.findAudioFile(named: "mouse_down", in: soundsDir) != nil
            || Self.findAudioFile(named: "mouse_up", in: soundsDir) != nil
            || Self.findAudioFile(named: "mouse_click", in: soundsDir) != nil
        let mouseDir = hasCustomMouse ? soundsDir : fallbackDir

        if let mouseDir {
            if let downURL = Self.findAudioFile(named: "mouse_down", in: mouseDir)
                ?? Self.findAudioFile(named: "mouse_click", in: mouseDir) {
                buffers["mouse_down"] = try Self.loadBuffer(from: downURL, targetFormat: mixerFormat)
            }
            if let upURL = Self.findAudioFile(named: "mouse_up", in: mouseDir) {
                buffers["mouse_up"] = try Self.loadBuffer(from: upURL, targetFormat: mixerFormat)
            }
        }

        for _ in 0..<16 {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: mixerFormat)
            nodes.append(node)
        }

        engine.mainMixerNode.outputVolume = max(0, min(1, volume))
        try engine.start()

        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            try? self?.engine.start()
        }
    }

    static func findAudioFile(named name: String, in dir: URL) -> URL? {
        for ext in supportedExts {
            let url = dir.appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private static func loadBuffer(from url: URL, targetFormat: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount) else {
            throw NSError(domain: "KeyEcho", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法分配音频缓冲区: \(url.lastPathComponent)"])
        }
        try file.read(into: srcBuffer)

        if srcFormat == targetFormat {
            return srcBuffer
        }

        guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else {
            throw NSError(domain: "KeyEcho", code: 4, userInfo: [NSLocalizedDescriptionKey: "不支持的音频格式转换: \(url.lastPathComponent)"])
        }

        let ratio = targetFormat.sampleRate / srcFormat.sampleRate
        let outCapacity = AVAudioFrameCount(ceil(Double(srcBuffer.frameLength) * ratio)) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            throw NSError(domain: "KeyEcho", code: 5, userInfo: [NSLocalizedDescriptionKey: "无法分配重采样缓冲区: \(url.lastPathComponent)"])
        }

        var consumed = false
        var convError: NSError?
        converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        if let convError {
            throw convError
        }
        return outBuffer
    }

    func play(_ name: String) {
        queue.async { [weak self] in
            guard let self, let buffer = self.buffers[name] else { return }
            if !self.engine.isRunning {
                try? self.engine.start()
            }
            let node = self.nodes[self.nextNode]
            self.nextNode = (self.nextNode + 1) % self.nodes.count
            node.stop()
            node.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            node.play()
        }
    }
}

final class KeyEchoMonitor {
    private let player: SoundPlayer
    private let enableKeys: Bool
    private let enableMouse: Bool
    private var eventTap: CFMachPort?
    private var prevAlphaShift = false
    private var pressedMods = Set<Int64>()

    private static let spaceGroup: Set<Int> = [
        kVK_Space, kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow, kVK_Help
    ]

    private static let punctGroup: Set<Int> = [
        kVK_ANSI_Minus, kVK_ANSI_Equal, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket,
        kVK_ANSI_Semicolon, kVK_ANSI_Quote, kVK_ANSI_Comma, kVK_ANSI_Period,
        kVK_ANSI_Slash, kVK_ANSI_Grave
    ]

    private static let modGroup: Set<Int> = [
        kVK_Escape, kVK_Tab, kVK_CapsLock, kVK_Shift, kVK_RightShift,
        kVK_Control, kVK_RightControl, kVK_Option, kVK_RightOption,
        kVK_Command, kVK_RightCommand, kVK_Function,
        kVK_Return, kVK_ANSI_KeypadEnter, kVK_Delete, kVK_ForwardDelete,
        kVK_ANSI_Backslash, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12
    ]

    private static let modifierMasks: [Int: (general: CGEventFlags, device: UInt64)] = [
        kVK_Shift: (.maskShift, 0x00000002),
        kVK_RightShift: (.maskShift, 0x00000004),
        kVK_Control: (.maskControl, 0x00000001),
        kVK_RightControl: (.maskControl, 0x00002000),
        kVK_Option: (.maskAlternate, 0x00000020),
        kVK_RightOption: (.maskAlternate, 0x00000040),
        kVK_Command: (.maskCommand, 0x00000008),
        kVK_RightCommand: (.maskCommand, 0x00000010),
        kVK_Function: (.maskSecondaryFn, 0)
    ]

    init(player: SoundPlayer, enableKeys: Bool, enableMouse: Bool) {
        self.player = player
        self.enableKeys = enableKeys
        self.enableMouse = enableMouse
    }

    func start() -> Bool {
        var mask: CGEventMask = 0
        if enableKeys {
            mask |= (1 << CGEventType.keyDown.rawValue)
            mask |= (1 << CGEventType.flagsChanged.rawValue)
        }
        if enableMouse {
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
            mask |= (1 << CGEventType.rightMouseDown.rawValue)
            mask |= (1 << CGEventType.otherMouseDown.rawValue)
            mask |= (1 << CGEventType.leftMouseUp.rawValue)
            mask |= (1 << CGEventType.rightMouseUp.rawValue)
            mask |= (1 << CGEventType.otherMouseUp.rawValue)
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<KeyEchoMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handleEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        switch type {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            player.play(soundName(for: code))

        case .flagsChanged:
            let rawCode = event.getIntegerValueField(.keyboardEventKeycode)
            let code = Int(rawCode)
            if code == kVK_CapsLock {
                let alpha = event.flags.contains(.maskAlphaShift)
                if alpha != prevAlphaShift {
                    prevAlphaShift = alpha
                    player.play("key_mod")
                }
                return
            }
            guard let masks = Self.modifierMasks[code] else { return }
            let generalDown = event.flags.contains(masks.general)
            let isDown: Bool
            if !generalDown {
                isDown = false
            } else if masks.device != 0 && (event.flags.rawValue & 0xFFFF) != 0 {
                isDown = (event.flags.rawValue & masks.device) != 0
            } else {
                isDown = !pressedMods.contains(rawCode)
            }

            if isDown {
                if !pressedMods.contains(rawCode) {
                    pressedMods.insert(rawCode)
                    player.play("key_mod")
                }
            } else {
                pressedMods.remove(rawCode)
            }

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            player.play("mouse_down")

        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            player.play("mouse_up")

        default:
            break
        }
    }

    private func soundName(for keyCode: Int) -> String {
        if Self.spaceGroup.contains(keyCode) { return "key_space" }
        if Self.punctGroup.contains(keyCode) { return "key_punct" }
        if Self.modGroup.contains(keyCode) { return "key_mod" }
        return "key_main"
    }
}

func resolveBaseSoundsDir() -> URL {
    let exeURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let besideExe = exeURL.deletingLastPathComponent().appendingPathComponent("sounds")
    if FileManager.default.fileExists(atPath: besideExe.path) {
        return besideExe
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("sounds")
}

func availablePacks(in baseDir: URL) -> [String] {
    guard let entries = try? FileManager.default.contentsOfDirectory(
        at: baseDir,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    ) else {
        return []
    }
    return entries.compactMap { url -> String? in
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        guard isDir, SoundPlayer.findAudioFile(named: "key_main", in: url) != nil else { return nil }
        return url.lastPathComponent
    }.sorted()
}

func resolvePack(packName: String?, customDir: String?, baseDir: URL) -> (label: String, dir: URL, fallbackDir: URL?) {
    let hayyothDir = baseDir.appendingPathComponent("hayyoth")
    let defaultFallback = FileManager.default.fileExists(atPath: hayyothDir.path) ? hayyothDir : nil

    if let customDir {
        let expanded = NSString(string: customDir).expandingTildeInPath
        let dir = URL(fileURLWithPath: expanded)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            fputs("音效目录不存在: \(dir.path)\n", stderr)
            exit(1)
        }
        return (dir.lastPathComponent, dir, defaultFallback)
    }

    if let packName {
        guard !packName.isEmpty, !packName.contains("/"), packName != ".", packName != ".." else {
            fputs("无效的音效包名称: \(packName)\n", stderr)
            exit(1)
        }
        let dir = baseDir.appendingPathComponent(packName)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            let packs = availablePacks(in: baseDir)
            fputs("未找到音效包「\(packName)」。", stderr)
            if packs.isEmpty {
                fputs(" (\(baseDir.path) 下暂无可用音效包)\n", stderr)
            } else {
                fputs(" 可用音效包: \(packs.joined(separator: ", "))\n", stderr)
            }
            exit(1)
        }
        return (packName, dir, defaultFallback)
    }

    let packs = availablePacks(in: baseDir)
    if packs.contains("hayyoth") {
        return ("hayyoth", hayyothDir, nil)
    }
    if let first = packs.first {
        return (first, baseDir.appendingPathComponent(first), defaultFallback)
    }
    return ("default", baseDir, nil)
}

func printUsage() {
    print("""
    Usage: key-echo [options]
      -p, --pack <name>        Select a sound pack under sounds/ (default: hayyoth)
      -s, --sounds <dir>       Load sounds from a custom directory
      -l, --list               List available sound packs under sounds/
      -v, --volume <0.0-1.0>   Playback volume (default: 1.0)
      --no-mouse               Disable mouse click sounds
      --no-key                 Disable keyboard sounds
      --test                   Play a test key and mouse sound, then exit
      -h, --help               Show this help
    """)
}

var packName: String?
var customSoundsDir: String?
var listPacks = false
var volume: Float = 1.0
var enableKeys = true
var enableMouse = true
var testMode = false

var idx = 1
let args = CommandLine.arguments
while idx < args.count {
    switch args[idx] {
    case "-p", "--pack":
        idx += 1
        guard idx < args.count else {
            fputs("Missing pack name after \(args[idx - 1]).\n", stderr)
            exit(1)
        }
        packName = args[idx]
    case "-s", "--sounds":
        idx += 1
        guard idx < args.count else {
            fputs("Missing directory path after \(args[idx - 1]).\n", stderr)
            exit(1)
        }
        customSoundsDir = args[idx]
    case "-l", "--list":
        listPacks = true
    case "-v", "--volume":
        idx += 1
        guard idx < args.count, let v = Float(args[idx]) else {
            fputs("Invalid volume value.\n", stderr)
            exit(1)
        }
        volume = v
    case "--no-mouse":
        enableMouse = false
    case "--no-key":
        enableKeys = false
    case "--test":
        testMode = true
    case "-h", "--help":
        printUsage()
        exit(0)
    default:
        fputs("Unknown option: \(args[idx])\n", stderr)
        printUsage()
        exit(1)
    }
    idx += 1
}

let baseSoundsDir = resolveBaseSoundsDir()

if listPacks {
    let packs = availablePacks(in: baseSoundsDir)
    if packs.isEmpty {
        print("暂无可用音效包 (\(baseSoundsDir.path))")
    } else {
        let defaultName = packs.contains("hayyoth") ? "hayyoth" : packs[0]
        print("可用音效包 (\(baseSoundsDir.path)):")
        for p in packs {
            let suffix = (p == defaultName) ? " (default)" : ""
            print("  - \(p)\(suffix)")
        }
    }
    exit(0)
}

if packName != nil && customSoundsDir != nil {
    fputs("--pack 和 --sounds 不能同时使用。\n", stderr)
    exit(1)
}

if !enableKeys && !enableMouse && !testMode {
    fputs("Nothing to listen to (--no-key and --no-mouse both set).\n", stderr)
    exit(1)
}

let selected = resolvePack(packName: packName, customDir: customSoundsDir, baseDir: baseSoundsDir)
let player: SoundPlayer
do {
    player = try SoundPlayer(soundsDir: selected.dir, fallbackDir: selected.fallbackDir, volume: volume)
} catch {
    fputs("加载音效失败 (\(selected.dir.path)): \(error.localizedDescription)\n", stderr)
    exit(1)
}

if testMode {
    player.play("key_main")
    Thread.sleep(forTimeInterval: 0.22)
    player.play("mouse_down")
    Thread.sleep(forTimeInterval: 0.14)
    player.play("mouse_up")
    Thread.sleep(forTimeInterval: 0.15)
    print("音效测试完成 (音效包: \(selected.label))。")
    exit(0)
}

if !CGPreflightListenEventAccess() {
    CGRequestListenEventAccess()
    fputs("需要授予「输入监控 (Input Monitoring)」权限才能监听全局按键和点击。\n", stderr)
    fputs("请在「系统设置 -> 隐私与安全性 -> 输入监控」中勾选当前终端（或 key-echo），然后重新运行。\n", stderr)
    exit(1)
}

let monitor = KeyEchoMonitor(player: player, enableKeys: enableKeys, enableMouse: enableMouse)
guard monitor.start() else {
    fputs("无法创建全局事件监听，请检查「系统设置 -> 隐私与安全性 -> 输入监控」权限。\n", stderr)
    exit(1)
}

signal(SIGINT, SIG_IGN)
let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigintSource.setEventHandler {
    print("\nkey-echo 已停止。")
    exit(0)
}
sigintSource.resume()

print("key-echo 运行中 | 音效包: \(selected.label) | 音量: \(volume) | 按 Ctrl+C 退出")
CFRunLoopRun()
