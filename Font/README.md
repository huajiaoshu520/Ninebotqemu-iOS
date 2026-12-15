# 预览字库

`Font/make-font.py` 在 Mac 构建时从 [Noto Sans SC](https://github.com/google/fonts/tree/a85815a42757630ce188fdad368c2dfc444d4773/ofl/notosanssc) 生成 TFT Preview。预览字体采用 600 字重，覆盖 GB 2312 字符、可打印 ASCII 和常见仪表符号。其他文字可能缺字。字形、间距和换行与实车可能不同。

脚本使用固定版本的 [fontTools 4.60.1](https://github.com/fonttools/fonttools/tree/4.60.1) 处理字体。首次构建需要 Python 3 和 curl，脚本将三份源文件下载到 `Build/Font/downloads` 并核对 SHA-256。无需安装系统字体或额外的 Python 包。应用只包含生成的 `Build/Font/Preview.ttf` 和 `Build/Font/Preview-OFL.txt`，保留 [SIL Open Font License 1.1](https://github.com/google/fonts/blob/a85815a42757630ce188fdad368c2dfc444d4773/ofl/notosanssc/OFL.txt) 和原始版权声明。下载缓存不进安装包。

~~~sh
python3 -I Font/make-font.py
~~~

离线重建字库时，把已缓存的 `downloads` 目录放回原位，或用 `--cache` 指定存放这三份文件的目录。

~~~sh
python3 -I Font/make-font.py --offline
~~~

手机端的 `App/PreviewFont.swift` 按字体哈希在应用私有目录生成 16 MiB 虚拟 NOR。ROMFS 里的文件名由客机固定查找路径决定。像素来自开源预览字体。整个过程离线，不需要从实车提取字库。

在 Apple Silicon Mac 项目根目录运行以下命令，可以检查 ROMFS、字体内容、截断缓存修复和空文件拒绝逻辑。测试不读取任何固件。

~~~sh
swiftc -target arm64-apple-macos13.0 App/PreviewFont.swift Tests/PreviewFontTests.swift -o Build/font-check
Build/font-check
~~~
