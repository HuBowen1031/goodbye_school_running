# VRun 1.1.0 · Windows x64

## iPhone 快速启动

1. 在 Windows x64 上将整个 ZIP 解压到本地短路径，例如 `C:\VRunTest`。只连接一台 iPhone，解锁后双击根目录的 **Start-iPhone.cmd**。使用便携版即可，无需先安装 VRun。
2. 向导检查 WebView2 和 Apple Mobile Device Service。已有 iTunes 且服务正常就直接使用。新电脑缺组件时，输入 `y` 确认通过 WinGet 安装，按提示阅读并确认协议。也可以手动安装 [Apple 设备](https://apps.microsoft.com/detail/9np83lwlpz9k) 和 [WebView2 Evergreen](https://developer.microsoft.com/microsoft-edge/webview2/#download-section)。装好后如果服务没有启动，先打开一次「Apple 设备」，按提示重启或在 Windows 服务中启动。USB 无法识别时可参考 [Apple 排查步骤](https://support.apple.com/zh-cn/108643)。
3. 用支持数据传输的 USB 线连接，手机上确认「信任」并输入密码。需要 iOS 17.4 或更高版本。在「设置 → 隐私与安全性」中打开开发者模式，按提示重启、解锁并再次确认。找不到开关时，可让向导请求显示该选项。向导不会替你打开开发者模式。
4. 通过检查后向导打开 VRun 并自动连接 iPhone。若上次清理未确认，优先恢复上次平台。只有点击「预置起点」才会开始模拟。结束后请点击「紧急清理」再拔线。

这是联网引导包。系统驱动和 WebView2 通过官方渠道安装，包内不含 Apple 安装程序。已有组件可直接复用。无需单独安装 Python、.NET、Wintun 或启动隧道服务。若已配对且隧道成功，但手机未提供开发服务，可能还需通过 Xcode 准备设备和开发者磁盘映像（DDI）。向导不会下载或挂载手机系统映像。

## 常规启动和可选安装

请将整个 ZIP 解压到本机较短的路径，例如 `C:\VRunTest`。双击其中的 `VRun\VRun.exe`。保留同目录下的运行库、网页和助手。也可以双击根目录的 `Install.cmd`，复制到当前用户的 `%LOCALAPPDATA%\Programs\VRun`，并添加开始菜单快捷方式。更新前请退出程序。卸载时删除安装目录和开始菜单中的 VRun 快捷方式即可。

- 包内有 .NET 10、Python 3.12、Windows x64 依赖、Leaflet 和 VRun 助手 APK。无需安装开发工具。程序未做代码签名。
- 主窗口依赖 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。打不开窗口时请先检查运行时，退出 VRun 后运行 `VRun\Check.cmd`，查看解释器、设备库、中文管道和预估计算是否正常。自检会短暂打开主窗口，核对 WebView2 与侧车的双向通信，不会加载网络地图或访问手机。
- 直接运行 VRun.exe 时不自动连接设备。可离线计算、导入和编辑路线。默认地图需要联网，访问的区域会发送至底图服务。应用数据及 WebView2 缓存位于 `%LOCALAPPDATA%\VRun`。

## 绘图与预览

1. 在 **坐标** 中输入纬度、经度，选择 GPS 或高德坐标。可跳转查看或直接加点。默认底图使用 WGS-84。输入高德坐标时只转换一次，无需人工补偿。
2. 点击 **绘制路线**，单击加点、拖动平移、滚轮缩放。Ctrl+Z 撤销，Esc 收笔。连续加点不会自动缩放。准星显示全程，绿点标记起点，橙点标记实时位置。
3. **路线工具** 支持以首点为锚缩放、裁剪、闭合、反向、导入和保存。路线文件是 UTF-8 JSON，例如 `{"version":1,"points":[[30,104],[30.001,104]]}`。坐标单位为度，顺序为纬度、经度，使用 WGS-84。最多 5000 点。
4. 速度和配速使用同一目标值。设置目标距离可以预估用时。预置时按图上实际长度执行，需改变长度时先在路线工具中缩放或裁剪。预置路线长度应大于 10 米，最多 100 公里。

## 连接测试手机

只连接一台获授权的测试设备。预置会改变手机系统定位，可能影响导航等其他应用。

**Android 9 或更高版本**

- 从 [Google 官方网站](https://developer.android.com/tools/releases/platform-tools) 获取 Windows Platform-Tools。可将整个 `platform-tools` 文件夹放在 `VRun.exe` 旁，或使用已安装的 Android SDK、PATH、环境变量 `VRUN_ADB`。如 Windows 未识别设备，请检查 [OEM USB 驱动](https://developer.android.com/studio/run/oem-usb)。
- 打开系统定位、USB 调试，在手机上授权电脑。选 Android，点 **安装助手** 并在手机上确认。已装助手可直接使用。在开发者选项里选择 VRun 助手作为模拟位置应用，回助手点 **启动 USB 服务**，再在电脑点 **刷新**。系统会保留模拟位置标记。
- 部分手机在后台会暂停助手。建议先保持助手在前台测试。断线或清理失败时回手机助手点 **停止并清理**。若授权被撤销，先恢复授权再打开助手。

**iPhone**

首次测试见上方快速启动。直接运行主程序时请在界面选择 iPhone，点 **刷新**。首次隧道建立可能需要等待，错误详情见运行日志。

## 运行和退出

点 **预置起点** 并在手机核对位置。静置约 15 秒后可开始。支持暂停、继续、停止。停止和自然结束都会保留最后一个点，点 **紧急清理** 后再换设备或拔线。请在手机上确认已收到真实定位，地图可能缓存最后样本。

窗口关闭时会请求清理并等待确认。若未确认，重启将锁定到上次的平台，请连接原手机并点紧急清理。iPhone 也可在关闭主程序后通过 `VRun\Clear-iPhone.cmd` 单独清理。该脚本仅适用于 iPhone。Android 请用手机助手清理。

## 地图选项

默认使用 [OpenStreetMap](https://www.openstreetmap.org/copyright) 在线地图，按 [瓦片使用规则](https://operations.osmfoundation.org/policies/tiles/) 显示署名并使用浏览器缓存。离线或网络不可达时可手动输入坐标或导入路线。如有获授权的 HTTPS XYZ 底图，可以在启动前设置三个环境变量。

| 环境变量 | 含义 |
| --- | --- |
| VRUN_TILE_URL | 服务商提供的 HTTPS 模板，包含 `{z}`、`{x}`、`{y}` |
| VRUN_TILE_ATTRIBUTION | 服务商要求的署名文字。缺少署名时使用默认地图 |
| VRUN_TILE_CRS | 仅 GCJ-02 底图填写 `gcj02`，其他默认 `wgs84` |

程序只在地图交互边界进行坐标换算。坐标输入框的来源选项独立于底图设置。
