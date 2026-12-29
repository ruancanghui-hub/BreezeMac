# 构建、测试与排障

[返回项目首页](../README.md) · [使用指南](USER_GUIDE.md)

## 构建环境

项目使用 Swift Package Manager。部署目标为 macOS 14，构建工具和部署目标是两个独立条件。已在 Apple 芯片、macOS 26.6、Xcode 26.6、Swift 6.3.3 上验证编译。没有第三方 Swift 包依赖。ClamAV 和 Homebrew 属于可选的运行时工具。

在终端确认当前工具链能找到 Xcode 和 macOS SDK。

```bash
xcode-select -p
xcodebuild -version
xcrun --sdk macosx --show-sdk-path
swift --version
```

## 从干净目录构建

使用随附的 2.4.0 源码压缩包时，进入解压后的工程根目录，从第三行构建命令开始。以下前两行会获取 GitHub 默认分支，具体版本以该分支的 Info.plist 为准。

```bash
git clone https://github.com/ruancanghui-hub/BreezeMac.git
cd BreezeMac
./script/build_and_run.sh --build
codesign --verify --deep --strict --verbose=2 dist/BreezeMac.app
open dist/BreezeMac.app
```

默认构建当前 Mac 架构的二进制。打包脚本会将 [Info.plist](../Artwork/Info.plist)、[羽毛主视觉](../Artwork/Feather.png) 和由 [Icon.swift](../script/Icon.swift) 生成的图标装入应用包，再使用本地临时签名。签名校验用于核对包的完整性，当前版本未经 Developer ID 签名和 Apple 公证。

| 在仓库根目录运行 | 结果 |
| --- | --- |
| `./script/build_and_run.sh` | 编译、打包发布版并打开 |
| `./script/build_and_run.sh --build` | 仅生成 `dist/BreezeMac.app`，不启动图形界面 |
| `./script/build_and_run.sh --debug` | 生成并打开 `.build/BreezeMac-Debug.app` |
| `./script/build_and_run.sh --verify` | 打开发布版后检查进程，需可用的桌面会话 |
| `./script/preview.sh` | 将独立渲染的界面保存到 `.build/preview/` |
| `./script/preview.sh --performance` | 原生界面检查，验证采样、取消、复测及启动项页面，输出到 `.build/preview/` |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --performance-audit` | 只读列出高占用应用、后台进程、相关启动标识及配置摘要。输出含名称，分享前需脱敏 |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --diagnose` | 只读采样三段整机负载，不访问应用列表或发送 Apple 事件 |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --link-traffic` | 只读采样约 2.4 秒，输出本机网卡平均接收和发送速率（Mbps）及新增错误数。不发起外网请求。计数不可用或不稳定时返回 2 |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --vpn-check` | 只读查询运行中的 Clash Verge，输出模式、TUN 开关和可比较手动组数量。不会输出节点名、变更节点或发起外网检测。不可用时返回 2 |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --network-check` | 向 Apple 与 Microsoft 发起 3 轮 HTTPS HEAD，输出只读摘要。返回码 0 表示全部成功，2 表示请求未全部成功，1 表示被中断。不会发起满载测速或维护操作 |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --developer-audit "$HOME/Documents/work"` | 工作区只读估算，可替换成其他本地目录的绝对路径。0 表示读完，2 表示覆盖不完整，1 表示参数错误。无移动命令 |
| `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --audit` | 在终端执行只读快速扫描并输出汇总 |

开发时可在 Xcode 打开 [Package.swift](../Package.swift)。需要验证应用图标、配图、权限说明和 Apple 事件时，请用打包脚本生成的应用包。

## 测试

在已审阅并信任项目源码的前提下执行以下命令。脚本把编译缓存放在当前工程的 `.build` 目录中。只运行默认 SwiftPM 测试也可以使用 `swift test`。

```bash
source script/environment.sh
swift test --disable-sandbox
```

