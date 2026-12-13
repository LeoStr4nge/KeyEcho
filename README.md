# key-echo

极简 macOS 全局按键音 & 鼠标点击音工具，单文件 Swift 实现，零第三方依赖。

## 音效来源

默认内置 `hayyoth` 音效包，采用 Mechvibes 社区基于 [@hayyoth-org](https://www.youtube.com/watch?v=WLih6RtW_hE) 视频提取的音效（`sounds/hayyoth/`）：
- **Hayyoth's keyboard**: `key_main.wav` / `key_punct.wav` / `key_space.wav` / `key_mod.wav`
- **Hayyoth's mouse**: `mouse_down.wav`（按下） / `mouse_up.wav`（抬起）

## 使用方法

编译并运行：

```bash
swiftc -O main.swift -o key-echo
./key-echo
```

常用参数：

```bash
./key-echo -l                  # 查看可用音效包
./key-echo -p hayyoth          # 指定 sounds/ 下的音效包名称
./key-echo -s ~/Desktop/pack   # 从自定义目录加载音效
./key-echo -v 0.7              # 调整音量 (0.0 - 1.0)
./key-echo --no-mouse          # 仅键盘音效
./key-echo --no-key            # 仅鼠标音效
./key-echo --test              # 播放测试音效后退出
```

## 添加与切换音效包

1. 在 `sounds/` 下新建一个目录（例如 `sounds/creamy/`），放入音频文件（支持 `wav` / `mp3` / `m4a` / `caf` / `aiff` / `ogg`，任意采样率与声道数会自动转换）：
   - `key_main.*`（**必需**，字母/数字/主键，未提供其余按键音时也会自动回退到它）
   - `key_punct.*`（可选，标点键）
   - `key_space.*`（可选，空格与方向键）
   - `key_mod.*`（可选，修饰键、回车、退格等）
   - `mouse_down.*` / `mouse_up.*`（可选，鼠标按下与抬起；也兼容单文件 `mouse_click.*`，若都不存在则默认沿用 `hayyoth` 鼠标音效）
2. 运行 `./key-echo -p creamy` 即可切换。

## 权限说明

首次运行需要授予 **输入监控 (Input Monitoring)** 权限以监听全局按键与鼠标点击：
`系统设置 -> 隐私与安全性 -> 输入监控`，勾选你使用的终端（如 Terminal / iTerm2 / Ghostty / VS Code 等）或 `key-echo` 本身，然后重新运行即可。
