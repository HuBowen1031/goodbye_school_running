# VRun

**Windows x64 客户端**　[下载包使用说明、设备驱动和清理](docs/windows.md) · [构建与验收](app/VRun.Windows/README.md)

## macOS 客户端

用 macOS 上的 SwiftUI 和 MapKit 绘制路线，预览配速、预计用时和 GPS 噪声。在获授权的测试设备上，可以通过 USB 让 iPhone 或 Android 手机沿路线模拟移动。

**仅做离线计算时，可以拔掉手机。** 应用启动后会尝试连接上次选择的平台并清除上次残留的模拟位置。不要与其它定位模拟工具同时运行。预置起点就会改变手机的系统定位，可能影响地图、导航和其他应用。测试结束后请执行清理，并在手机地图中确认真实位置恢复。

## 第一次运行

当前构建面向 Apple 芯片的 Mac，最低系统为 macOS 26。应用内含 Python 侧车源码，仍需本机的 `vrun` conda 环境。从源码构建还需要 Swift 6.2 或更高版本及 macOS 26 或更高版本的 SDK。本次验证使用 macOS 27.3、Python 3.12.15、numpy 2.5.4、pymobiledevice3 11.27.2。

以下命令均在仓库根目录运行。已有 `vrun` 环境时跳过创建步骤。

```bash
# 首次创建。若 conda 已加入 PATH，也可以直接使用 conda。
"$HOME/miniconda3/bin/conda" env create -f environment.yml
```

```bash
PY="$(scripts/resolve_python.sh)"
"$PY" -c 'import numpy, pymobiledevice3, sys; print(sys.executable)'
export PYTHONPATH="$PWD/src"
"$PY" -m vrun estimate --speed 10 --distance 3000
```

默认参数下应看到配速 **6:00 /km**、纯运动 **18:00**、修正 ETA **18:09**。此命令不连接设备。

- 有本机发布包时，解压 `dist/VRun.zip`，双击 `VRun.app`。压缩包是本地构建产物，未加入 Git。应用使用本地临时签名，未做开发者证书签名或公证。
- 从源码构建时运行 `scripts/build_app.sh --no-open --archive`。默认产物为 `/tmp/vrun-dist/VRun.app` 和 `/tmp/vrun-dist/VRun.zip`。可将应用复制到其他目录。需要构建后立即打开时运行 `scripts/build_app.sh`。
- 应用只带运行所需的代码和脚本。修改 Swift 或 Python 代码后重新构建。用 `--debug` 生成调试版，`--out 目录` 改变输出位置。建议在非同步目录完成签名。

## 画路线和预览

**绘制前确认底图。** 江安校区截图左下角标有「高德地图」，保持默认的 **路线工具 → 高德底图（GCJ-02）** 即可。从 VRun 1.0.2 起，程序会把点击位置换算成 GPS 坐标，再将手机位置映射回底图，不能再手动平移一次。若使用 WGS-84 底图，请在画第一个点前选择 **原始坐标（WGS-84）**。已有路线时坐标选项锁定，切换前需清空路线。

默认模式沿用项目的经纬度范围判断，范围以外不换算。范围内也可能包含其他地区，程序无法根据图商标志自动识别底图。设置仅本次启动有效。

1. 点击地图左上角的 **绘制路线**，每次单击添加一个顶点。绿圈标示起点。设备没有报告位置时，第一次点击就是起点。应用无法读取手机真实 GPS，设备位置来源是上一次成功注入的坐标。
2. 加点、撤销和收笔都保留当前比例尺和地图中心。用撤销按钮或 ⌘Z 移除最后一个点。按 Esc 或点 **完成绘制** 收笔，拖动地图后可重新点 **绘制路线** 续画。想查看整条路线时，点击准星 **显示全程**。
3. 距离快选的单位为公里，自定义框的单位为米。在窗口右上角的 **路线工具** 中，可用路线长度预览、固定起点缩放整条路线、按目标距离裁剪尾段或清空路线。缩放会改变路线覆盖范围，请在地图上核对。
4. 调整速度、采样率和噪声，观察侧栏。未连手机时照常使用。拖动侧栏分隔线可以调宽，标题栏左侧按钮可以收起侧栏。点 **规则预览** 查看逐条结果，点侧栏底部的 **运行日志** 或按 ⌘L 展开日志。

