# Third-party notices

## AI Video Review Tool

[matbmoser/ai-video-review-tool](https://github.com/matbmoser/ai-video-review-tool/tree/6a24874d91e7e24fd527b8a45b35f249dc48aa35) by Mathias Brunkow Moser.

WeixunReview follows the project's `.review` folder convention for timestamps, notes and annotated frames. The web interface adapts its timecode formatting. WeixunReview stores its draft and drawing state separately. The upstream Python server, chat interface and vendored libraries are not included.

```text
MIT License

Copyright (c) 2026 Mathias Brunkow Moser

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## macOS SwiftPM App Packaging

[Dimillian/Skills](https://github.com/Dimillian/Skills/tree/main/macos-spm-app-packaging) by Thomas Ricouard.

The SwiftPM app layout and `Scripts/package_app.sh` were adapted from the [packaging template](https://github.com/Dimillian/Skills/blob/main/macos-spm-app-packaging/assets/templates/package_app.sh). Changes include the app metadata, isolated QA builds, document types, URL handling, decoder packaging and signature checks.

```text
MIT License

Copyright (c) 2026 Thomas Ricouard

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## FFmpeg and other build dependencies

This source tree includes the project's own adapter in `Decoder/Reader.m`. FFmpeg source, headers, compiled libraries and other Homebrew packages are not vendored here. The packaging script links the adapter against a local installation of libavformat, libavcodec, libavutil, libswscale and libswresample, then bundles those libraries and their runtime dependencies into the local app.

The [project license](LICENSE) covers the WeixunReview sources. Third-party libraries retain their own licenses. Check the actual build with `ffmpeg -version` and `ffmpeg -L`. The previously tested Homebrew build used both `--enable-gpl` and `--enable-version3` and reported GPL version 3 or later. See the [FFmpeg licensing guide](https://ffmpeg.org/legal.html) and [configuration notes](https://ffmpeg.org/doxygen/trunk/md_LICENSE.html).

Before distributing a compiled app, check the licenses of the complete set of linked libraries and meet the applicable requirements, including corresponding source and notices. The packaging script records the detected formula versions and available license files under `Contents/Resources/Licenses/`. These records alone do not fulfill all redistribution requirements.

The universal distribution uses a separate FFmpeg 9.0.3 build with shared libraries, GPL, version 3 and nonfree components disabled. The build checks the LGPL 2.1 or later configuration. The corresponding source archive includes the exact build scripts, upstream sources and license notices.
