# Windows 客户端开发

面向用户的说明见 [Windows 使用指南](../../docs/windows.md)。窗口使用 .NET 10 WPF 和 WebView2，页面、样式、图标、Leaflet 1.9.4 与许可证随应用分发。默认地图遵循 OpenStreetMap 的署名、用户代理、浏览器缓存和来源要求。客户端不向本机开放 HTTP 端口。

## 构建

在仓库根目录运行，需要 .NET 10 SDK、Python 3.12、uv、NuGet 和 PyPI 访问。Windows、macOS 均可构建 win-x64 包。确认已有 `dist/VRunHelper.apk`。如在 Mac 上从源码开始，先运行 `scripts/build_android.sh`，Windows 开发者可以从已验证的发行包中复制相同签名的助手到本机 dist 目录。发布 Windows 版不会改变 APK 或手机权限。

```sh
python scripts/build_windows.py
```

产物为 `dist/VRun-Windows-x64.zip` 和对应的 `.sha256`。脚本还原 Windows SDK 引用，发布自包含应用，校验 CPython 嵌入包摘要，通过 uv 为 CPython 3.12 下载 Windows x64 二进制包，并检查 ZIP 内容。离线构建时需要已有 NuGet 还原、uv 缓存和官方 CPython 嵌入包。

```sh
python scripts/build_windows.py --offline --python-zip python-3.12.10-embed-amd64.zip
```

直接在 Windows 从源码运行时，将 `VRUN_PYTHON` 设为已安装项目依赖的 Python 3.12 可执行文件的绝对路径，运行 `dotnet run --project app/VRun.Windows`。发行版优先使用内置 Python。Windows 专用依赖清单是运行依赖的解析快照，升级时需按 requirements.txt 的正式依赖范围重新解析，排除 pytest 等开发依赖。

## 数据流与故障处理

- WPF 只允许应用内的 index.html 作为主页面。界面使用本地脚本，访问网络仅供图像资源。JSON 文件导出交由 WPF 保存对话框，手机命令和本地命令分开处理。
- `Sidecar.cs` 通过重定向标准输入输出启动 `python -X utf8 -B -u -m vrun serve`。标准错误单独读取。Windows 主循环选择 Selector，管道通过工作线程读取。界面先发送 route.set，收到路线点数确认后才发送 run.prepare，等待 progress 的 prepared 回执才允许开始。
- 发送预置前，宿主在本地应用数据目录记录平台名。只有带完整设备快照的清理成功回执才能移除记录。正常退出等待确认，进程意外终止时，侧车收到 EOF 后尝试清理。若窗口和侧车同时意外终止，用户应在原设备上复核。
- 地图内置几何实现遵循 Python 的地球半径、坐标系换算和首点缩放约定。实际轨迹、噪声、ETA 和设备通信继续由 Python 负责。

## 验证

```sh
python -m pytest -q
npm install --no-save --package-lock=false playwright-core@1.56.1
node tests/windows_ui.cjs
```

运行界面测试前设置 `CHROME` 为 Chrome 或 Edge 的绝对路径，`VRUN_PYTHON` 为 Python 3.12 路径。测试使用临时 Chromium 配置、替身瓦片、真实本地页面和 Python 测试侧车，覆盖绘图视口、两种坐标系、裁剪、速度预估、设备切换和恢复清理。该测试不会调用真机。

Windows 主机验收时，完整解压到包含中文及空格的路径，关闭其他 VRun 实例后运行 `VRun\\Check.cmd test`。自检验证 Python、Windows 设备库导入和匿名管道，并启动 `VRun.exe --self-test` 验证 WPF、WebView2、侧车和 ETA 回显。自检模式禁止设备命令，不读取上次清理记录。正常退出码为 0。随后按 [Windows 使用指南](../../docs/windows.md) 单独验证 USB 驱动、连接、预置、移动、暂停、清理、断线和异常退出。

## iPhone 向导验收

完整解压后运行根目录的 `Start-iPhone.cmd test`。仅查询 Windows 服务和 WebView2 加载器，不访问手机、不安装组件。正常运行向导时，由内置 Python 检查依赖，按用户选择调用 WinGet 或打开官方页面。通过 USB 枚举、配对和开发者模式检查后以 `--iphone` 启动窗口，主程序自动发出一次设备状态查询。恢复清理和自检优先。

发布包可在 GitHub Actions 手动运行 Windows ZIP 验收，输入本仓库的 Release 标签和本地构建的 SHA-256。任务先核对摘要，再在 Windows 主机的中文路径中运行两个自检。真机连接需单独测试。
