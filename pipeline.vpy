import os
import vapoursynth as vs
import vsmlrt

core = vs.core


def _arg(name: str, default: str = "") -> str:
    val = globals().get(name, default)
    if isinstance(val, bytes):
        return val.decode("utf-8")
    return str(val)


src = _arg("src")
if not src:
    raise ValueError("Missing required argument: src")

base_dir = os.path.dirname(os.path.abspath(__file__))
model_path = _arg("model", os.path.join(base_dir, "models", "4x-ClearRealityV1-fp32-opset17.onnx"))
deint = _arg("deint", "none").lower()          # none, single (30p TFF), single_bff (30p BFF), bob (60p TFF), bob_bff
target_30fps = _arg("target_30fps", "1") == "1"
pre_scale_hd = _arg("pre_scale_hd", "1") == "1"  # If input > 600p (e.g. blurry 1080p DVD), downscale to 540p before 4x AI
blend = float(_arg("blend", "1.0"))            # 1.0 = 100% AI (crisp); 0.75-0.85 = softer/more original texture
fp16 = _arg("fp16", "1") == "1"
device_id = int(_arg("device_id", "0"))
num_streams = int(_arg("num_streams", "1"))
tile_w = int(_arg("tile_w", "0"))              # 0 = no tiling; >0 = tile size to keep VRAM safe on 8GB GPU
tile_h = int(_arg("tile_h", "0"))
out_w = int(_arg("out_w", "1920"))
out_h = int(_arg("out_h", "1080"))
start_sec = float(_arg("start_sec", "0"))
duration_sec = float(_arg("duration_sec", "0"))

# 1. Load video with BestSource (frame-accurate MPEG-2 / MKV / MP4)
clip = core.bs.VideoSource(source=src)
orig_h = clip.height

# Optional trim BEFORE heavy processing (fast 10s preview/comparison)
fps_in = clip.fps.numerator / clip.fps.denominator if clip.fps.denominator else 29.97
if start_sec > 0 or duration_sec > 0:
    first = int(round(start_sec * fps_in))
    if duration_sec > 0:
        last = min(clip.num_frames - 1, first + int(round(duration_sec * fps_in)) - 1)
    else:
        last = clip.num_frames - 1
    clip = clip.std.Trim(first=first, last=last)

# 2. Deinterlace (only when needed; decided by upscale.ps1 auto-detection or manual override)
if deint == "single":
    clip = core.bwdif.Bwdif(clip, field=1)
elif deint == "single_bff":
    clip = core.bwdif.Bwdif(clip, field=0)
elif deint == "bob":
    clip = core.bwdif.Bwdif(clip, field=3)
elif deint == "bob_bff":
    clip = core.bwdif.Bwdif(clip, field=2)
elif deint == "none":
    pass
else:
    raise ValueError(f"Unknown deint mode: {deint}")

# 3. Normalize to ~30fps if input was 60fps (cuts processing time & file size in half)
fps_now = clip.fps.numerator / clip.fps.denominator if clip.fps.denominator else 29.97
if target_30fps and fps_now > 45.0:
    clip = clip.std.SelectEvery(cycle=2, offsets=0)

# 4. If input is already upscaled/blurry HD (>600p), downscale to 540p so 4x AI actually restores detail
matrix_in = "170m" if orig_h <= 576 else "709"
rgb_format = vs.RGBH if fp16 else vs.RGBS

if pre_scale_hd and clip.height > 600:
    # Compute 540p width preserving output aspect ratio (even multiple of 2)
    pre_h = 540
    pre_w = int(round((out_w / out_h) * pre_h / 2.0)) * 2
    clip_rgb = core.resize.Spline36(
        clip,
        width=pre_w,
        height=pre_h,
        format=rgb_format,
        matrix_in_s=matrix_in,
        range_in_s="limited",
        range_s="full",
    )
else:
    clip_rgb = core.resize.Bicubic(
        clip,
        format=rgb_format,
        matrix_in_s=matrix_in,
        range_in_s="limited",
        range_s="full",
    )

# 5. AI 4x Restoration & Upscale via DirectML (AMD RX 7600)
backend = vsmlrt.Backend.ORT_DML(
    device_id=device_id,
    num_streams=num_streams,
    fp16=fp16,
)
tilesize = (tile_w, tile_h) if (tile_w > 0 and tile_h > 0) else None
overlap = (16, 16) if tilesize else (0, 0)

ai_up = vsmlrt.inference(
    clip_rgb,
    network_path=model_path,
    tilesize=tilesize,
    overlap=overlap,
    backend=backend,
)

# 6. Downsample 4x output cleanly to 1080p (supersampling -> crisp & natural) + BT.709 YUV420P8
ai_yuv = core.resize.Spline36(
    ai_up,
    width=out_w,
    height=out_h,
    format=vs.YUV420P8,
    matrix_s="709",
    range_in_s="full",
    range_s="limited",
)

if 0.0 < blend < 1.0:
    base_yuv = core.resize.Spline36(
        clip_rgb,
        width=out_w,
        height=out_h,
        format=vs.YUV420P8,
        matrix_s="709",
        range_in_s="full",
        range_s="limited",
    )
    out = core.std.Merge(base_yuv, ai_yuv, weight=blend)
elif blend <= 0.0:
    out = core.resize.Spline36(
        clip_rgb,
        width=out_w,
        height=out_h,
        format=vs.YUV420P8,
        matrix_s="709",
        range_in_s="full",
        range_s="limited",
    )
else:
    out = ai_yuv

out.set_output()
