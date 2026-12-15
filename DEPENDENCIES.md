# 构建依赖

在项目根目录执行 `bash bootstrap.sh`。脚本会准备 QEMU 源码，构建 arm64 iOS 与 arm64 模拟器的静态库并进行链接检查。重复运行会复用本目录中已准备的依赖。构建目录会记录绝对路径，移动项目、更新 SDK 或变更依赖版本后建议在干净的工作树重新构建。

## 固定来源

- [Margele/qemu 的 BES2003 分支](https://github.com/Margele/qemu/tree/3ad5c25afdfe5f385bbb6c9a857be0ac85e7bc69) 对应 QEMU 10.1.2。脚本仅从指定提交导出工作树，省略上游预编译 BIOS 与固件目标。
- `dtc`、`keycodemapdb`、`berkeley-softfloat-3` 和 `berkeley-testfloat-3` 的提交由该版本的 [Meson wrap 文件](https://github.com/Margele/qemu/tree/3ad5c25afdfe5f385bbb6c9a857be0ac85e7bc69/subprojects) 固定。脚本优先从 GitHub 的 QEMU 镜像获取，失败后尝试 GitLab 上游，检查相同的 Git 提交 ID。
- `ffiPix/build.sh` 固定 libffi 3.4.8 和 Pixman 0.46.4 的下载地址及 SHA-256。`glib/rebuild.sh` 按 `glib/sources.sha256` 验证 GLib 2.82.5、PCRE2 10.45 和 proxy-libintl 0.4。GLib 可使用 GNOME 的 GitHub 标签归档或官方发行归档，二者单独校验。链接的第三方软件声明见 `Assets/Licenses.txt`。

## 离线构建

联网时先运行 `bash bootstrap.sh --sources-only`。这个模式只准备和校验源码。保留生成的 `QEMU-src/`（含 `.tft-source`）、`ffiPix/*.tar.gz` 和 `glib/*.tar.*`。把它们按相同目录结构放入相同版本的工作树，即可离线运行 `bash bootstrap.sh`。编译工具及对应的 Xcode SDK 需要预先安装。

若已有本地 Git 缓存，可在新工作树执行 `TFT_CACHE=/path/to/cache bash bootstrap.sh`。缓存目录下需要有 `QEMU-src/` 和其 `subprojects/` 下上述四个独立 Git 仓库，以及相同相对路径的五个源码压缩包。这个模式直接读取指定的 Git 对象，不会使用缓存工作树中未提交的改动。缓存缺失时会报错。

以上流程只准备模拟器的构建依赖。用户的 TFT 固件始终单独导入。

离线构建完整应用还要准备字体输入。联网时运行一次 `python3.14 -I Font/make-font.py`，保留 `Build/Font/downloads/`，详见 [字体构建说明](Font/README.md)。
