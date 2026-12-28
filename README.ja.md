# DVD Upscaler (Windows + AMD Radeon / NVIDIA)

[English](README.md) | **日本語**

Windows 環境（**AMD Radeon / DirectML** および **NVIDIA / TensorRT・CUDA・DirectML**）で、インターレース付きの SD/DVD 実写動画を **自然かつ高速に 1080p / 30fps へ復元・アップスケール** するための VapourSynth + vs-mlrt + FFmpeg パイプラインです。

---

## デフォルト構成（`photo_span` + `hq`）

SPAN系・Compact系・RealPLKSR系・動画拡散VSRまで横並び比較したうえで、**画質の自然さ・横縞抑制・チラつき低減・処理速度（タイパ）** が最もバランス良い構成に一本化しています。

- **デインターレース＆時間方向前処理（`-PreClean hq`・既定）**: **NNEDI3（`znedi3`）＋動き補償時間デノイズ（`MDegrain2`）**。解像感を残しつつエイリアシング・GOP揺れ・チラつきを低減します（分割継ぎ目を跨ぐ前のフレームも参照）。
- **AI 4x 復元（`-ModelPreset photo_span`・既定）**: **`4xPurePhoto-Span`**。人物の肌・髪・自然物の階調を壊しにくく、横縞モアレやAI特有の誇張が出にくい超高速 SPAN モデルです。
- **仕上げ**: `1080p` スーパーサンプリング（`SAR 1:1`, BT.709タグ3種）、`-Blend 0.90`、`-Grain 1`、ハードウェアエンコード（`hevc_nvenc` / `hevc_amf` / `libx265`）。

**RTX 2080 Ti（単一 GPU / `480p → 1080p / 30fps` / `TRT FP16 + CUDA Graph`）実測**:
- **62,938 フレーム（35分DVD）** を **21分28秒（実効 `49.27 fps`）** で完走。
- `photo_span + hq` は CPU 側の `znedi3 + MDegrain2` がボトルネックになるため、**1 GPU 実行の方が 2 GPU 並列より高速かつ電源負荷も半減して安全** です。

---

## 動作要件

- **OS**: Windows 10 / 11 (64bit)
- **GPU**:
  - **NVIDIA**: GeForce GTX/RTX シリーズ（`setup.ps1` が CUDA 13.2 + cuDNN + TensorRT ランタイムを自動導入）
  - **AMD / Intel**: DirectX 12 対応 GPU（DirectML バックエンド）
- **前提ツール**: [`uv`](https://docs.astral.sh/uv/)、[`FFmpeg`](https://ffmpeg.org/)、[`7-Zip`](https://www.7-zip.org/)（未導入時は `-InstallDeps` で自動導入可能。7-Zip がなければ `7zr.exe` を自動取得）

---

## クイックスタート

### 1. クローン＆セットアップ

```powershell
git clone https://github.com/hechiMa456/dvd-upscaler-radeon.git
cd dvd-upscaler-radeon
.\setup.ps1
```

`uv` や `ffmpeg` が未導入の場合は `.\setup.ps1 -InstallDeps` を実行し、ターミナルを再起動後にもう一度 `.\setup.ps1` を実行してください。

### 2. 10秒プレビュー確認

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -StartSeconds 60 -TestSeconds 10 -UseCudaGraph
```

### 3. 本番変換（フル尺）

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -UseCudaGraph
```

---

## オプション一覧（`upscale.ps1`）

| オプション | デフォルト | 説明 |
| :--- | :---: | :--- |
| `-InputFile` | *(必須)* | 入力動画ファイル（`.mkv`, `.mp4` 等） |
| `-OutputFile` | `output\*_1080p_*.mp4` | 出力ファイルパスの明示指定 |
| `-ModelPreset` | `photo_span` | `photo_span`（`4xPurePhoto-Span`） |
| `-Model` | `""` | 任意の `.onnx` モデルパス（`-ModelPreset` を上書き） |
| `-Deint` | `auto` | `auto`（30点 `comb` 実測判定）/ `single` / `single_bff` / `bob` / `bob_bff` / `none` |
| `-PreClean` | `hq` | `hq`（`znedi3 + MDegrain2`）/ `light`（`deblock + atadenoise`）/ `none`（`bwdif`のみ） |
| `-Target30fps` | `$true` | 60fps 入力を 30fps 化（`-Target30fps:$false` で 60fps 維持） |
| `-Blend` | `0.90` | AI出力ブレンド率（`0.0`〜`1.0`） |
| `-Backend` | `auto` | `auto` / `trt` / `cuda` / `dml` |
| `-Resolution` | `1080p` | `1080p`（縮小スーパーサンプリング `SAR 1:1`）/ `native`（AI 等倍 4×） |
| `-DeviceId` | `0` | 単一 GPU 実行時の GPU 番号（NVENC の `-gpu` にも連動） |
| `-GpuIds` | `""` | マルチ GPU 並列実行（例: `"0,1"`。`photo_span + hq` は 1 GPU 推奨） |
| `-NumStreams` | `0` | 推論ストリーム数の上書き（`0` = 既定 `2`） |
| `-UseCudaGraph` | `$false` | TensorRT バックエンドで CUDA Graph を有効化 |
| `-Encoder` | `auto` | `auto` / `hevc_nvenc` / `h264_nvenc` / `av1_nvenc` / `hevc_amf` / `av1_amf` / `libx265` |
| `-Quality` | `20` | CQ (NVENC) / CQP (AMF) / CRF (`libx265`) |
| `-Grain` | `1` | 極薄フィルムグレイン強度（`0` で無効） |
| `-StartSeconds` | `0` | テスト切り出し開始秒 |
| `-TestSeconds` | `0` | テスト切り出し長さ（秒、`0` でフル尺） |

---

## クレジット・外部コンポーネント

- [VapourSynth](https://github.com/vapoursynth/vapoursynth) (R74)
- [vs-mlrt](https://github.com/AmusementClub/vs-mlrt) (v15.16)
- [BestSource](https://github.com/vapoursynth/bestsource) (R16)
- [VapourSynth-Bwdif](https://github.com/HomeOfVapourSynthEvolution/VapourSynth-Bwdif) (r4.1)
- [vapoursynth-mvtools](https://github.com/dubhatervapoursynth/vapoursynth-mvtools) (v24)
- [znedi3](https://github.com/sekrit-twc/znedi3) (r3.3)
- [FFmpeg](https://ffmpeg.org/)
- モデル: `4xPurePhoto-Span.onnx`（[OpenModelDB](https://openmodeldb.info/) & [notaneimu/onnx-image-models](https://huggingface.co/notaneimu/onnx-image-models)）

## ライセンス

[MIT](LICENSE)
