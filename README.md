# 微醺审片台 · WeixunReview

适用于 macOS 14 及以上版本的本地视频审片工具。暂停视频，在画面上圈出要改的位置，写下意见。每条批注都会记录帧号、时间码和画面坐标，配上标注截图和当时的字幕，方便剪辑师或 AI 工具定位。

应用离线运行，无需账号和 API 密钥。按 **⌘ ⇧ R** 在访达中打开审片目录，自行选择要交给剪辑师或 AI 的文件。应用不会自动上传视频或调用模型修改工程。

## 下载与安装

**[下载微醺审片台 1.2.1 · Mac 通用版](https://github.com/weixunkkkkk/WeixunReview/releases/download/v1.2.1/WeixunReview-1.2.1-macOS-universal.dmg)**　[发布说明与 SHA-256 校验值](https://github.com/weixunkkkkk/WeixunReview/releases/tag/v1.2.1)

支持 macOS 14 及以上的 Apple 芯片和 Intel Mac。双击打开 DMG，将「微醺审片台」拖到旁边的「应用程序」文件夹，推出磁盘映像后从「应用程序」启动。无需安装开发工具或单独安装 FFmpeg。

此版本使用本机临时签名，未经 Apple Developer ID 签名和公证。若系统提示无法验证开发者，请先核对下载来源和校验值，再参阅 [Apple 官方说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。如遇损坏、恶意软件警告或校验不符，请停止安装。

部分 1080p H.264 MKV 在兼容播放时可能掉帧，连续播放建议使用 H.264 MP4。

安装包动态链接 [FFmpeg](https://ffmpeg.org/) 9.0.3（LGPL 2.1 或更新版本）。[下载对应源码和构建脚本](https://github.com/weixunkkkkk/WeixunReview/releases/download/v1.2.1/WeixunReview-1.2.1-Source.zip)。

## 从源码运行

需要 Xcode Command Line Tools 或 Xcode、支持 Swift 5.10 的工具链、Python 3.9 及以上版本和 Homebrew。双引擎构建在 Apple Silicon、Swift 6.1 和 FFmpeg 9 上验证。

```bash
git clone https://github.com/weixunkkkkk/WeixunReview.git
cd WeixunReview
brew install ffmpeg
Scripts/package_app.sh release
open "$(cat build/last-0.txt)"
```

打包脚本将界面、图标和解码组件装入 `build/` 下的新应用包，并使用本机临时签名。单独运行 `swift build` 只编译代码。要重建上方的通用安装包，请按对应源码包里的 `BUILD.md` 操作。

## 第一次审片

1. 在首页点「打开视频」，也可以把视频拖入窗口。同目录下的同名 SRT 或 VTT 会自动加载。
2. 用空格播放或暂停，按左右方向键逐帧移动。用 **1–4** 切换方框、箭头、圆圈和画笔。
3. 在画面上标出位置，输入修改意见，按 **回车** 提交。输入法选字时，回车只确认候选词。按 **Shift + 回车** 换行。
4. 点击批注可回到对应的帧。双击文字或点铅笔可编辑文字、分类和画笔。误删后 5.5 秒内可撤销。
5. 确认整片改完后，点「审片意见」旁的 **一键完成**。当前视频的全部待改批注都会标为已完成并自动保存，范围不受筛选影响。点原位的 **撤销完成** 可恢复本次改动。新增待改批注、手动改回待改或离开本片后，这次撤销失效。

### 定位与核对

- **锁定画面**　播放时点进意见框、按 **N** 或在画面上起笔，播放器会暂停。默认开启「提交续播」，手动暂停时提交后保持暂停。按 **⌘ Enter** 可提交并立即播放。
- **标记区间**　按 **I** 设入点，定位到结束帧再按 **O** 设出点。批注会保留起止时间、入点截图和这段时间内的字幕。
- **检索字幕**　按 **⌘ F** 搜索字幕，点击结果定位画面。按 **C** 切换字幕面板。
- **核对旧版**　从「⋯」选择「对照旧版批注核片…」，打开历史记录或本机的 `.review` 文件夹。核对进度单独保存在当前版本。旧版记录保持只读，「一键完成」不会勾选旧版的核验项。
- **保存与返回**　按 **⌘ S** 立即保存，**⌘ ⇧ R** 在访达中显示审片文件夹，**⌘ 1** 回首页，**?** 查看快捷键。

对于 `Demo_v2.mp4`，应用会在视频所在目录自动保存以下文件。

```text
Demo_v2.review/
├── REVIEW.md             # 按时间排序的修改意见
├── notes.json            # 结构化批注、帧号、归一化坐标及字幕
├── shots/                # 带标注的截图，如 1.jpg
└── .weixun-state.json    # 画笔、未提交草稿和旧版核对进度
```

备份时保留整个目录。分享时先检查截图、字幕和文件名，按需提供前三项。草稿单独保存。为每个剪辑版本使用不同的文件名，避免同目录下的 `Demo.mp4` 和 `Demo.mov` 共用一份记录。

## 双播放引擎

打开文件后看左上角片名下方的「原生播放」或「兼容播放」。Mac 先用 AVPlayer 尝试播放。遇到不支持的轨道、首帧无法解码或播放解码失败时，App 自动调用随包内置的 FFmpeg。兼容模式使用系统画面和音频渲染器，共用播放时钟。两种模式都能拖动、逐帧、切换倍速、加载字幕、绘制标记并自动保存。

| 本机实测文件 | 引擎 |
| --- | --- |
| H.264 MP4，1080p 30 fps 与 4K 30 fps | 原生播放 |
| MKV 中的 H.264、WebM 中的 VP9 | 兼容播放 |
| AVI 中的 MJPEG 或 H.264、MXF 中的 MPEG-2 | 兼容播放 |

文件选择、拖放、Finder 和交付脚本均接受 MP4、MOV、M4V、MKV、WebM、AVI、MXF。实际支持情况取决于轨道编码和文件完整性。上表记录的是本机样片结果。兼容引擎只处理本地文件，直接读取原视频，不生成整片转码副本。返回首页或切换视频时释放原会话的解码器和播放缓存。首次使用兼容模式后，动态库可驻留到退出应用。

截图按批注时间提取，最长边 1280 像素。1080P 与 4K 片源保留原始分辨率。

## 历史记录和节省空间

点击「首页」或 ⌘ + 1 即可释放当前播放器、查看审片记录。可以按视频名称搜索，点封面继续播放，点批注数回看截图。点击链接图标可把本机链接放进笔记。链接依赖当前 Mac 的记录索引。

在 Obsidian 里可以写成 `[返回审片首页](weixunreview://home)`。要直达某期，用卡片上的链接图标复制该期链接，粘到笔记里。视频移走或重新关联后，沿用同一个链接。

已有的网页审片单可用「导入记录」关联原有的 `.review` 文件夹。浏览器中仅保存在缓存、尚未导出的草稿需要从原网页保存到本地。

「清理视频」会显示视频路径、大小和风险。核实这是可清理的审片副本，勾选并确认后，App 只把该文件移到系统废纸篓。字幕、审片记录和截图会保留。请保留工程依赖的原始素材。移入废纸篓后仍占空间，App 不自动清空废纸篓。

视频离线后，点击卡片可查看原批注和截图。找到相同剪辑版本时点「重新关联」，保留原来的记录目录和链接。重新关联会比对已知时长和帧率，仍需人工确认剪辑点一致。

首页封面在首次打开视频或导入旧记录时生成，最长边 440 像素。打开首页只从本机索引和小图读取卡片内容。原盘断开时仍可查看文字摘要。查看完整批注截图时需能访问原记录文件夹。如果 macOS 提示访问桌面、文稿或移动磁盘，请按实际文件位置决定是否允许。

本地索引和封面保存在 `~/Library/Application Support/WeixunReview/`。如有其他工具同时修改批注文件，出现冲突时请先通过「导出审片副本」保留当前版本。

## 命令行打开

把打包后的应用放到 `~/Applications/`，或用 `WEIXUN_REVIEW_APP` 指向其他位置。字幕参数可省略。

```bash
WEIXUN_REVIEW_APP="$(cat build/last-0.txt)" \
  Scripts/open_review.sh "/path/to/Demo_v2.mp4" "/path/to/Demo_v2.srt"
```

若另有独立的备用网页，可用 `WEIXUN_REVIEW_HTML` 指定本地文件。默认只启动 Mac 应用。

## 测试

存储和启动脚本测试使用临时文件，启动测试采用模拟的系统打开命令。

```bash
swift build -j 3
.build/debug/ReviewCoreTests
python3 -B Tests/test_launcher.py
```

在已登录图形桌面的 Mac 上运行下面两条命令，可用本地生成的测试视频和字幕检查播放、逐帧定位、区间批注、草稿恢复、一键完成与撤销、旧版核对、历史记录和兼容解码。测试使用独立应用标识和临时索引。

```bash
QA_BUILD=1 Scripts/package_app.sh release
Tests/review_session.sh
```

## 来源与许可

- 审片目录和时间码参考 Mathias Brunkow Moser 的 [AI Video Review Tool](https://github.com/matbmoser/ai-video-review-tool)。本项目使用 Swift 管理播放和批注，AppKit 和 WebKit 提供界面。
- 打包脚本基于 Thomas Ricouard 的 [macOS SwiftPM App Packaging](https://github.com/Dimillian/Skills/tree/main/macos-spm-app-packaging) 模板修改。

项目源码采用 [MIT 许可证](LICENSE)。完整的上游声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本地开发脚本 `Scripts/package_app.sh` 会从本机复制 FFmpeg 和相关动态库。分发自行编译的应用前，请检查实际依赖及其许可和对应源码要求。启用了 GPL 组件的 FFmpeg 构建受 GPL 约束，详见 [FFmpeg 许可说明](https://ffmpeg.org/legal.html)。
