# DVD Upscaler (Windows + AMD Radeon / NVIDIA)

[English](README.md) | **日本語**

Windows 環境（**AMD Radeon / DirectML** および **NVIDIA / TensorRT・CUDA・DirectML**）で、インターレース付きの SD/DVD 実写動画や、ボケたまま 1080p 化された動画を **無料でくっきり 1080p / 30fps に復元・アップスケール** するための VapourSynth + vs-mlrt + FFmpeg パイプラインです。

---

## 主な特徴

- **AMD Radeon / NVIDIA 両対応**:
  - **NVIDIA**: 推論に `vs-mlrt` の TensorRT (`trt`・最速) または ONNX Runtime CUDA (`cuda`)、書き出しに NVENC (`hevc_nvenc` / `h264_nvenc` / `av1_nvenc`) を使用。マルチ GPU 環境では `-DeviceId` で使用 GPU を指定できます。
  - **AMD Radeon（および Intel / 汎用）**: 推論に DirectML (`dml`)、書き出しに AMD AMF (`hevc_amf` / `av1_amf`) または `libx265` を使用。
  - `setup.ps1` と `upscale.ps1` が GPU ベンダーを自動判定し、最適なバックエンドとエンコーダを選択します。
- **インターレース縞を自動除去**: ストリームのフィールド情報を自動判定し、インターレース動画（`tt`/`tb`/`bb`/`bt`）のみ `Bwdif` でデインターレース。プログレッシブ動画への二重処理を防ぎます。
- **常にクリーンな 1080p / 30fps 出力**:
  - `16:9` → `1920×1080`、`4:3` → `1440×1080` に自動固定（意図せず 4K になる事故を防止）。
  - 60fps 入力はデフォルトで 30fps に統一し、処理時間とファイルサイズを半減（`-Target30fps:$false` で 60fps 維持も可能）。
  - すでに 1080p に引き伸ばされたボケ動画（高さ > 600px）を入力した場合は、内部で一度 540p 相当に落としてから 4x AI 復元 → 1080p へスーパーサンプリング縮小します。
- **実写向けの自然な仕上がり**: 4x 実写復元モデル 3種類に加え、`BT.601 → BT.709` の適正色空間変換、元映像とのブレンド調整、極薄フィルムグレイン追加により、肌がのっぺりするのを防ぎます。
- **10秒・3モデル一括比較モード**: `-ModelPreset compare` で同じ 10 秒間を 3 モデルすべてで出力し、好みの画質を選んでから本番変換できます。
- **互換バージョン固定の自動セットアップ**: VapourSynth **R74** + BestSource **R16** + Bwdif **r4.1** + vs-mlrt **v15.16** を独立した `.venv` に自動構築します（VapourSynth R82 以降の API 3 非対応によるプラグイン起動エラーを回避）。

---

## 動作要件

- **OS**: Windows 10 / 11 (64bit)
- **GPU**:
  - **AMD / Intel**: DirectX 12 対応 GPU（**AMD Radeon RX 7600 8GB** にて検証済み）
  - **NVIDIA**: GeForce GTX/RTX シリーズ（`setup.ps1` が CUDA 13.2 + cuDNN + TensorRT ランタイムを自動導入。**RTX 2080 Ti 11GB** にて検証）
