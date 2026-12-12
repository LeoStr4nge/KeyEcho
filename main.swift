import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import Foundation

final class SoundPlayer {
    private let engine = AVAudioEngine()
    private var nodes: [AVAudioPlayerNode] = []
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var nextNode = 0
    private let queue = DispatchQueue(label: "key_echo.audio", qos: .userInteractive)

    init(soundsDir: URL, volume: Float) throws {
        let names = ["key_main", "key_punct", "key_space", "key_mod", "mouse_click"]
        var format: AVAudioFormat?

        for name in names {
            let url = soundsDir.appendingPathComponent("\(name).wav")
            let file = try AVAudioFile(forReading: url)
            let frameCount = AVAudioFrameCount(file.length)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
                throw NSError(domain: "KeyEcho", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate buffer for \(name)"])
            }
            try file.read(into: buffer)
            buffers[name] = buffer
            if format == nil { format = file.processingFormat }
        }

        for _ in 0..<16 {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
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
            player.play("mouse_click")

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

func resolveSoundsDir() -> URL {
    let exeURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let besideExe = exeURL.deletingLastPathComponent().appendingPathComponent("sounds")
    if FileManager.default.fileExists(atPath: besideExe.path) {
        return besideExe
    }
    return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("sounds")
}

func printUsage() {
    print("""
    Usage: key-echo [options]
      -v, --volume <0.0-1.0>   Playback volume (default: 1.0)
      --no-mouse               Disable mouse click sounds
      --no-key                 Disable keyboard sounds
      --test                   Play a test key and mouse sound, then exit
      -h, --help               Show this help
    """)
}

var volume: Float = 1.0
var enableKeys = true
var enableMouse = true
var testMode = false

var idx = 1
let args = CommandLine.arguments
while idx < args.count {
    switch args[idx] {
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

if !enableKeys && !enableMouse && !testMode {
    fputs("Nothing to listen to (--no-key and --no-mouse both set).\n", stderr)
    exit(1)
}

let soundsDir = resolveSoundsDir()
let player: SoundPlayer
do {
    player = try SoundPlayer(soundsDir: soundsDir, volume: volume)
} catch {
    fputs("加载音效失败 (\(soundsDir.path)): \(error.localizedDescription)\n", stderr)
    exit(1)
}

if testMode {
    player.play("key_main")
    Thread.sleep(forTimeInterval: 0.22)
    player.play("mouse_click")
    Thread.sleep(forTimeInterval: 0.30)
    print("音效测试完成。")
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

print("key-echo 运行中 (Hayyoth 机械键盘 + 鼠标音效) | 音量: \(volume) | 按 Ctrl+C 退出")
CFRunLoopRun()
