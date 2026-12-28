# DVD Upscaler (Windows + AMD Radeon / NVIDIA)

**English** | [日本語](README.ja.md)

A lightweight, free, open-source VapourSynth + vs-mlrt + FFmpeg pipeline for restoring and upscaling interlaced SD/DVD live-action videos to crisp, natural **1080p / 30fps** on Windows — supporting both **AMD Radeon (DirectML + AMF)** and **NVIDIA GeForce/RTX (TensorRT / CUDA / DirectML + NVENC)**.

---

## Default Pipeline (`photo_span` + `hq`)

After side-by-side comparison across SPAN, Compact, RealPLKSR, and diffusion VSR models, the repository is streamlined around the best time-performance & natural-quality combination:

- **Deinterlace & Temporal Cleanup (`-PreClean hq`, default)**: **NNEDI3 (`znedi3`) + motion-compensated `MDegrain2`**, reducing horizontal aliasing, MPEG-2 GOP pumping, and shimmer without blurring real detail.
- **AI 4x Restoration (`-ModelPreset photo_span`, default)**: **`4xPurePhoto-Span`** — ultra-fast SPAN architecture tuned for natural skin, hair, and landscapes with minimal moiré exaggeration or AI artifacts.
- **Finishing**: `1080p` supersampling (`SAR 1:1`, BT.709 VUI tags), `-Blend 0.90`, `-Grain 1`, hardware encoding (`hevc_nvenc` / `hevc_amf` / `libx265`).

Measured on **NVIDIA GeForce RTX 2080 Ti (single GPU, `480p → 1080p / 30fps`, `TRT FP16 + CUDA Graph`)**:
- **62,938 frames (~35 min DVD)** in **21 min 28 sec (`49.27 fps` effective)** on a single GPU.
- Single-GPU execution is faster and safer than dual-GPU for `photo_span + hq` because CPU `znedi3 + MDegrain2` avoids multi-process contention and peak PSU draw is halved.

---

## Requirements

- **OS**: Windows 10 / 11 (x64)
- **GPU**:
  - **NVIDIA**: GeForce GTX/RTX (auto-installs CUDA 13.2 + cuDNN + TensorRT runtime via `setup.ps1`)
  - **AMD / Intel**: DirectX 12 GPU (DirectML backend)
- **Tools**: [`uv`](https://docs.astral.sh/uv/), [`FFmpeg`](https://ffmpeg.org/), [`7-Zip`](https://www.7-zip.org/) (auto-installed with `-InstallDeps`, or standalone `7zr.exe` fallback)

---

## Quick Start

### 1. Clone & Setup

```powershell
git clone https://github.com/hechiMa456/dvd-upscaler-radeon.git
cd dvd-upscaler-radeon
.\setup.ps1
```

If `uv` or `ffmpeg` are missing, run `.\setup.ps1 -InstallDeps`, restart your terminal, and run `.\setup.ps1` again.

### 2. Preview (10 seconds)

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -StartSeconds 60 -TestSeconds 10 -UseCudaGraph
```

### 3. Full Upscale

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -UseCudaGraph
```

---

## Options Reference (`upscale.ps1`)

| Option | Default | Description |
| :--- | :---: | :--- |
| `-InputFile` | *(required)* | Input video path (`.mkv`, `.mp4`, etc.) |
| `-OutputFile` | `output\*_1080p_*.mp4` | Custom output file path |
| `-ModelPreset` | `photo_span` | `photo_span` (`4xPurePhoto-Span`) |
| `-Model` | `""` | Custom `.onnx` model path (overrides `-ModelPreset`) |
| `-Deint` | `auto` | `auto` (30-sample `comb` check) / `single` / `single_bff` / `bob` / `bob_bff` / `none` |
| `-PreClean` | `hq` | `hq` (`znedi3 + MDegrain2`) / `light` (`deblock + atadenoise`) / `none` (`bwdif` only) |
| `-Target30fps` | `$true` | Down-convert 60fps to 30fps (`-Target30fps:$false` to keep 60fps) |
| `-Blend` | `0.90` | AI blend weight (`0.0`–`1.0`) |
| `-Backend` | `auto` | `auto` / `trt` / `cuda` / `dml` |
| `-Resolution` | `1080p` | `1080p` (supersampled `SAR 1:1`) / `native` (exact 4× model output) |
| `-DeviceId` | `0` | Single-GPU device index (also selects NVENC GPU) |
| `-GpuIds` | `""` | Optional multi-GPU split (e.g. `"0,1"`; single GPU is recommended for `photo_span + hq`) |
| `-NumStreams` | `0` | Override concurrent inference streams (`0` = preset default `2`) |
| `-UseCudaGraph` | `$false` | Enable CUDA Graph for TensorRT backend |
| `-Encoder` | `auto` | `auto` / `hevc_nvenc` / `h264_nvenc` / `av1_nvenc` / `hevc_amf` / `av1_amf` / `libx265` |
| `-Quality` | `20` | CQ (NVENC), CQP (AMF), or CRF (`libx265`) |
| `-Grain` | `1` | Subtle film grain strength (`0` to disable) |
| `-StartSeconds` | `0` | Start timestamp (seconds) for test clips |
| `-TestSeconds` | `0` | Duration (seconds) for test clips (`0` = full video) |

---

## Credits & Third-Party Components

- [VapourSynth](https://github.com/vapoursynth/vapoursynth) (R74)
- [vs-mlrt](https://github.com/AmusementClub/vs-mlrt) (v15.16)
- [BestSource](https://github.com/vapoursynth/bestsource) (R16)
- [VapourSynth-Bwdif](https://github.com/HomeOfVapourSynthEvolution/VapourSynth-Bwdif) (r4.1)
- [vapoursynth-mvtools](https://github.com/dubhatervapoursynth/vapoursynth-mvtools) (v24)
- [znedi3](https://github.com/sekrit-twc/znedi3) (r3.3)
- [FFmpeg](https://ffmpeg.org/)
- Model: `4xPurePhoto-Span.onnx` via [OpenModelDB](https://openmodeldb.info/) & [notaneimu/onnx-image-models](https://huggingface.co/notaneimu/onnx-image-models)

## License

[MIT](LICENSE)
