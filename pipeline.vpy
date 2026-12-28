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
pre_clean = _arg("pre_clean", "none").lower()  # none, hq (znedi3 deint + MDegrain2 motion-compensated denoise)
target_30fps = _arg("target_30fps", "1") == "1"
pre_scale_hd = _arg("pre_scale_hd", "1") == "1"  # If input > 600p (e.g. blurry 1080p DVD), downscale to 540p before 4x AI
blend = float(_arg("blend", "1.0"))            # 1.0 = 100% AI (crisp); 0.75-0.85 = softer/more original texture
fp16 = _arg("fp16", "1") == "1"
backend_name = _arg("backend", "dml").lower()  # dml, cuda, trt
device_id = int(_arg("device_id", "0"))
num_streams = int(_arg("num_streams", "1"))
use_cuda_graph = _arg("use_cuda_graph", "0") == "1"
tile_w = int(_arg("tile_w", "0"))              # 0 = no tiling; >0 = tile size to keep VRAM safe on smaller GPUs
tile_h = int(_arg("tile_h", "0"))
tile_overlap = int(_arg("tile_overlap", "-1"))  # -1 = default (16 if tiled, 0 otherwise)
out_w = int(_arg("out_w", "1920"))             # 0 = keep native AI output size (exact 4x)
out_h = int(_arg("out_h", "1080"))
start_sec = float(_arg("start_sec", "0"))
duration_sec = float(_arg("duration_sec", "0"))
first_frame = int(_arg("first_frame", "-1"))    # >=0 overrides start_sec/duration_sec for frame-exact parallel splits
last_frame = int(_arg("last_frame", "-1"))      # inclusive

# 1. Load video with BestSource (frame-accurate MPEG-2 / MKV / MP4)
clip = core.bs.VideoSource(source=src)
orig_h = clip.height

# 2. Deinterlace (use znedi3 when pre_clean=hq for sharper edges & less moire; otherwise Bwdif)
if pre_clean == "hq" and (not hasattr(core, "znedi3") or not hasattr(core, "mv")):
    raise RuntimeError("PreClean 'hq' requires vsznedi3 and mvtools plugins in VapourSynth plugins directory.")

if deint in ("single", "single_bff", "bob", "bob_bff"):
    field_map = {"single": 1, "single_bff": 0, "bob": 3, "bob_bff": 2}
    fld = field_map[deint]
    if pre_clean == "hq":
        clip = core.znedi3.nnedi3(clip, field=fld, nsize=4, nns=3, qual=2)
    else:
        clip = core.bwdif.Bwdif(clip, field=fld)
elif deint == "none":
    pass
else:
    raise ValueError(f"Unknown deint mode: {deint}")

# 3. Normalize to ~30fps if input was 60fps (cuts processing time & file size in half)
fps_now = clip.fps.numerator / clip.fps.denominator if clip.fps.denominator else 29.97
if target_30fps and fps_now > 45.0:
    clip = clip.std.SelectEvery(cycle=2, offsets=0)

# 3b. Optional HQ motion-compensated temporal denoise BEFORE Trim
#     (VapourSynth evaluates lazily, so only requested frames +/- 2 neighbors are processed;
#      this also preserves temporal continuity across parallel GPU split seams.)
#     Optimization: for progressive HD inputs (>600p) that will be downscaled to 540p anyway,
#     downscale to 540p BEFORE MDegrain2 (4x fewer pixels -> ~2.5x faster with clean motion vectors).
matrix_in = "170m" if orig_h <= 576 else "709"
rgb_format = vs.RGBH if fp16 else vs.RGBS
pre_scaled_before_mv = False

aspect_540 = (out_w / out_h) if (out_w > 0 and out_h > 0) else (clip.width / clip.height)
if pre_scale_hd and deint == "none" and clip.height > 600 and pre_clean == "hq":
    pre_h = 540
    pre_w = int(round(aspect_540 * pre_h / 2.0)) * 2
    clip = core.resize.Spline36(clip, width=pre_w, height=pre_h)
    pre_scaled_before_mv = True

if pre_clean == "hq":
    super_clip = core.mv.Super(clip, pel=2, sharp=2, rfilter=2)
    bv2 = core.mv.Analyse(super_clip, isb=True, delta=2, blksize=8, overlap=4, search=4)
    bv1 = core.mv.Analyse(super_clip, isb=True, delta=1, blksize=8, overlap=4, search=4)
    fv1 = core.mv.Analyse(super_clip, isb=False, delta=1, blksize=8, overlap=4, search=4)
    fv2 = core.mv.Analyse(super_clip, isb=False, delta=2, blksize=8, overlap=4, search=4)
    clip = core.mv.Degrain2(clip, super_clip, bv1, fv1, bv2, fv2, thsad=250, thsadc=250)
elif pre_clean not in ("none", "light"):
    raise ValueError(f"Unknown pre_clean mode: {pre_clean}")

# Optional trim (frame-exact split or time-based preview)
fps_trim = clip.fps.numerator / clip.fps.denominator if clip.fps.denominator else 29.97
if first_frame >= 0:
    first = max(0, min(clip.num_frames - 1, first_frame))
    last = min(clip.num_frames - 1, last_frame) if last_frame >= 0 else (clip.num_frames - 1)
    clip = clip.std.Trim(first=first, last=last)
