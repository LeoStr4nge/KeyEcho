# key-echo

极简 macOS 全局按键音 & 鼠标点击音工具，单文件 Swift 实现，零第三方依赖。

## 音效来源

采用 Mechvibes 社区基于 [@hayyoth-org](https://www.youtube.com/watch?v=WLih6RtW_hE) 视频提取的音效包（拆分为标准 WAV 放入 `sounds/`）：
- **Hayyoth's keyboard**: `key_main.wav` / `key_punct.wav` / `key_space.wav` / `key_mod.wav`
- **Hayyoth's mouse**: `mouse_click.wav`

## 使用方法

编译并运行：

```bash
swiftc -O main.swift -o key-echo
./key-echo
```

常用参数：

```bash
./key-echo -v 0.7      # 调整音量 (0.0 - 1.0)
./key-echo --no-mouse  # 仅键盘音效
./key-echo --no-key    # 仅鼠标音效
./key-echo --test      # 播放测试音效后退出
```

## 权限说明

首次运行需要授予 **输入监控 (Input Monitoring)** 权限以监听全局按键与鼠标点击：
`系统设置 -> 隐私与安全性 -> 输入监控`，勾选你使用的终端（如 Terminal / iTerm2 / Ghostty / VS Code 等）或 `key-echo` 本身，然后重新运行即可。
