# BreezeMac 轻风清理

<img src="Artwork/Breeze.png" align="right" width="240" alt="BreezeMac 的笔记本与清风插画">

BreezeMac 是一款中文原生 macOS 清理与性能诊断工具。它能帮你定位磁盘占用、检查高负载应用、找出重复文件，并在移动文件前列出完整的复核清单。

**1.0.0 · macOS 14 及以上 · SwiftUI / SwiftPM**

[使用指南](docs/USER_GUIDE.md) · [构建、测试与排障](docs/DEVELOPMENT.md) · [反馈问题](https://github.com/ruancanghui-hub/BreezeMac/issues)

<br clear="right">

## 快速开始

请在 Mac 上安装完整 Xcode，首次打开并完成组件安装。项目没有第三方 Swift 包依赖。当前已验证的构建环境为 Apple 芯片、Xcode 26.6 和 Swift 6.3.3。

在「终端」中运行以下命令。

```bash
git clone https://github.com/ruancanghui-hub/BreezeMac.git
cd BreezeMac
./script/build_and_run.sh
```

脚本会编译、打包、本地签名并打开 `dist/BreezeMac.app`。以后可以直接双击应用，也可以先将它拖到「应用程序」文件夹。

- **从 GitHub 下载 ZIP** 时，选择「Code → Download ZIP」得到的是源码。解压后，在终端中输入 `cd `，将解压的文件夹拖进终端并按回车，再运行 `bash script/build_and_run.sh`。
- **已经拿到含有 BreezeMac.app 的应用包** 时，解压即可打开，无需编译。当前本地构建使用临时签名，未经 Apple 公证。若系统拒绝打开下载的副本，建议检查来源并从源码构建，保留系统安全设置。

## 从哪里开始

| 你遇到的问题 | 打开哪个页面 | 第一步 |
| --- | --- | --- |
| Mac 很卡 | 性能优化 | 记录当前值，按 CPU 或内存排序，观察持续高占用的应用 |
| 磁盘空间不足 | 空间透视 | 选择一个目录，沿占用最大的子文件夹逐层查看 |
| Xcode 缓存过多 | 智能体检 → 开发缓存 | 筛选 30 天未更新的构建缓存，先核对项目名 |
| 下载目录很乱 | 文件整理 → 重复文件 | 预览各组副本，确认锁定的原件位置 |
| 卸载后留下文件 | 应用管理 → 卸载残留 | 点击「开始检查」，复核文件对应的应用 |
| 想撤销一次清理 | 清理记录 | 搜索原路径，点「放回」，再确认 |

**第一次使用建议只扫描。** 在首页点击「开始扫描」即可查看报告。扫描不会自动移走文件。清理会先移入系统废纸篓，清倒后无法通过 BreezeMac 恢复。列表中的文件大小与最终释放的空间可能不同。

## 功能范围

- 智能体检汇总缓存、应用签名和启动配置、当前系统负载、应用清单及下载目录重复项。
- 系统清理涵盖日志、浏览器缓存、开发工具、部分 AI 模型和邮件下载副本。文件整理支持大文件、旧文件、重复文件、相似照片和云盘目录只读查看。
- 性能优化提供近期曲线、前后对比、正常退出请求、登录项设置入口及按需维护。可在菜单栏查看 CPU、内存和磁盘。
- 应用管理支持卸载、选择性重置、残留核对，以及用户主动发起的 App Store 和 Homebrew Cask 更新检查。
- 安全防护提供本机签名检查、隐私记录复核和系统权限入口。查毒需要另行安装 ClamAV 并更新病毒库，本应用不提供实时拦截。
- 工具箱可整理 Safari 和 Chrome 的重复标签、汇总 Apple 邮件发件人，并提供临时黑屏擦拭模式。

## 只想查看统计

在完成构建的项目目录中运行只读命令。

```bash
./dist/BreezeMac.app/Contents/MacOS/BreezeMac --audit
```

它只输出快速清理的分类、数量、估算占用及扫描提示，不列出个人文件名，也不会执行删除、卸载或系统维护。更多操作请看[使用指南](docs/USER_GUIDE.md)，参与开发请看[开发文档](docs/DEVELOPMENT.md)。