- **前提ツール**: [`uv`](https://docs.astral.sh/uv/)、[`FFmpeg`](https://ffmpeg.org/)、[`7-Zip`](https://www.7-zip.org/)
  - `setup.ps1` が自動で有無をチェックし、未導入時は導入コマンドを案内します（`-InstallDeps` 指定で `winget` 自動インストールも可能）。

---

## クイックスタート

### 1. クローン＆セットアップ

```powershell
git clone https://github.com/hechiMa456/dvd-upscaler-radeon.git
cd dvd-upscaler-radeon
.\setup.ps1
```

前提ツール（`uv` / `FFmpeg` / `7-Zip`）が未導入の場合は、案内された `winget` コマンドを実行するか、以下で自動導入できます：

```powershell
.\setup.ps1 -InstallDeps
```

*(自動導入後はターミナルを再起動し、もう一度 `.\setup.ps1` を実行してください)*

### 2. まずは 10秒・3モデル一括比較

開始 60 秒地点から 10 秒間を切り出し、3モデル（`sharp` / `strong` / `natural`）をまとめて出力します：

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -ModelPreset compare -StartSeconds 60 -TestSeconds 10
```

`output/` フォルダに以下の 3 本が生成されます：
- `*_1080p_sharp_test10s.mp4`
- `*_1080p_strong_test10s.mp4`
- `*_1080p_natural_test10s.mp4`

### 3. 本番変換（フル尺）

好みのプリセットが決まったら実行します（デフォルトは `sharp`、バックエンド・エンコーダは自動選択）：

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv"
```

バックエンドや使用 GPU（マルチ GPU 時）、エンコーダを明示指定することもできます：

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Backend trt -DeviceId 0 -Encoder hevc_nvenc
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Backend cuda -Encoder hevc_nvenc
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Backend dml -Encoder libx265
```

---

## モデルプリセットと実測速度

**AMD Ryzen 7 7700 + AMD Radeon RX 7600 (8GB)** での実測値（`540p → 4x DirectML FP16 → 1080p / 30fps`, `hevc_amf`）：

| プリセット | モデル | 特徴 | 実測速度 (540p入力) | 目安 (480p DVD入力) |
| :--- | :--- | :--- | :---: | :---: |
| **`sharp`** *(デフォルト)* | `4x-ClearRealityV1` | くっきり高精細な実写復元 | 約 13.0 fps | 約 18〜20 fps |
| **`strong`** | `4xNomos8k_span_otf_strong` | ボケ除去・DVD圧縮ノイズ低減に強い | 約 13.5 fps | 約 18〜20 fps |
| **`natural`** | `4xLSDIRCompactv2` | Compact系・自然な写真寄りディテール | 約 12.5 fps | 約 17〜19 fps |

### グラビア・実写人物向け追加プリセット（NVIDIA / TensorRT 推奨）

| プリセット | モデル | 特徴 | RTX 2080 Ti 実測 (480p→1080p) |
| :--- | :--- | :--- | :---: |
| **`photo_span`** | `4xPurePhoto-Span` | SPAN系・超高速なポートレート/写真向け | **74.99 fps** |
| **`mosr`** | `4xNomos2_hq_mosr` | Nomos2系・高速な次世代バランス型 | **10.33 → 11.75 fps** (`-UseCudaGraph`) |
| **`photo`** | `4xPurePhoto-RealPLSKR` | RealPLKSR系・肌/髪/砂浜が最も自然（**推奨**） | **7.24 fps** (`s=2, cg=1`) |
| **`nomos2`** | `4xNomos2_realplksr_dysample` | RealPLKSR + DySample・固定256タイル (`ov=12`) | **3.44 fps → 8.56 fps** (2 GPU 並列+最適化) |

一括比較モード: `-ModelPreset compare`（軽量3種）/ `compare_gravure`（追加4種）/ `compare_all`（全7種）

※ `4xFaceUpDAT.onnx`（配布元版）は ONNX 内の `Reshape` が `64×64` 固定相当になっており TensorRT 10.16 ではビルド不可のため除外しています。

---

## オプション一覧（`upscale.ps1`）

| オプション | デフォルト | 説明 |
| :--- | :---: | :--- |
| `-InputFile` | *(必須)* | 入力動画ファイルのパス（`.mkv`, `.mp4` 等） |
| `-OutputFile` | `output\*_1080p_*.mp4` | 出力ファイルパスを明示指定 |
| `-ModelPreset` | `sharp` | `sharp` / `strong` / `natural` / `photo_span` / `mosr` / `photo` / `nomos2` / `compare` / `compare_gravure` / `compare_all` |
| `-Model` | `""` | 任意の `.onnx` モデルパスを指定（`-ModelPreset` を上書き） |
| `-Deint` | `auto` | `auto`（30点 `comb` 実測判定）/ `single` / `single_bff` / `bob` / `bob_bff` / `none` |
| `-PreClean` | `none` | `none` / `light`（`deblock + atadenoise` 前処理。MPEG-2 ブロック・揺れ低減） |
| `-Target30fps` | `$true` | 60fps 入力を 30fps 化（`-Target30fps:$false` で 60fps 維持） |
| `-Blend` | `1.0` | AI出力のブレンド率（`0.0`〜`1.0`。少し柔らかくするなら `0.80`〜`0.85`） |
| `-Backend` | `auto` | `auto` / `trt` (NVIDIA TensorRT) / `cuda` (NVIDIA ORT CUDA) / `dml` (DirectML) |
| `-Resolution` | `1080p` | `1080p`（縮小スーパーサンプリング）/ `native`（AI 等倍 4×・元 SAR 維持） |
| `-DeviceId` | `0` | 単一 GPU 実行時の GPU 番号（NVENC の `-gpu` にも連動） |
| `-GpuIds` | `""` | マルチ GPU 並列実行（例: `"0,1"` でフレーム 2 分割＋無劣化結合） |
| `-NumStreams` | `0` | 推論ストリーム数の上書き（`0` でプリセット既定値、`mosr` は `2`） |
| `-UseCudaGraph` | `$false` | TensorRT バックエンドで CUDA Graph を有効化（`mosr` で約 +12%） |
| `-Encoder` | `auto` | `auto` / `hevc_nvenc` / `h264_nvenc` / `av1_nvenc` / `hevc_amf` / `av1_amf` / `libx265` |
| `-Quality` | `20` | NVENC の CQ / AMF の CQP / `libx265` の CRF（小さいほど高画質・大容量、目安 `18`〜`24`） |
| `-Grain` | `2` | 極薄フィルムグレイン強度（`0` で無効、`2`〜`3` で自然な肌質） |
| `-StartSeconds` | `0` | テスト切り出しの開始秒 |
| `-TestSeconds` | `0` | テスト切り出しの長さ（秒、`0` でフル尺） |

---

## クレジット・外部コンポーネント

本リポジトリに含まれるのは自動化スクリプト（`setup.ps1`, `upscale.ps1`, `pipeline.vpy`）のみです。ランタイム・プラグイン・ONNX モデルは `setup.ps1` 実行時に各配布元から直接ダウンロードされ、それぞれのライセンスに従います。

- [VapourSynth](https://github.com/vapoursynth/vapoursynth)
- [vs-mlrt](https://github.com/AmusementClub/vs-mlrt)（ONNX Runtime / DirectML プラグイン）
- [BestSource](https://github.com/vapoursynth/bestsource)
- [VapourSynth-Bwdif](https://github.com/HomeOfVapourSynthEvolution/VapourSynth-Bwdif)
- [FFmpeg](https://ffmpeg.org/)
- ONNX モデル: [OpenModelDB](https://openmodeldb.info/) & [notaneimu/onnx-image-models](https://huggingface.co/notaneimu/onnx-image-models)（`4x-ClearRealityV1`, `4xNomos8k_span_otf_strong`, `4xLSDIRCompactv2`）

## ライセンス

[MIT](LICENSE)
