# 预览字库

`Font/make-font.py` 在 Mac 构建时从 [Noto Sans SC](https://github.com/google/fonts/tree/a85815a42757630ce188fdad368c2dfc444d4773/ofl/notosanssc) 生成 TFT Preview 和 TFT Digits。两套字体均采用 600 字重。通用字体 TFT Preview 覆盖 GB 2312 字符、可打印 ASCII 和常见仪表符号。其他文字可能缺字。字形、间距和换行与实车可能不同。

脚本使用固定版本的 [fontTools 4.60.1](https://github.com/fonttools/fonttools/tree/4.60.1) 处理字体。首次构建需要 Python 3 和 curl，脚本将三份源文件下载到 `Build/Font/downloads` 并核对 SHA-256。无需安装系统字体或额外的 Python 包。应用随附生成的 `Build/Font/Preview.ttf`、`Build/Font/Digits.ttf` 和 `Build/Font/Preview-OFL.txt`，保留 [SIL Open Font License 1.1](https://github.com/google/fonts/blob/a85815a42757630ce188fdad368c2dfc444d4773/ofl/notosanssc/OFL.txt) 和原始版权声明。下载缓存不进安装包。

~~~sh
python3 -I Font/make-font.py
~~~

离线重建字库时，把已缓存的 `downloads` 目录放回原位，或用 `--cache` 指定存放这三份文件的目录。

~~~sh
python3 -I Font/make-font.py --offline
~~~

模拟器将通用字体的基线上移 0.12 em，按字号校正数字和文字的位置。字体的 `hhea` 上升部和下降部从 `1160 / -288` 调整为 `1040 / -408`，行高保持 1448 个字体单位。字形、字宽和 `OS/2` 表保持不变。校正仅作用于使用预览字体的内容，不移动固件中的组件或位图数字。

原厂 2.5.15、2.5.17 和 2.6.2 的中央车速及充电大字会另外请求 `fonts/SegwayNumber.ttf`。模拟器在这个路径提供开源替代字体 TFT Digits。它沿用通用字体的数字轮廓，将上升部和下降部调整为 860 和 −588，数字等宽设为 862 单位。实测在 854×480 画面中，25 km/h 的中心位于 y = 239.5。充电界面原有的负字距保留，85 和 100 的各位数字不再相叠。自带数字素材或另行移动过组件的主题可能呈现不同效果。

手机端的 `App/PreviewFont.swift` 按两套字体的哈希在应用私有目录生成 16 MiB 虚拟 NOR。缓存版本为 v2，升级时不会复用 v1 单字库缓存。ROMFS 里的文件名由客机固定查找路径决定。像素来自开源预览字体。整个过程离线，不需要从实车提取字库。

在 Apple Silicon Mac 项目根目录运行以下命令，可以检查 ROMFS、字体内容、截断缓存修复和空文件拒绝逻辑。测试不读取任何固件。

~~~sh
swiftc -target arm64-apple-macos13.0 App/PreviewFont.swift Tests/PreviewFontTests.swift -o Build/font-check
Build/font-check
~~~
