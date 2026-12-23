# M720Lite

极轻量 macOS 原生蓝牙鼠标改键工具，专为 **Logitech M720 Triathlon** 打造，用不到 **1 MB** 的原生 Swift 应用替代约 **1.5 GB** 的 Logi Options+ 全家桶（含主程序、驱动安装器、`LogiPluginService` 及多个后台守护进程）。

<p align="center">
  <img src="Assets/AppIcon.png" alt="M720Lite Icon" width="128" />
</p>

![M720Lite Visual Configurator](Assets/ui-preview.png)

## 为什么做它

如果平时只需要给 M720 的几个按键自定义动作、保持顺手的指针速度，并不需要 Adobe 插件市场、云同步或动辄常驻五六个后台进程的 Electron 大礼包，M720Lite 直接通过 macOS 原生 `IOKit.hid` 走 **Logitech HID++ 2.0** 协议（`0x1B04` 按键接管、`0x2205` 指针速度、`0x2121` 原生滚轮、`0x1000` 实时电量、`0x1D4B` 休眠与多设备重连）把核心体验全部接管下来。

整个 `.app` 安装包（含多分辨率图标和可视化配置界面）仅约 **868 KB**；需要调更底层硬件参数时，面板内一键直达 [logiweb.pages.dev](https://logiweb.pages.dev) 即可。

## 主要功能

1. **可视化交互改键面板**：点击 M720 俯视图上的 6 个自定义按键（侧键后退、侧键前进、中键按下、滚轮左倾、滚轮右倾、拇指手势键），或开启「按键定位模式」直接按实体鼠标键选中，所见即所得修改动作并即时同步到鼠标。
2. **原生单键与单独修饰键录制**：不仅支持常规组合快捷键（如 `⌃⌘Space`、`⌘C`），还原生支持通过 `kCGEventFlagsChanged` 直接发送单独的 **右 Command (`右 ⌘`)**、左 Command、左/右 Option、Control、Shift（无需中转小工具即可直接触发豆包语音输入等单修饰键工具）。
3. **丰富动作类型**：支持打开任意 `.app`（原生应用选择器）、任意键盘单键/组合键、系统功能（区域截图到剪贴板、全屏截图到剪贴板、立即锁屏）以及单键恢复系统默认（不接管）。
4. **手感还原与硬件接管**：实时拖动调节 HID++ 指针速度（`0.40x–1.95x`）、反转滚轮、菜单栏实时电量显示、系统休眠唤醒及 Easy-Switch 切回本机自动重新接管。
5. **四步新手引导**：首次启动或权限未齐全时自动引导蓝牙连接、系统权限、停用冲突驱动与实体按键实测，随时可从顶部栏重新打开。
6. **外置界面热加载**：默认内置前端界面，同时支持优先读取 `~/.config/m720-lite/ui/index.html`，后续改 UI 无需重编译签名，不会触发 macOS 权限失效。

## 编译与安装

需要 macOS 13+（Apple Silicon / Xcode Command Line Tools）以及 `rsvg-convert`（可选，用于从 SVG 生成多分辨率 `.icns` 图标：`brew install librsvg`）。

```bash
git clone https://github.com/howoneai/m720-lite.git
cd m720-lite
bash build.sh
open /Applications/M720Lite.app --args --open-ui
```

`build.sh` 会自动生成多分辨率 `AppIcon.icns`、编译优化后的原生二进制并打包签名到 `/Applications/M720Lite.app`。

## 首次使用（四步新手引导）

1. **蓝牙连接 M720 Triathlon**：确认鼠标通过蓝牙直连 Mac，点击一下左键唤醒。
2. **开启两项 macOS 隐私权限**：在「系统设置 → 隐私与安全」中将 `/Applications/M720Lite.app` 分别拖入**「输入监控」**和**「设备控制和数据访问」**（旧版 macOS 称「辅助功能」）并打开开关；如重编译后列表中已有旧条目，先选中旧条目点左下角 `-` 删除再重新拖入，然后重启 `M720Lite`。
3. **停用 Logi Options+ 并开启自启**：退出或卸载原版 Logi Options+ 避免按键双触发，在引导页或菜单栏勾选「开机自动启动」。
4. **实测按键**：直接按一下鼠标侧键或中键，引导页实时回显即表示全部跑通。关掉窗口后程序会常驻顶部菜单栏运行。

## 配置与日志

- 配置文件：`~/.config/m720-lite/config.json`
- 可选外置前端覆盖：`~/.config/m720-lite/ui/index.html`
- 开机自启：`~/Library/LaunchAgents/com.yuyi.m720lite.plist`
- 运行日志：`/tmp/m720-lite.log`

## License

MIT