| 设置 | 含义 |
| --- | --- |
| 速度 | 6.0–17.0 km/h，步长 0.1。默认配速轴，每格的配速变化相同。可切换为速度轴 |
| 目标距离 | 默认 3,000 米。**预置按图上实际路线运行**，会把实际长度同步到面板。需要精确里程时请先缩放或裁剪 |
| 采样率 | 0.5 / 1 / 2 / 5 Hz。默认 1 Hz。用相邻坐标差估算速度时，较短的采样间隔会放大定位误差 |
| 噪声 | 关、真实、严苛，控制位置漂移与抖动。关闭位置噪声后，速度剖面仍有起步和自然波动 |
| 预计用时 | 拖动时本地估算，参数稳定 250 毫秒后由 Python 积分校验。差值超过 1 秒会提示。纯运动时间只计距离除以速度 |
| 色带 | 绿色满足 2σ 约束，橙色仅满足 1σ，红色表示可能越界。无绿色区间时会明确提示。这里按相邻采样差分估算，实际应用可能采用平滑算法 |
| R1–R5 | 依次检查距离 ≥3 km、距离 ≤15 km、速度 ≥6 km/h、速度 ≤17 km/h、时长 ≤2 小时。结果供测试对照，不能保证第三方应用据此判定 |

## 真机会话

### Android（实验支持）