| 测试集 | 主要覆盖范围 |
| --- | --- |
| [DiskLensTests](../Tests/BreezeCoreTests/DiskLensTests.swift) | 分配块、稀疏镜像、硬链接、排除项、排序和取消 |
| [AppRemovalTests](../Tests/BreezeCoreTests/AppRemovalTests.swift) | 沙盒目录、同标识副本、启动命令、应用本体与放回顺序 |
| [TargetedCacheTests](../Tests/BreezeCoreTests/TargetedCacheTests.swift) | 位置与格式、保留期、深层篡改、活动复核、移动及放回 |
| [SafeCacheTests](../Tests/BreezeCoreTests/SafeCacheTests.swift) | 缓存格式、时间、打开的文件与索引、运行的助手、工程和排除项 |
| [CareFlowTests](../Tests/BreezeCoreTests/CareFlowTests.swift) | 临时废纸篓、会话与批次隔离、放回、改写或正在读取的文件、闲时条件 |
| [CacheManifestTests](../Tests/BreezeCoreTests/CacheManifestTests.swift) | 目录树变更、深度限制、符号链接、硬链接、取消和特殊节点 |
| [CareAssessmentTests](../Tests/BreezeCoreTests/CareAssessmentTests.swift) | 换页持续性、网络信号、两段流量与近期测速、缺失读数 |
| [IdleAppSelectionTests](../Tests/BreezeCoreTests/IdleAppSelectionTests.swift) | 后台观察、进程重启、应用清单、低 CPU 与内存门槛 |
| [DeveloperWorkspaceTests](../Tests/BreezeCoreTests/DeveloperWorkspaceTests.swift) | 允许的调试目录结构、项目活动、最新两组、工作树和 Git 跟踪 |
| [DeveloperMoveTests](../Tests/BreezeCoreTests/DeveloperMoveTests.swift) | 隔离移动、晚到修改、中断、重启核对、同名冲突与趋势 |
| [DeveloperProtectionTests](../Tests/BreezeCoreTests/DeveloperProtectionTests.swift) | 跨入口项目保护、日志写入、目录深层变化与共享依赖 |
| [DeveloperDiagnosticsTests](../Tests/BreezeCoreTests/DeveloperDiagnosticsTests.swift) | 轮替和提醒、设备运行时去重、构建分组及首次重建 |
| [CleanupTests](../Tests/BreezeCoreTests/CleanupTests.swift) | 缓存与日志建议、排除项、开发目录保护、30 天筛选、取消 |
| [ClutterTests](../Tests/BreezeCoreTests/ClutterTests.swift) | 重复内容、链接、图片特征、云端只读、占用归类和中途变化 |
| [TrashTests](../Tests/BreezeCoreTests/TrashTests.swift) | 临时模拟废纸篓、保留原件、身份替换、恢复冲突、运行中应用和浏览器记录保护 |
| [SpeedDiagnosisTests](../Tests/BreezeCoreTests/SpeedDiagnosisTests.swift) | 峰值与持续繁忙、压力读数、换页缺失和溢出 |
| [LoadHistoryTests](../Tests/BreezeCoreTests/LoadHistoryTests.swift) | 异常时段归并、过期清理、时钟跳变与计数重置 |
| [TabPlanTests](../Tests/BreezeCoreTests/TabPlanTests.swift) | 暂存资格、原件保留、标签切换和重排 |
| [NetworkBoostTests](../Tests/BreezeCoreTests/NetworkBoostTests.swift) | 场景阈值、测速换算和过期、退出条件、按站点验证变化 |
| [NetworkLinkTests](../Tests/BreezeCoreTests/NetworkLinkTests.swift) | 无线信号、噪声、计费网络、断网及缺失读数 |
| [WebCheckTests](../Tests/BreezeCoreTests/WebCheckTests.swift) | 网页计时、取消、代理、路径变化和 DNS 刷新条件 |
| [TrafficSampleTests](../Tests/BreezeCoreTests/TrafficSampleTests.swift) | 流量解析、进程与子进程归属、计数器减少 |
| [VergeClientTests](../Tests/BreezeCoreTests/VergeClientTests.swift) | 本机接口、策略组筛选、名称编码、错误处理 |
| [RouteTrialTests](../Tests/BreezeCoreTests/RouteTrialTests.swift) | 两站波动、缺样、候选排序和推荐门槛 |
| [RouteOptimizerTests](../Tests/BreezeCoreTests/RouteOptimizerTests.swift) | 无写入比较、实际路径复核、超时和手动切换保护、恢复原节点 |
| [LinkTrafficTests](../Tests/BreezeCoreTests/LinkTrafficTests.swift) | 网卡筛选、隧道去重、计数回退和接口变化 |
| [QuickVerificationTests](../Tests/BreezeCoreTests/QuickVerificationTests.swift) | 线路授权范围、下载前后验证、热点限制与失败恢复 |
| [LoadedQualityTests](../Tests/BreezeCoreTests/LoadedQualityTests.swift) | 满载结果解析、单位换算、本地测试子进程超时与取消 |

