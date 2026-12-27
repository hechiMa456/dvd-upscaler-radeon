# DVD Upscaler (Windows + AMD Radeon / NVIDIA)

**English** | [日本語](README.ja.md)

A lightweight, free, open-source VapourSynth + vs-mlrt + FFmpeg pipeline for restoring and upscaling interlaced SD/DVD live-action videos (or blurry pre-upscaled 1080p rips) to crisp **1080p / 30fps** on Windows — supporting both **AMD Radeon (DirectML + AMF)** and **NVIDIA GeForce/RTX (TensorRT / CUDA / DirectML + NVENC)**.

---

## Features

- **Cross-GPU Support (AMD Radeon & NVIDIA)**:
  - **NVIDIA**: Uses `vs-mlrt` TensorRT (`trt`, fastest) or ONNX Runtime CUDA (`cuda`) for GPU inference and `hevc_nvenc` / `h264_nvenc` / `av1_nvenc` for hardware encoding. Multi-GPU device selection via `-DeviceId`.
  - **AMD Radeon (and Intel / fallback)**: Uses `vs-mlrt` ONNX Runtime DirectML (`dml`) and AMD AMF (`hevc_amf` / `av1_amf`) or `libx265`.
  - `setup.ps1` and `upscale.ps1` auto-detect your GPU vendor and pick the best available backend & encoder automatically.
- **No More Combing Artifacts**: Auto-detects interlaced streams (`tt`/`tb`/`bb`/`bt`) and applies `Bwdif` deinterlacing; skips deinterlacing on progressive sources.
- **Always Outputs Clean 1080p / 30fps**:
  - Automatically maps `16:9` → `1920×1080` and `4:3` → `1440×1080` (never accidentally outputs 4K).
  - Normalizes 60fps inputs to 30fps by default to cut processing time and file size in half (`-Target30fps:$false` to keep 60fps).
  - If the input is already a blurry 1080p video (>600p), automatically downscales internally to 540p before 4x AI restoration → 1080p supersampling.
- **Natural Live-Action Restoration**: Ships with 3 fast 4x realistic ONNX models, proper `BT.601 → BT.709` color conversion, optional AI/Spline36 blending, and subtle film grain to prevent overly smooth / plastic skin.
- **10-Second 3-Model Comparison Mode**: Run `-ModelPreset compare` to compare all 3 models on the exact same 10-second clip before committing to a full encode.
- **Pinned Compatible Versions**: Automatically installs VapourSynth **R74**, BestSource **R16**, Bwdif **r4.1**, and vs-mlrt **v15.16** inside an isolated `.venv` (avoiding the VapourSynth R82 API 3 plugin incompatibility).

---

## Requirements

- **OS**: Windows 10 / 11 (x64)
- **GPU**:
  - **AMD / Intel**: DirectX 12 GPU (tested on **AMD Radeon RX 7600 8GB**)
  - **NVIDIA**: GeForce GTX/RTX GPU (auto-installs CUDA 13.2 + cuDNN + TensorRT runtime via `setup.ps1`; tested on **RTX 2080 Ti 11GB**)
