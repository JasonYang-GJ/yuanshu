<p align="center"><img src="assets/branding/yuanshu-icon.png" width="104" alt="元枢图标"></p>

# 元枢 Yuanshu (macOS Edition)

**原生 macOS (Apple Silicon) Skydive 风格 AI 桌面超级助手：实时看屏对话、屏幕画框指路、可控电脑操作与即时人工接管。**

A native Swift 6 macOS AI desktop super-assistant inspired by Skydive — combining a floating Dynamic Island, full-screen click-through overlay annotations, ScreenCaptureKit live frame streaming, Accessibility-assisted computer use, real-time bidirectional voice, and risk-tiered guardrails.

> **开源协议**：采用 [MIT License](LICENSE) 开源。当前默认展示原生 macOS 版（`macos/yuanshu-v2` 分支）；历史 Windows V0.8.0（.NET / WPF）代码完整归档保留在 `main` 分支。

---

## 界面预览

### 顶部灵动岛 + 实时操控与虚拟 AI 光标
执行电脑任务时，顶部刘海下常驻轻巧灵动岛，屏幕上以全屏透明鼠标穿透层实时标出点击目标、虚拟光标与当前意图，随时按 **`Esc` 或移动鼠标** 即可瞬间刹停接管：

![元枢 macOS 灵动岛与实时执行界面](assets/screenshots/hero-execute.png)

### 自动画框指路 & 高风险操作拦截
无需手动切换模式：询问按钮位置时自动在屏幕上画框指箭头（不动鼠标）；遇到发送消息、删除文件、付款、密码等高风险动作时强制暂停等待确认：

![自动指路与高风险保护确认](assets/screenshots/guide-and-guardrails.png)

### 原生 macOS 设置页（Keychain 加密存 Key + 权限引导）
支持 Claude / Google Gemini / OpenAI / 阿里云千问 / DeepSeek，内置连接测试、实时语音配置与开机自启开关：

<p align="center"><img src="assets/screenshots/settings.png" width="460" alt="元枢 macOS 设置页"></p>

---

## 核心特性

- **原生轻量化（Swift 6 + AppKit / SwiftUI）**：无 Electron、无重型运行时，编译快、常驻顶部刘海下方，支持 `Option + Space` 全局一键呼出并自动归还焦点。
- **全自动意图识别（无手动模式切换）**：只需自然开口说话或打字：
  - 聊屏幕内容/问答 → 直接语音或文字秒回；
  - 问“某个按钮/设置在哪里” → 在透明鼠标穿透 Overlay 上画呼吸发光框与指向箭头，**不动真实鼠标**；
  - 让它“帮我打开/操作/搜索/记录” → 直接操控键鼠完成任务，并实时显示虚拟 AI 光标与意图气泡。
- **实时双向语音对话**：内置原生 `AVAudioEngine` + WebSocket 客户端，支持 **Gemini Live** 与 **OpenAI Realtime**，支持边看屏幕边聊、实时音频波形显示、随时插话打断与语音直接下达桌面任务。
- **高速混合 Computer Use**：
  - `ScreenCaptureKit`（`SCStream`）持续帧缓冲 + 多显示器自动跟随 + 内存 JPEG 压缩（画面永不落盘）；
  - 原生 **Anthropic Claude Computer Use**（带 Prompt Caching）+ 统一兼容 **Google Gemini / OpenAI / 阿里云千问 / DeepSeek**；
  - 结合 macOS `AXUIElement` 控件树感知 + 本地快路径（应用中文别名直启、直开网页、剪贴板读写、快捷指令），减少无效看图步数。
- **分级安全护栏 & 瞬间人工接管**：
  - 点击、输入、滚动、导航等低风险步骤自动流畅连跑；
  - 发送消息/邮件、删除文件、付款下单、密码/安全设置等高风险步骤**强制暂停等待可见确认**；
  - 执行途中**按 `Esc` 或物理移动鼠标**立刻刹停并交还控制权。
- **隐私安全**：所有 API Key 仅存在本机 **macOS Keychain**，屏幕截图仅驻留内存、不写磁盘、不进日志。

---

## 环境要求

- Apple Silicon Mac（`arm64`），macOS 14.0 及以上
- Apple Command Line Tools（Swift 6）或 Xcode
- 任一支持的模型 API Key（例如免费的 [Google AI Studio Gemini API Key](https://aistudio.google.com/apikey)、Anthropic Claude、OpenAI 或阿里云千问）

---

## 快速开始

```bash
# 1. 克隆仓库
git clone https://github.com/JasonYang-GJ/yuanshu.git
cd yuanshu

# 2. 运行全部单元测试（当前 76/76 通过）
./scripts/test-mac.sh

# 3. 编译并正式安装到 /Applications/元枢.app 并启动
./scripts/install-mac.sh
```

> **开发自签名提示**：如本机无苹果开发者证书，每次重新编译会变更 ad-hoc 签名并可能导致系统权限失效。可先运行一次 `./scripts/create-signing-cert.sh` 在本机创建本地代码签名证书，后续更新重装即可保留权限。

首次启动后，在自动弹出的设置窗口中：
1. 选择模型服务商并填入 API Key（点击「测试连接」验证）；
2. 在「系统设置 → 隐私与安全性」中授予 **屏幕录制**、**辅助功能** 和 **麦克风** 权限；
3. 按 `Option + 空格` 打字，或点击顶部胶囊右侧的麦克风图标直接开口使用。

---

## 项目结构

```text
.
├── Sources/
│   ├── YuanshuCore/           # 核心引擎（无 UI 依赖，可独立单测）
│   │   ├── Agent/             # 动作模型、Claude/OpenAI 兼容规划、快捷命令、分级护栏、主循环
│   │   ├── System/            # ScreenCaptureKit 捕获、CGEvent 键鼠、AX 控件树、接管监听、Keychain
│   │   └── Voice/             # AVAudioEngine 采音播报、VAD/防回声、Gemini Live / OpenAI Realtime
│   └── YuanshuApp/            # macOS 原生界面（灵动岛 NSPanel、透明 Overlay、设置窗、菜单栏）
├── Tests/YuanshuCoreTests/    # 76 项核心单元测试
├── scripts/                   # build-mac.sh / test-mac.sh / run-mac.sh / install-mac.sh / create-signing-cert.sh
├── assets/branding/           # 应用图标素材
└── docs/MACOS_ARCHITECTURE.md # macOS 架构说明
```

---

## 开源许可

本项目采用 [MIT License](LICENSE) 开源，欢迎自由使用、修改与二次开发。