2.4.0 的 254 项测试在本地通过。构建清理覆盖识别、进程检查、目录校验与删除、批次选择和取消。用 `./script/preview.sh --build-cache` 运行隔离的界面流程。用 `./dist/BreezeMac.app/Contents/MacOS/BreezeMac --build-cache-audit "$HOME/Documents/work"` 检查本机工作区，只输出分类统计，不执行删除。

独立界面检查覆盖十一个主页面、结果列表、空间图表和深色小窗口。预览可能展示本机应用名称、路径与设备统计，请勿直接将预览目录上传到公开仓库。

完整的桌面验收还需要在正常登录的 Mac 上检查启动及权限交互。可以先在个人目录创建测试文件夹，放入两个内容相同的临时文件，通过「文件整理 → 重复文件」检查原件锁定。只对自己新建的副本测试放回流程，避免用工作资料做删除测试。浏览器、邮件授权、商店更新及管理员维护需要分别验证。

## 存储功能验证

运行 `./script/preview.sh --storage` 检查首页、卸载清单、空间矩形树图、应用跳转、定向筛选与批次放回。预览使用独立的临时主目录和模拟废纸篓，模拟应用只在预览编译时启用。真实磁盘可用 `--disk-audit` 做只读分类统计，`--targeted-audit` 输出按来源汇总的 7 天定向扫描结果。

DiskLens 使用批量元数据遍历，按卷内文件编号去重，限制下钻深度与每层结果数量。TargetedCacheService 负责缓存格式检查，TrashService 在移动前复核活跃应用、打开的文件和变化。定向清理的 targetedID 和卸载的 uninstallID 只用于历史筛选。用户启动项复原额外依赖本次进程内记录的程序和配置身份，不能单凭日志恢复启动项。两类操作都不进入永久删除流程。

## 界面检查

从项目根目录运行 `./script/preview.sh` 可用独立的 NSHostingView 渲染浅色、深色和较窄窗口。检查 `.build/preview` 目录。窗口以无边框方式离屏渲染，真实窗口的系统按钮和玻璃折射效果需在登录桌面后查看。新增快捷键包括 ⌘K、⌃⌘S、⌘[ 与 ⌘]，使用时还应检查弹出搜索、列表焦点及键盘导航。

## 省心清理的执行与验证

- 运行 `./script/preview.sh --care` 只检查首页、取消重试、移动结果和明确释放的界面流程。预览的用户目录、废纸篓和清理日期均隔离，测试结束后移除临时文件。使用 `swift test --filter CareFlowTests` 验证移动、恢复、进程内授权与权限不足时的行为。
- SafeCache 独立核对目录形状与所有后代的文件名。仅接受本机卷、当前用户拥有的普通文件及指定目录。每组最多 50 万个后代，内容最多两层，至少 72 小时未修改。运行中应用、可见的打开句柄、受保护路径与链接会阻止移动。macOS 对进程可见性有限，无法取得桌面应用列表时跳过缓存操作。
- TrashService 移动前再次核对同一目录的文件身份、时间与进程状态。省心清理的 careID 和开发清理的 batchID 独立。永久删除需要额外确认，校验本次进程内缓存树摘要、用户及设备、当前排除项、运行状态和打开的文件。删除前重新核对目录结构，逐项通过目录描述符定位，不会清空废纸篓。核对与删除不构成单次原子操作，中途仅部分完成时禁止把残余目录作为完整副本放回。
- 每周清理只在设置开启且应用仍在后台运行时生效。闲时检查不启动网络测速、永久删除、自动退出或线路切换。前台手动清理也会重设下次检查日期。
- CareProbe 使用约 2.4 秒的两段本地计数，未取得有效读数会明确标记。单一物理网卡、未观察到隧道流量、路径属性与最近 10 分钟内的手动满载测速相符时，检查两段网卡速率是否都达到当时实测的 75%。该提示无法证明网络已经饱和。

