# 第三方软件与许可证

仓库根目录的 MIT 许可证适用于本项目编写的部署脚本、配置和使用说明。离线包保留了各上游发行物及其版权声明。下列相对路径以解压后的整合包根目录为起点。

| 组件 | 版本和位置 | 上游条款与来源 |
| --- | --- | --- |
| Basalt | 0.7.1，`basalt/` | Jesús Gulfo 与上游贡献者。保留 `basalt/LICENSE`、`basalt/THIRD_PARTY_LICENSES`，后者列出引擎使用的第三方项目及归属。[版本与源码](https://github.com/jesdga95/basalt/releases/tag/v0.7.1) |
| DeepSeek Harness Desktop | 0.2.2-rc.5，根目录的 Windows x64 安装程序 | DeepSeek 项目使用 MIT 许可证。原版安装程序包含 Electron、Chromium、7-Zip 等依赖的声明，安装后可在其程序目录查看。[项目源码](https://github.com/deepseek-ai/deepseek-harness) · [MIT 许可](licenses/DeepSeek-Harness-LICENSE.txt) |
| NVIDIA CUDA Runtime 和 cuBLAS | CUDA 13.0.2 组件，`basalt/bin/cudart64_13.dll`、`cublas64_13.dll`、`cublasLt64_13.dll` | © NVIDIA Corporation。库仅作为本地推理应用的组成部分提供。使用、复制和再分发受 NVIDIA 软件许可与 CUDA 补充条款约束，包括第 1.1 节和附件 A。[随包许可](licenses/NVIDIA-CUDA-LICENSE.txt) · [NVIDIA 官方条款](https://docs.nvidia.com/cuda/archive/13.0.2/eula/index.html) |
| Microsoft Visual C++ 2015–2022 Redistributable (x64) | 14.44.35211.0，`installers/vc_redist.x64.exe` | © Microsoft Corporation。安装程序自带 Microsoft 软件许可条款。向他人分发时适用相应 Visual Studio 许可及其可分发文件清单。[分发说明](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files?view=msvc-170) |
| CPython for Windows | 3.12.10，`installers/python/` | Python Software Foundation 及贡献者。发行物带有 PSF 许可、历史许可和随附组件声明。[随包许可](licenses/Python-3.12.10-LICENSE.txt) · [原始发行版及源码](https://www.python.org/downloads/release/python-31210/) |

## Python 依赖

`wheels/` 内为上游 wheel 文件。每个 wheel 中的 `*.dist-info/` 目录及附带的第三方说明保存该版本的许可证。下列链接指向对应版本的发布记录和源代码归档。

| 依赖 | 依赖 | 依赖 |
| --- | --- | --- |
| [colorama 0.4.6](https://pypi.org/project/colorama/0.4.6/) | [Jinja2 3.1.6](https://pypi.org/project/Jinja2/3.1.6/) | [MarkupSafe 3.0.3](https://pypi.org/project/MarkupSafe/3.0.3/) |
| [NumPy 2.5.3](https://pypi.org/project/numpy/2.5.3/) | [Pillow 12.3.0](https://pypi.org/project/pillow/12.3.0/) | [psutil 7.2.2](https://pypi.org/project/psutil/7.2.2/) |
| [pypdf 7.0.1](https://pypi.org/project/pypdf/7.0.1/) | [PyYAML 6.0.3](https://pypi.org/project/PyYAML/6.0.3/) | [regex 2026.9.10](https://pypi.org/project/regex/2026.9.10/) |
| [tqdm 4.70.1](https://pypi.org/project/tqdm/4.70.1/) | | |

模型权重由用户另行获取，适用[模型发布者提供的许可](https://huggingface.co/jesdga/Qwen4-35B-A3B-Basalt)。