VRun 1.1.0 通过 ADB 和手机上的「VRun 助手」模拟系统 GPS，最低 Android 9。使用 Android [测试位置接口](https://developer.android.com/reference/android/location/LocationManager#addTestProvider(java.lang.String,%20android.location.provider.ProviderProperties))，系统保留模拟位置标记。使用网络定位、自有融合服务或拒绝模拟位置的应用可能显示不同结果。

1. 在 Mac 安装 Android SDK Platform-Tools。程序从 `VRUN_ADB`、PATH、Android SDK 环境变量和 `~/Library/Android/sdk` 查找 adb。只连接一台 USB 测试手机，打开系统定位、开发者选项及 USB 调试，允许这台 Mac。
2. 在左栏选择 **Android**，首次使用点 **安装助手** 并在手机上确认安装。该操作仅安装或更新并打开助手。已安装可跳过。
3. 在手机的[开发者选项](https://developer.android.com/studio/debug/dev-options#debugging)里把「选择模拟位置信息应用」设为 **VRun 助手**。回到助手，点 **启动 USB 服务**。在 Mac 点 **刷新**。后续绘图和会话与 iPhone 相同。
4. 运行前先核对一个已知地标。切换平台前请先清理。若 USB 断开或助手被系统挂起，请回到手机上的助手点 **停止并清理**。权限被撤销时，先恢复授权再打开助手。确认地图已获得新定位后，再关闭模拟位置授权或卸载助手。

V2046A 上已验证 Android 11 前台短程移动。后台和 USB 连接曾中断，建议先保持助手在前台测试。系统可能缓存旧位置。详见 [F30](docs/findings.md#f30-android-usb-真机验证)。

从源码打包时，先用 `scripts/build_android.sh` 生成本机调试签名的 `dist/VRunHelper.apk`，再运行 `scripts/build_app.sh --no-open --archive`。需要 JDK、Android SDK Platform 35 和 Build Tools 35.0.0。构建脚本默认使用 Android Studio 自带的 JDK 和本机 Android 调试签名，更新时保留同一签名并增加 versionCode。已有 APK 时会自动打入 Mac 应用。

### iPhone

连接一台获授权的测试 iPhone，解锁、信任此电脑，并按设备要求开启开发者模式。测试期间保持连接。环境和设备接入记录见 [设备预检](docs/preflight.md)。

### 两个平台共用的步骤

1. 点左上角 **刷新**。确认设备显示已连接，绘制至少两个点且长度超过 10 米的路线。
2. 点 **预置起点**，核对手机地图上的位置。静置约 15 秒后，地图下方显示「已预置」才可点 **开始**。预置、运行和暂停期间，路线与参数锁定。
3. 观察地图上的橙色标记和下方的进度、用时、配速和速度。收起侧栏也能暂停、停止或紧急清理。真机按真实时间推进。暂停时冻结进度，继续后不补跑暂停的时间。
4. **停止**或自然到达终点会保留最后的模拟位置，方便核对。**紧急清理**会停止推进并请求清除模拟位置。请等清理回执，再用手机地图核实。

本次在 iPhone 17 Pro 上用 Core Location 探针完成了约 160 米的直线测试，含暂停、继续和清理。[验收记录](docs/findings.md#f28-真机短程测试与建连超时)说明了测量方式和结果。首次建立 USB 隧道可能超过 10 秒，检测期间无需反复刷新。

### iPhone 位置未恢复

保持 USB 连接，解锁后点 **紧急清理**。若界面异常或显示「清理未确认」，先结束正在运行的测试，再执行以下命令。

```bash
scripts/panic-clear.sh
```

如果只保留了应用，可运行 `VRun.app/Contents/Resources/repo/scripts/panic-clear.sh`。退出码 0 表示清除指令已发出。若失败，请重连、解锁并重试。程序无法通过读取真实 GPS 验证手机是否已经恢复，确认后再使用导航。侧车自身被强杀、设备断线或电脑断电时，自动清理可能无法执行。

## 离线命令行工具

在新的终端窗口先重新设置 `PY` 和 `PYTHONPATH`。下列示例只做本地计算，输出放在已被 Git 忽略的 `logs/` 目录。CSV、GPX、HTML 和 JSON 可能包含精确位置，请妥善保存。

```bash
PY="$(scripts/resolve_python.sh)"
export PYTHONPATH="$PWD/src"
mkdir -p logs
"$PY" -m vrun simulate --distance 3000 --speed 10 --seed 0 --csv logs/demo.csv
"$PY" -m vrun gpx --distance 3000 --speed 10 --seed 0 --out logs/demo.gpx
"$PY" scripts/offset_editor.py --csv logs/demo.csv --no-ref
"$PY" -m vrun geo-check --lat 30.5554 --lon 103.9907 --system wgs84
"$PY" -m vrun soak --dry-run --to-end --center 30.5554,103.9907 --diameter 30
```

- 轨迹编辑器会生成独立的 `logs/demo_editor.html`。用浏览器打开、拖动点位，再导出新 CSV。可用 `--route 路线.json` 代替 `--no-ref`，拟合并对比参考路径。
- `simulate` 和 `gpx` 支持 `--route`。路线 JSON 示例为 `{"version":1,"points":[[30.5554,103.9907],[30.5564,103.9917]]}`，坐标顺序为 WGS-84 纬度、经度。省略 `--distance` 时保留文件中的路线长度。
- 圈模式的 `--diameter` 单位为米，`--laps` 指定圈数，`--smooth` 设置平滑窗口秒数。`--coord-system` 可选 `wgs84`、`gcj02`、`bd09`。**去掉 `--dry-run` 将进入真机测试**，请先核实设备和坐标。
- 独立 CLI 的设备命令仍用于 iPhone。Android 通过主程序和侧车连接。`device-status` 会探测设备。`panic-clear` 会清除模拟位置。各命令可加 `--help` 查看选项。

## 架构和通信

应用通过 `scripts/resolve_python.sh` 解析解释器，启动 `python -m vrun serve`。两端经标准输入输出交换 UTF-8 JSON Lines，一行一个对象，参数均在顶层。标准错误用于诊断。离线预览示例可直接通过管道验证。

```bash
printf '%s\n' '{"command":"estimate","speed":12,"distance":5000,"noise":"off","sample_rate":2}' \
  | PYTHONPATH=src "$PY" -m vrun serve
```

Swift 负责画图、输入和即时预览。Python 的 `estimate` 与 `engine` 共用速度剖面。`ipc` 分发命令，`session` 管理预置、暂停和停止，`device` 封装 USB、隧道与 DVT，`safety` 负责清理。预置时即安装清理保护。GUI 的管道断开时，侧车会尝试停止引擎并清除模拟位置。

完整协议见 [工程说明 §4.2](works.md#42-通信协议json-lines一行一条)，模块职责见 [文件清单](docs/file-manifest.md)，验收记录和已知偏差见 [实测记录](docs/findings.md)。

## 测试和排查

```bash
"$(scripts/resolve_python.sh)" -m pytest -q
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift test --package-path app/VRun --scratch-path /tmp/vrun-swift
```

Swift 集成测试会打开短暂的 MapKit 测试窗口并启动本机 Python。设备由测试替身提供。离线测试无法确认真实手机上的地图表现。

| 现象 | 操作 |
| --- | --- |
| 侧车无法启动 | 运行 `VRUN_RESOLVE_VERBOSE=1 scripts/resolve_python.sh`。确认环境名和依赖，必要时用 `VRUN_PYTHON` 指定解释器绝对路径，或用 `VRUN_ENV_NAME` 指定环境名 |
| 设备未检测到或通道关闭 | 检查数据线、解锁状态、信任和开发者模式，再点刷新。若上一轮已开始，先清理定位。必要时重开应用建立新隧道 |
| 起点偏移数百米 | 先确认「路线工具」的底图坐标选择，旧版画的路线请重新选点。外部坐标可用 `geo-check` 检查，确保纬度在前 |
| 签名报 Finder 信息或资源叉错误 | 采用脚本默认的 `/tmp` 构建位置，避免从 iCloud 同步目录组装和签名 |
| 用时或距离存在差异 | 检查面板上的路线实际长度、噪声和采样率。真实设备受通信延迟影响，地图应用也可能另行平滑坐标 |

许可证见 [GNU GPL v3](LICENSE)。