## 性能功能的验证范围

- SpeedProbe 记录四个时间点。仅在主动测量时用 `userInitiatedAllowingIdleSystemSleep` 减少后台窗口的定时器延迟，所有退出路径均结束该活动。按连续时钟计算耗时，超出 5.8 至 9.0 秒的采样整轮丢弃。整机 CPU 采用三段平均，内存为最后一次读取，交换总量只累计相邻计数的增量。三段中至少两段整机 CPU ≥ 80% 才提示繁忙。交换总量达到 64 MiB 且至少两段各达到 8 MiB 才提示频繁交换。这些是本项目的提示规则。
- MacReview 仅在主动检测和 `--performance-audit` 时扩展这四次采样。BackgroundProbe 排除当前用户普通应用和轻风自己的可读进程树。四次计数都有效且进程身份一致，平均 CPU ≥ 1% 单核或物理足迹 ≥ 128 MiB 才纳入排序，最多展示 8 个。三段中至少两段 ≥ 10% 单核标识为活跃。以上为应用展示阈值。
- StartupProfile 读取用户和共享的 LaunchAgents 及共享 LaunchDaemons，解析 KeepAlive、RunAtLoad 和 StartInterval。StartupActivity 仅将当前会话 `launchctl list` 返回的有效 PID 和唯一的用户代理标识匹配，使用命令前后两次稳定的父子 PID 与进程启动时刻追溯来源。未匹配不代表禁用。核对失败时保留独立的进程采样结果。
- DockEffects 仅在确认后通过 CFPreferences 逐键写入当前用户的程序坞偏好。备份在应用域内，写入前复核预览和原值，逐项读回。系统不提供跨偏好域的原子操作，遇到失败会停止并提示复核。测试使用内存替身，不修改真实程序坞。运行 `swift test --filter 'BackgroundLoadTests|StartupProfileTests|PerformancePlanTests|DockEffectsTests'` 验证。
- LoadHistory 复用约 3 秒一次的系统采样。连续三次 CPU 超过 80%，或连续两段换页各至少 8 MiB 且合计达到 64 MiB，或观察到系统压力、热状态异常时，记录主要信号。不持续扫描应用列表，不写磁盘。
- 预览脚本会运行只读检测、取消并再次采样，不会主动退出应用、访问浏览器或改动系统配置。隔离运行时可能无法枚举桌面应用、取得压力值或接收焦点通知。
- 在正常桌面会话做交互验证时，使用无工作文稿的测试应用，先核对最近使用保护，再等待 15 秒检查选择、退出、实际退出状态和重开。Chrome 测试用独立的普通窗口和无敏感信息的网页。分别验证当前页保护、暂存、重开、关闭原窗口和拒绝自动化权限。

## 一键智能加速的验证范围