- **Tools**: [`uv`](https://docs.astral.sh/uv/), [`FFmpeg`](https://ffmpeg.org/), [`7-Zip`](https://www.7-zip.org/)
  - `setup.ps1` checks these automatically and can install missing ones via `winget` when passed `-InstallDeps`.

---

## Quick Start

### 1. Clone & Setup

```powershell
git clone https://github.com/hechiMa456/dvd-upscaler-radeon.git
cd dvd-upscaler-radeon
.\setup.ps1
```

If `uv`, `ffmpeg`, or `7-Zip` are not installed yet, `setup.ps1` will show the exact `winget` commands — or run:

```powershell
.\setup.ps1 -InstallDeps
```

*(Restart your terminal after `-InstallDeps`, then run `.\setup.ps1` once more.)*

### 2. Run a 10-Second 3-Model Comparison

Compare all 3 models (`sharp`, `strong`, `natural`) on a 10-second segment starting at 60s:

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -ModelPreset compare -StartSeconds 60 -TestSeconds 10
```

Outputs are saved to `output/`:
- `*_1080p_sharp_test10s.mp4`
- `*_1080p_strong_test10s.mp4`
- `*_1080p_natural_test10s.mp4`

### 3. Full Upscale

Once you pick your favorite preset (`sharp` is the default), the backend and encoder are chosen automatically:

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv"
```

You can also override backend, GPU index (for multi-GPU rigs), or encoder explicitly:

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Backend trt -DeviceId 0 -Encoder hevc_nvenc
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Backend cuda -Encoder hevc_nvenc
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Backend dml -Encoder libx265
```

---

## Model Presets & Benchmarks

Measured on **AMD Ryzen 7 7700 + AMD Radeon RX 7600 (8GB)** (`540p → 4x DirectML FP16 → 1080p / 30fps`, `hevc_amf`):

| Preset | Model | Characteristics | Speed (540p input) | Est. Speed (480p DVD) |
| :--- | :--- | :--- | :---: | :---: |
| **`sharp`** *(default)* | `4x-ClearRealityV1` | Crisp, high-clarity live-action restoration | ~13.0 fps | ~18–20 fps |
| **`strong`** | `4xNomos8k_span_otf_strong` | Strong deblur & heavy DVD compression cleanup | ~13.5 fps | ~18–20 fps |
| **`natural`** | `4xLSDIRCompactv2` | Compact architecture, natural photographic texture | ~12.5 fps | ~17–19 fps |

### Additional Gravure / Live-Action Portrait Presets (Recommended for NVIDIA / TensorRT)

| Preset | Model | Characteristics | RTX 2080 Ti (480p→1080p) |
| :--- | :--- | :--- | :---: |
| **`photo_span`** | `4xPurePhoto-Span` | Ultra-fast portrait/photo-tuned SPAN | **74.99 fps** |
| **`mosr`** | `4xNomos2_hq_mosr` | Nomos2 HQ MOSR, fast next-gen quality/speed balance | **10.33 → 11.75 fps** (`-UseCudaGraph`) |
| **`photo`** | `4xPurePhoto-RealPLSKR` | RealPLKSR, most natural skin, hair & fine texture (**recommended**) | **7.24 fps** (`s=2, cg=1`) |
| **`nomos2`** | `4xNomos2_realplksr_dysample` | RealPLKSR + DySample, fixed 256×256 tiles (`ov=12`) | **3.44 → 8.56 fps** (2 GPU + tuned) |

Comparison modes: `-ModelPreset compare` (3 fast models), `compare_gravure` (4 portrait candidates), `compare_all` (all 7).

*(Note: `4xFaceUpDAT.onnx` from the upstream ONNX repo fails to build in TensorRT 10.16 due to a hardcoded `Reshape` shape in its export, so it is excluded.)*

---

## Options Reference (`upscale.ps1`)

| Option | Default | Description |
| :--- | :---: | :--- |
| `-InputFile` | *(required)* | Input video path (`.mkv`, `.mp4`, etc.) |
| `-OutputFile` | `output\*_1080p_*.mp4` | Custom output file path |
| `-ModelPreset` | `sharp` | `sharp` / `strong` / `natural` / `photo_span` / `mosr` / `photo` / `nomos2` / `compare` / `compare_gravure` / `compare_all` |
| `-Model` | `""` | Path to a custom `.onnx` model (overrides `-ModelPreset`) |
| `-Deint` | `auto` | `auto` (30-sample `comb` check) / `single` / `single_bff` / `bob` / `bob_bff` / `none` |
| `-PreClean` | `none` | `none` / `light` (`deblock + atadenoise` pre-pass to reduce MPEG-2 blocking & shimmer) |
| `-Target30fps` | `$true` | Down-convert 60fps to 30fps (`-Target30fps:$false` to keep 60fps) |
| `-Blend` | `1.0` | AI blend weight (`0.0`–`1.0`; try `0.80`–`0.85` for a softer look) |
| `-Backend` | `auto` | `auto` / `trt` (NVIDIA TensorRT) / `cuda` (NVIDIA ORT CUDA) / `dml` (DirectML) |
| `-Resolution` | `1080p` | `1080p` (supersampled) / `native` (exact 4× model output, original SAR preserved) |
| `-DeviceId` | `0` | Single-GPU device index (also selects NVENC GPU) |
| `-GpuIds` | `""` | Parallel multi-GPU split & lossless concat (e.g. `"0,1"`) |
| `-NumStreams` | `0` | Override concurrent inference streams (`0` = preset default; `mosr` defaults to `2`) |
| `-UseCudaGraph` | `$false` | Enable CUDA Graph for TensorRT backend (+~12% on `mosr`) |
| `-Encoder` | `auto` | `auto` / `hevc_nvenc` / `h264_nvenc` / `av1_nvenc` / `hevc_amf` / `av1_amf` / `libx265` |
| `-Quality` | `20` | CQ (NVENC), CQP (AMF), or CRF (`libx265`); lower = higher quality (18–24 recommended) |
| `-Grain` | `2` | Subtle film grain strength (`0` to disable, `2`–`3` for natural skin texture) |
| `-StartSeconds` | `0` | Start timestamp (seconds) for test clips |
| `-TestSeconds` | `0` | Duration (seconds) for test clips (`0` = full video) |

---

## Credits & Third-Party Components

This repository only contains the automation scripts (`setup.ps1`, `upscale.ps1`, `pipeline.vpy`). All runtimes, plugins, and ONNX models are downloaded directly from their respective upstream sources by `setup.ps1` and remain subject to their own licenses:

- [VapourSynth](https://github.com/vapoursynth/vapoursynth)
- [vs-mlrt](https://github.com/AmusementClub/vs-mlrt) (ONNX Runtime / DirectML plugin)
- [BestSource](https://github.com/vapoursynth/bestsource)
- [VapourSynth-Bwdif](https://github.com/HomeOfVapourSynthEvolution/VapourSynth-Bwdif)
- [FFmpeg](https://ffmpeg.org/)
- ONNX models via [OpenModelDB](https://openmodeldb.info/) & [notaneimu/onnx-image-models](https://huggingface.co/notaneimu/onnx-image-models) (`4x-ClearRealityV1`, `4xNomos8k_span_otf_strong`, `4xLSDIRCompactv2`)

## License

[MIT](LICENSE)
