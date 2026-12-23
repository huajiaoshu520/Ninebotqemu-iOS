# Ninebot QEMU for iOS

在 iPhone 或 iPad 上预览九号 BES2003 TFT 仪表固件。应用在本机运行 QEMU 的 TCG 解释器，配有虚拟手把、换挡和骑行数据控制器。运行时无需电脑转发、联网或开启 JIT。

**仓库和应用均不内置仪表 BIN、主题包或闪存镜像。** 首次启动停留在「载入仪表固件」。请自行准备有权使用、来源可信的兼容文件。所有控制操作只作用于模拟器，不连接车辆。

## 下载

前往 [GitHub Releases](https://github.com/huajiaoshu520/Ninebotqemu-iOS/releases/latest) 下载设备版 IPA 和对应的 SHA-256 校验文件。设备版需要 iOS 17 或更高版本，安装前需自行签名。也可按下文从源码构建。

## 开始预览

1. 打开应用，点「导入 BIN」，在 iOS「文件」中选择文件。也可先将文件复制到「我的 iPhone → Ninebot QEMU」。
2. 等待校验、生成本机镜像并启动仪表。轻点画面可切换全屏。
3. 「手把」可操作方向键、挡位及驻车。「骑行」可模拟速度、功率和回收。「数据」可调节电量、里程及胎压等数值。
4. 「充电」可预览开机充电、关机充电、充满及拔线。充电界面由当前导入的固件绘制。
5. 再次导入可切换固件。通过校验的当前预览会保存在应用私有目录，下次启动自动载入。校验失败会保留之前的预览，源文件保持不变。

### 凌波微步（TFT 2.6.2）

导入 2.6.2 后，在「手把」页顶部可切换「凌波微步」。默认开启，开机直接进入主表。想看固件自带的开机动画，请关闭开关，再点「重启预览」。已下电时点「上电预览」。

开关在下次启动虚拟仪表时生效，重开应用也会记住选择。关机充电会跳过动画，拔线后可重新上电预览。设置只作用于模拟器，导入的 BIN 保持原样。2.5.15 和 2.5.17 沿用各自的开机逻辑。

### 挡位与骑行功率

在「手把」或「骑行」页选择挡位。点「回收」「滑行」「加速」时，模拟功率分别设为 −663 W、0 W、2600 W。三个预设会结束动态转把和刹车模拟，保留当前车速和挡位。想看车速连续变化，可拖动转把。

调车速、功率或转把时，P、R、H 状态也会保留。要退出这些状态，请点「骑行」模式或直接选挡。

### 释放氮气

在「骑行」页点「释放氮气」，当前挡位和车速保持不变。中途点「停止释放」会保留余量。耗尽后按钮变灰，需要先点「补满」才能再次释放。驻车、倒车、H 挡、充电或固件未提供氮气数据通道时，释放按钮不可用。

### 预览充电

在仪表主页打开「充电」，点「39% · 5h6m」或「17% · 4h54m」就能模拟插电。电量与「数据」页共用。滑杆可以调整电量和预计剩余时间，时间旁的加减键每次调一分钟。剩余时间为 0 表示未知。点「充满」会同时发送 100% 电量和充满状态。

「开机充电」保留仪表主界面，拔线恢复骑行。「关机充电」会用充电模式重新启动虚拟仪表，拔线后回到下电状态。也可直接在已下电的画面点「关机充电」。导入其他固件时自动退出充电预览。

「自动演示」每秒增加一个百分点，按比例缩短剩余时间，充满后停止。这是加速预览，不能用于估算实际充电时间。不同固件的充电画面及剩余时间显示可能不同。

### 兼容范围

| 文件 | 支持情况 |
| --- | --- |
| TFT 2.6.2 | 已测试原厂 0262.bin 和宝马 iD6 R7 的 2.6.2 预览包，支持模拟车速、电量、续航、总里程、胎压和充电 |
| TFT 2.5.17、2.5.15 | 已用基础组件匹配的完整包测试导入、开机和虚拟控制器 |
| 原始 NOR | 限基础分区和向量匹配的 16 MiB 镜像 |

支持符合上述布局的 D2X5 容器、对应的加密包及原始镜像。文件最大 16 MiB。版本号相同的不同平台固件也可能不兼容。模拟效果不能用来判断实车兼容性。

兼容的 H.264 开机动画由 VideoToolbox 解码，画面仍由客机绘制。未识别的格式保留普通解释执行。系统使用由 [Noto Sans SC 生成的两套预览字体](Font/README.md)。原厂车速和充电大字单独校正基线与字距。升级后重新启动应用即可使用，无需修改或重新导入固件。字形和字距可能与实车不同。

## 从源码构建

需要 Apple Silicon Mac、完整 Xcode 及 iOS SDK。模拟器测试需要安装对应的 iOS Simulator 运行时。目标设备为 arm64，最低 iOS 17。请使用不含空格的项目路径。

~~~sh
brew install python@3.14 xcodegen meson ninja cmake pkgconf glib pixman libffi
git clone https://github.com/huajiaoshu520/Ninebotqemu-iOS.git
cd Ninebotqemu-iOS
zsh build-ios.sh sim
~~~

首次构建会按固定 Git 提交或 SHA-256 获取依赖、生成预览字体、编译 QEMU 并用 XcodeGen 生成工程。构建不需要用户固件。依赖缓存和离线搭建见 [依赖说明](DEPENDENCIES.md) 和 [字体说明](Font/README.md)。

### 在已启动的 iOS 模拟器上运行

~~~sh
xcrun simctl install booted Build/Derived-sim/Build/Products/Release-iphonesimulator/TFTLab.app
xcrun simctl launch booted io.github.huajiaoshu520.NinebotQemuIOS
~~~

### 构建设备版

~~~sh
zsh build-ios.sh dev
~~~

输出为 `Build/NinebotQEMU-iOS-unsigned.ipa`，安装前需要自行签名。也可以在构建后打开 `TFTLab.xcodeproj`，为 TFTLab 目标选择自己的签名团队和可用的 Bundle Identifier，再运行到设备。工程会重新生成，请将持久配置保存在本机的 `project.yml` 中。

## 验证

~~~sh
# 无固件也能测试 8 个挡位、4 种模式、骑行预设、字体、非法输入和旧镜像保护
bash Tests/run.sh
# 可传入多个本地样本，检查组件布局、NOR 重新导入及损坏镜像拒绝逻辑
bash Tests/run.sh /path/to/0262.bin /path/to/another-full-package.bin
# 在已完成 sim 构建且已启动模拟器时，用本地完整包测试开机与控制器
zsh smoke.sh /path/to/your-firmware.bin
# 可选，检查 2.6.2 跳过动画、播放到结束、关机充电以及恢复正常开机
zsh smoke.sh /path/to/0262.bin --boot
# 可选，在同一进程中切到另一个版本再切回，检查启动、虚拟控制器和胎压
zsh smoke.sh /path/to/0262.bin --switch /path/to/2.5.17.bin
# 可选，检查原厂布局的挡位、功率预设、车速、氮气、底部电量条、充电大字、拔线和关机充电，保存仪表画面
zsh smoke.sh /path/to/0262.bin --stock "$PWD/Build/stock"
# 可选，检查使用红色双侧表盘和中央绿色充电环的 854×480 主题
zsh smoke.sh /path/to/compatible-theme.bin --charge "$PWD/Build/charge"
# 在 Git 工作树中检查暂存内容
python3 Tests/check-sources.py
~~~

`Tests/check-package.py` 在每次应用构建时核对资源清单。请勿把个人固件、导出的镜像、证书或私钥提交到仓库。

## 项目与许可

- `App/` 包含 SwiftUI 界面、固件导入、本地总线及开机视频解码。
- `Native/`、`cross.py` 和 `patch.py` 实现 QEMU 嵌入、显示桥接与解释器优化。
- 仪表模型基于 [Margele/qemu 的 BES2003 分支](https://github.com/Margele/qemu/tree/3ad5c25afdfe5f385bbb6c9a857be0ac85e7bc69)。容器解码参考 [NinebotDebug](https://github.com/EVWD1337/NinebotDebug)。
- 本项目按 [GNU GPL v2](LICENSE) 发布。第三方代码保留各自的许可和版权声明，见 [第三方声明](Assets/Licenses.txt) 及各上游项目。预览字体采用 SIL OFL 1.1。

独立开发的预览工具，与九号官方无隶属关系。