- [LinkTraffic](../Sources/BreezeCore/LinkTraffic.swift) 每隔约 1.2 秒通过 getifaddrs 读取一次计数，共读三次。仅合计稳定启用的 en 系列接口，避免重复计入 utun 隧道流量。接口集合变化、计数回退或重置时丢弃样本。当前用量无法反映剩余带宽，接口错误也无法推算互联网丢包率。
- [QuickAcceleration](../Sources/BreezeMac/Network/QuickAcceleration.swift) 的授权只保存在内存中，限定场景。应用须匹配标识、安装路径、启动时间和 PID。线路仅限原节点和最多三个已确认候选，复用时核对策略组、成员、当前选择、模式及 TUN。视频会议不换线，下载模式不复用授权。
- [QuickVerification](../Sources/BreezeCore/QuickVerification.swift) 在日常上网模式下分别评估节点探测及 Mac 实际复测。前后两轮均需两站各三次成功且波动可接受。各站耗时中位数的降幅扣除前后绝对偏差中位数后，平均降幅须超过 20 ms 且超过原平均值的 10%。单站允许变慢的幅度取该站原中位数的 5%，限制在 10 至 25 ms。
- 下载模式只在明确非计费且未启用低数据模式的 Wi-Fi 或以太网上试用一条稳定、网页响应未明显退步的候选线路。延迟不能推算下载速度。用户确认后，换线前后各运行一次 `networkQuality -u -M 12 -c`，每次超时限为 17 秒，可能消耗数 GB 流量。下载提升至少 12% 且不少于 1 Mbps，单站耗时增加不超过 35 ms 与该站原中位数的 15% 中的较大值，才保留新节点。验证失败时按下方恢复规则处理。

## VPN 线路优选的验证范围