elif start_sec > 0 or duration_sec > 0:
    first = int(round(start_sec * fps_trim))
    if duration_sec > 0:
        last = min(clip.num_frames - 1, first + int(round(duration_sec * fps_trim)) - 1)
    else:
        last = clip.num_frames - 1
    clip = clip.std.Trim(first=first, last=last)

# 4. If input is already upscaled/blurry HD (>600p), downscale to 540p so 4x AI actually restores detail
if pre_scale_hd and (not pre_scaled_before_mv) and clip.height > 600:
    # Compute 540p width preserving output aspect ratio (even multiple of 2)
    pre_h = 540
    pre_w = int(round(aspect_540 * pre_h / 2.0)) * 2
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

# 5. AI 4x Restoration & Upscale (DirectML / CUDA / TensorRT)
if backend_name == "trt":
    backend = vsmlrt.Backend.TRT(
        device_id=device_id,
        num_streams=num_streams,
        fp16=fp16,
        output_format=1 if fp16 else 0,
        use_cuda_graph=use_cuda_graph,
        static_shape=True,
    )
elif backend_name == "cuda":
    backend = vsmlrt.Backend.ORT_CUDA(
        device_id=device_id,
        num_streams=num_streams,
        fp16=fp16,
        output_format=1 if fp16 else 0,
        cudnn_benchmark=True,
    )
elif backend_name == "dml":
    backend = vsmlrt.Backend.ORT_DML(
        device_id=device_id,
        num_streams=num_streams,
        fp16=fp16,
    )
else:
    raise ValueError(f"Unknown backend: {backend_name} (expected: dml, cuda, trt)")
tilesize = (tile_w, tile_h) if (tile_w > 0 and tile_h > 0) else None
eff_overlap = tile_overlap if tile_overlap >= 0 else (16 if tilesize else 0)
overlap = (eff_overlap, eff_overlap) if tilesize else (0, 0)

def _static_onnx_hw(path: str):
    """Return (w, h) if ONNX input has fixed spatial dimensions, else None."""
    try:
        import onnx
        m = onnx.load(path, load_external_data=False)
        dims = m.graph.input[0].type.tensor_type.shape.dim
        if len(dims) == 4 and dims[2].dim_value > 0 and dims[3].dim_value > 0:
            return (int(dims[3].dim_value), int(dims[2].dim_value))
    except Exception:
        pass
    return None

def _build_static_trt_engine(onnx_path: str, dev_id: int, use_fp16: bool) -> str:
    import hashlib, subprocess, sys
    stem = os.path.splitext(os.path.basename(onnx_path))[0]
    prec = "fp16" if use_fp16 else "fp32"
    digest = hashlib.sha1(f"{onnx_path}|{os.path.getsize(onnx_path)}|{prec}".encode("utf-8")).hexdigest()[:8]
    engine_path = os.path.join(os.path.dirname(onnx_path), f"{stem}_{prec}_{digest}.engine")
    if not os.path.exists(engine_path):
        args = [
            vsmlrt.trtexec_path,
            f"--onnx={onnx_path}",
            f"--device={dev_id}",
            f"--saveEngine={engine_path}",
            "--skipInference",
            "--noTF32",
            "--builderOptimizationLevel=3",
        ]
        if use_fp16:
            args.extend([
                "--fp16",
                "--inputIOFormats=fp16:chw",
                "--outputIOFormats=fp16:chw",
            ])
        env = os.environ.copy()
        env["CUDA_MODULE_LOADING"] = "LAZY"
        subprocess.run(args, env=env, check=True, stdout=sys.stderr)
    return engine_path

static_hw = _static_onnx_hw(model_path) if backend_name == "trt" else None
if static_hw is not None:
    sw, sh = static_hw
    tilesize = (sw, sh)
    ov = tile_overlap if tile_overlap >= 0 else 16
    overlap = (ov, ov)
    engine_path = _build_static_trt_engine(model_path, device_id, fp16)
    ai_up = core.trt.Model(
        [clip_rgb],
        engine_path,
        overlap=overlap,
        tilesize=tilesize,
        device_id=device_id,
        use_cuda_graph=use_cuda_graph,
        num_streams=num_streams,
    )
else:
    ai_up = vsmlrt.inference(
        clip_rgb,
        network_path=model_path,
        tilesize=tilesize,
        overlap=overlap,
        backend=backend,
        input_name=None,
    )

# 6. Output resolution: 0x0 = native 4x (no post-AI resize); otherwise clean downsample (supersampling) to out_w x out_h + BT.709 YUV420P8
target_w = ai_up.width if out_w <= 0 else out_w
target_h = ai_up.height if out_h <= 0 else out_h

ai_yuv = core.resize.Spline36(
    ai_up,
    width=target_w,
    height=target_h,
    format=vs.YUV420P8,
    matrix_s="709",
    range_in_s="full",
    range_s="limited",
)

if 0.0 < blend < 1.0:
    base_yuv = core.resize.Spline36(
        clip_rgb,
        width=target_w,
        height=target_h,
        format=vs.YUV420P8,
        matrix_s="709",
        range_in_s="full",
        range_s="limited",
    )
    out = core.std.Merge(base_yuv, ai_yuv, weight=blend)
elif blend <= 0.0:
    out = core.resize.Spline36(
        clip_rgb,
        width=target_w,
        height=target_h,
        format=vs.YUV420P8,
        matrix_s="709",
        range_in_s="full",
        range_s="limited",
    )
else:
    out = ai_yuv

out.set_output()
