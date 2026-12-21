# DVD Upscaler (Windows + DirectML / AMD Radeon)

[English](README.md) | **日本語**

Windows 環境（特に **AMD Radeon / DirectML**）で、インターレース付きの SD/DVD 実写動画や、ボケたまま 1080p 化された動画を **無料でくっきり 1080p / 30fps に復元・アップスケール** するための VapourSynth + ONNX Runtime (DirectML) + FFmpeg パイプラインです。

**AMD Radeon RX 7600 (8GB)** にて実機検証済みです（CUDA / TensorRT 不要）。

---

## 主な特徴

- **AMD Radeon 対応（DirectML FP16 + AMF）**: 推論に `vs-mlrt`（ONNX Runtime DirectML）、書き出しに AMD ハードウェアエンコーダ（`hevc_amf` / `av1_amf`）を使用。他社 GPU（NVIDIA / Intel）でも推論は DirectML で動作し、エンコーダに `-Encoder libx265` を指定すれば利用できます。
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
- **GPU**: DirectX 12 対応 GPU（**AMD Radeon RX 7600 8GB** にて検証済み）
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

好みのプリセットが決まったら実行します（デフォルトは `sharp`）：

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv"
```

AMD 以外の GPU をお使いの場合は、CPU エンコーダ（`libx265`）を指定してください：

```powershell
.\upscale.ps1 -InputFile "C:\path\to\video.mkv" -Encoder libx265
```

---

## モデルプリセットと実測速度

**AMD Ryzen 7 7700 + AMD Radeon RX 7600 (8GB)** での実測値（`540p → 4x DirectML FP16 → 1080p / 30fps`, `hevc_amf`）：

| プリセット | モデル | 特徴 | 実測速度 (540p入力) | 目安 (480p DVD入力) |
| :--- | :--- | :--- | :---: | :---: |
| **`sharp`** *(デフォルト)* | `4x-ClearRealityV1` | くっきり高精細な実写復元 | 約 13.0 fps | 約 18〜20 fps |
| **`strong`** | `4xNomos8k_span_otf_strong` | ボケ除去・DVD圧縮ノイズ低減に強い | 約 13.5 fps | 約 18〜20 fps |
| **`natural`** | `4xLSDIRCompactv2` | Compact系・自然な写真寄りディテール | 約 12.5 fps | 約 17〜19 fps |

---

## オプション一覧（`upscale.ps1`）

| オプション | デフォルト | 説明 |
| :--- | :---: | :--- |
| `-InputFile` | *(必須)* | 入力動画ファイルのパス（`.mkv`, `.mp4` 等） |
| `-OutputFile` | `output\*_1080p_*.mp4` | 出力ファイルパスを明示指定 |
| `-ModelPreset` | `sharp` | `sharp` / `strong` / `natural` / `compare` |
| `-Model` | `""` | 任意の `.onnx` モデルパスを指定（`-ModelPreset` を上書き） |
| `-Deint` | `auto` | `auto` / `single` (30p TFF) / `single_bff` / `bob` (60p TFF) / `bob_bff` / `none` |
| `-Target30fps` | `$true` | 60fps 入力を 30fps 化（`-Target30fps:$false` で 60fps 維持） |
| `-Blend` | `1.0` | AI出力のブレンド率（`0.0`〜`1.0`。少し柔らかくするなら `0.80`〜`0.85`） |
| `-Encoder` | `hevc_amf` | `hevc_amf` / `av1_amf` / `libx265` |
| `-Quality` | `20` | AMF の CQP / `libx265` の CRF（小さいほど高画質・大容量、目安 `18`〜`24`） |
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