- [VergeClient](../Sources/BreezeCore/VergeClient.swift) 通过系统 curl 访问固定的 Clash Verge Rev 本机 Unix 套接字 `/tmp/verge/verge-mihomo.sock`。不开放端口，不读取订阅文件或控制密钥。仅使用 [Mihomo API](https://wiki.metacubex.one/en/api/) 的运行配置、代理列表、具体节点延迟与手动策略组切换操作。名称只在进程标准输入中传递。客户端未运行、接口不兼容或不可访问时可用手动对比。
- 手动选线时，[RouteTrial](../Sources/BreezeCore/RouteTrial.swift) 要求两条线路 6/6 成功。逐站比较三次耗时中位数，差距需大于 20 ms、原中位数的 10% 和两条线路该站极差之和。候选各站极差不能超过 40 ms 与该站中位数一半中的较大值。这是短时筛选条件，无法预测站点路由和其他业务表现。
- [RouteOptimizer](../Sources/BreezeCore/RouteOptimizer.swift) 仅在确认并取得完整基线后写入。读回核对手动组、成员、选择、模式和 TUN 状态。客户端未提供原子比较并切换，其他应用仍可能在读写之间调整节点。恢复前若发现选择不同会放弃写入。手动试用后通过 WebProbe 和 BoostEvidence 复测，避免将节点延迟当成 Mac 实际网页响应。两个目标可能受分流规则影响。
- 单元及界面测试使用模拟服务，不改动真实代理。现场验证需在受信任的测试组进行，确认失败时能手动恢复。切换中强制退出或本机服务失联可能导致自动恢复不完整。

## 网络调优的验证范围

- 网络提速使用三组 nettop 进程级收发计数，按子进程分别取两个时间段各方向的较低速率，再按应用合并。身份、归属或计数器发生异常时忽略该样本。筛选阈值见 [NetworkBoost.swift](../Sources/BreezeCore/NetworkBoost.swift)。在 10 分钟内可用同类连接的满载测速数据校准，无法证明期间一直连接同一路由器。
- 预览脚本使用只读进程和模拟结果验证取消、确认时传输已结束、手动复测和结果清除。应用退出仅以本次请求确认退出的进程为准，每条重开记录仅关联一次退出事件。设备实测请先保存工作，并使用无重要任务的测试应用。
- 应用退出后的复测逐站比较三次耗时中位数。要求两个站点变化均超过 25 ms、基线的 10% 和前后两组绝对偏差中位数之和。混合代理、失败请求或不可比的路径不提供改善结论。结果仅描述当时样本。
- WebProbe 仅请求两个固定 HTTPS 站点。每轮并行、各轮串行。会话不缓存响应、不保存 Cookie 或认证信息，禁止跟随重定向。系统的 DNS 缓存和代理继续生效。每个请求受 6 秒资源超时限制。
- WebCheck 汇总成功样本的中位数，NetworkAssessment 结合首尾两次本机路径信息生成建议。网页耗时与 RSSI 等提示阈值为应用内的经验规则，不能单独定位故障。只有两站各出现至少两次解析错误、结果不超过 3 分钟、路径稳定、DNS 支持已确认、无代理且未观察到弱信号，网络页才允许发起管理员授权。刷新只复用已有固定维护命令。
- 测试覆盖配对采样、中断、缺失读数、站点错误、连接类型变化、代理、进程身份与计数器重置、测速结果解析、子进程超时。单元测试不访问外网。界面预览不会启动大流量传输。
- 在真实桌面分别验证 Wi-Fi、网线、受限网络、代理和断开网络。改变单个条件后复测，确认不显示虚假提速。验证取消测试、正常退出、拒绝授权与页面切换。经确认才能在非计费网络上验证满载实测。

## 工程导航

| 位置 | 职责 |
| --- | --- |
| [Sources/BreezeCore](../Sources/BreezeCore) | 只读扫描、候选项、文件身份验证与废纸篓恢复 |
| [AppStore.swift](../Sources/BreezeMac/Stores/AppStore.swift) | 扫描调度、取消、排除路径、操作复核、历史记录 |
| [Views](../Sources/BreezeMac/Views) | 主窗口、体检首页、清理和文件列表、空间图、设置 |
| [Network](../Sources/BreezeMac/Network) | 网络路径、Wi-Fi 指标、网页响应、占网应用及满载测速 |
| [Performance](../Sources/BreezeMac/Performance) | 系统采样、应用占用、基线比较和维护任务 |
| [Applications](../Sources/BreezeMac/Applications) | 应用枚举、关联文件和更新来源 |
| [Protection](../Sources/BreezeMac/Protection) | 签名、启动项、隐私痕迹和可选本机病毒库 |
| [BrowserCare](../Sources/BreezeMac/BrowserCare) · [MailCare](../Sources/BreezeMac/MailCare) · [ScreenCare](../Sources/BreezeMac/ScreenCare) | 各自独立的辅助工具 |

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| 下载 ZIP 后没有应用 | GitHub 的「Download ZIP」提供源码。在解压后的 `Package.swift` 所在目录运行 `bash script/build_and_run.sh --build` |
| 终端显示脚本没有执行权限 | 在仓库根目录运行 `chmod +x script/build_and_run.sh script/preview.sh`，再执行构建命令 |
| 找不到 SDK 或 Xcode | 先启动完整 Xcode 完成首次设置。在 Xcode 设置的「Locations」中选择对应的 Command Line Tools，再执行环境检查 |
| 编译成功但无法打开窗口 | 检查 `dist/BreezeMac.app/Contents/MacOS/BreezeMac` 是否存在，运行上方签名校验，在已登录的图形会话中打开。受限或无桌面环境可先用 `--audit` 验证可执行文件 |
| 某目录无结果或无法访问 | 检查扫描位置、阈值、排除项和扫描提示。邮件等受保护位置需深度扫描及相应授权。修改权限后重新打开应用再扫描 |
| 无法读取 Safari、Chrome 或邮件 | 先打开目标应用，再手动发起读取，核对系统设置中的「隐私与安全性 → 自动化」。Safari 可能包含无痕窗口，请先确认 |
| 找不到可选工具 | Homebrew 检查 `/opt/homebrew/bin/brew` 和 `/usr/local/bin/brew`。ClamAV 检查同目录下的 `clamscan`，还支持 `/opt/local/bin/clamscan` |
| 项目被跳过或无法放回 | 退出相关应用，检查同名冲突、原目录和废纸篓。候选项在扫描后发生变化时请重新扫描。详细步骤见[使用指南](USER_GUIDE.md) |

## 反馈问题

请在 [GitHub Issues](https://github.com/ruancanghui-hub/BreezeMac/issues) 提供系统与芯片类型、应用版本、重现步骤、预期结果、实际表现。构建问题可附上 Xcode 与 Swift 版本和最先出现的错误。提交前移除个人路径、邮件信息、标签页标题、密钥及其他敏感数据。
