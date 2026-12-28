param(
    [Parameter(Mandatory = $true)]
    [string]$InputFile,

    [string]$OutputFile = "",

    # Model preset:
    #   sharp           : 4x-ClearRealityV1 (fast & crisp live-action 4x -> 1080p)
    #   strong          : 4xNomos8k_span_otf_strong (fast & heavy deblur/compression cleanup 4x -> 1080p)
    #   natural         : 4xLSDIRCompactv2 (fast Compact architecture, natural photographic detail 4x -> 1080p)
    #   photo_span      : 4xPurePhoto-Span (ultra-fast portrait/photo-tuned SPAN 4x -> 1080p)
    #   photo           : 4xPurePhoto-RealPLSKR (RealPLKSR, natural skin & hair texture)
    #   nomos2          : 4xNomos2_realplksr_dysample (RealPLKSR + DySample, clean portraits with less grid artifact)
    #   mosr            : 4xNomos2_hq_mosr (fast next-gen Nomos2 balance)
    #   compare         : run original 3 fast models (sharp, strong, natural)
    #   compare_gravure : run 4 gravure/live-action candidates (photo_span, mosr, photo, nomos2)
    #   compare_all     : run ALL 7 working models for side-by-side comparison
    [ValidateSet("sharp", "strong", "natural", "photo_span", "photo", "nomos2", "mosr", "compare", "compare_gravure", "compare_all")]
    [string]$ModelPreset = "sharp",

    # Custom ONNX model path (overrides ModelPreset if set)
    [string]$Model = "",

    # Deinterlace mode: auto (detect from stream), single (30p TFF), single_bff, bob (60p TFF), none
    [ValidateSet("auto", "single", "single_bff", "bob", "bob_bff", "none")]
    [string]$Deint = "auto",

    # Keep 30fps (default: true -> half time & size; set -Target30fps:$false to keep 60fps)
    [bool]$Target30fps = $true,

    # AI blend weight (0.0 - 1.0). Default 1.0 for maximum clarity; try 0.80-0.85 if too strong.
    [double]$Blend = 1.0,

    # Inference backend:
    #   auto : detect GPU & installed plugins (NVIDIA -> trt/cuda/dml, AMD/Intel -> dml)
    #   dml  : ONNX Runtime DirectML (AMD / Intel / NVIDIA)
    #   cuda : ONNX Runtime CUDA (NVIDIA, requires CUDA runtime setup)
    #   trt  : TensorRT (NVIDIA, fastest, builds & caches .engine on first run)
    [ValidateSet("auto", "dml", "cuda", "trt")]
    [string]$Backend = "auto",

    # Output resolution:
    #   1080p  : supersampled 1920x1080 (16:9) or 1440x1080 (4:3), SAR 1:1 (default)
    #   native : exact 4x AI output (e.g. 2880x1920 for 720x480 DVD) preserving original SAR/DAR
    [ValidateSet("1080p", "native")]
    [string]$Resolution = "1080p",

    # GPU device index (0 = first GPU; used for single-GPU runs)
    [int]$DeviceId = 0,

    # Parallel multi-GPU device list (e.g. -GpuIds "0,1" splits frames evenly across both GPUs and concats losslessly)
    [string]$GpuIds = "",

    # Override concurrent inference streams (0 = preset default)
    [int]$NumStreams = 0,

    # Enable CUDA Graph for TensorRT backend (may improve speed; disable if unstable)
    [switch]$UseCudaGraph,

    # Encoder:
    #   auto       : NVIDIA -> hevc_nvenc, AMD -> hevc_amf, others -> libx265
    #   hevc_nvenc : fast NVIDIA HW HEVC
    #   h264_nvenc : fast NVIDIA HW H.264
    #   av1_nvenc  : NVIDIA HW AV1 (RTX 40-series / Ada and newer)
    #   hevc_amf   : fast AMD HW HEVC
    #   av1_amf    : AMD HW AV1
    #   libx265    : CPU best compression
    [ValidateSet("auto", "hevc_nvenc", "h264_nvenc", "av1_nvenc", "hevc_amf", "av1_amf", "libx265")]
    [string]$Encoder = "auto",

    # Quality (NVENC CQ / AMF CQP: 18-24, lower=better; libx265 CRF: 18-22)
    [int]$Quality = 20,

    # Pre-clean filter before AI inference (reduces MPEG-2 blockiness & GOP pumping / shimmering):
    #   none  : feed source directly (default)
    #   light : deblock + motion-adaptive temporal denoise (atadenoise) via lossless FFV1 intermediate
    #   hq    : znedi3 (NNEDI3) deinterlace + MDegrain2 motion-compensated temporal denoise in VapourSynth
    [ValidateSet("none", "light", "hq")]
    [string]$PreClean = "none",

    # Subtle film grain strength (0 = off, 2 = subtle natural skin texture)
    [int]$Grain = 2,

    # Test mode: process only a short clip (seconds)
    [double]$StartSeconds = 0,
    [double]$TestSeconds = 0,

    # Internal / advanced options for frame-exact parallel chunk workers
    [int]$FirstFrame = -1,
    [int]$LastFrame = -1,
    [switch]$NoAudio
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$vspipe = Join-Path $scriptDir ".venv\Lib\site-packages\vapoursynth\vspipe.exe"
$plugDir = Join-Path $scriptDir ".venv\Lib\site-packages\vapoursynth\plugins"
$pipeline = Join-Path $scriptDir "pipeline.vpy"

function Detect-GpuVendor {
    if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
        return "nvidia"
    }
    try {
        $gpus = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue
        foreach ($g in $gpus) {
            if ($g.Name -match "NVIDIA") { return "nvidia" }
        }
        foreach ($g in $gpus) {
            if ($g.Name -match "AMD|Radeon") { return "amd" }
        }
    } catch {}
    return "other"
}

function Test-FfmpegEncoder([string]$Name) {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = & ffmpeg -hide_banner -encoders 2>&1 | Out-String
        return ($out -match "\b$([regex]::Escape($Name))\b")
    } finally {
        $ErrorActionPreference = $prevEap
    }
}

$gpuVendor = Detect-GpuVendor
$gpuList = @()
if ($GpuIds) {
    $gpuList = @($GpuIds -split '[,\s]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
}

# Resolve inference backend
$resolvedBackend = $Backend
if ($resolvedBackend -eq "auto") {
    $hasCudaRuntime = Test-Path (Join-Path $plugDir "vsmlrt-cuda")
    $hasTrt = (Test-Path (Join-Path $plugDir "vstrt.dll")) -and $hasCudaRuntime
    $hasOrtCuda = (Test-Path (Join-Path $plugDir "vsort\onnxruntime_providers_cuda.dll")) -and $hasCudaRuntime
    if ($gpuVendor -eq "nvidia" -and $hasTrt) {
        $resolvedBackend = "trt"
    } elseif ($gpuVendor -eq "nvidia" -and $hasOrtCuda) {
        $resolvedBackend = "cuda"
    } else {
        $resolvedBackend = "dml"
    }
}

# Resolve encoder
$resolvedEncoder = $Encoder
if ($resolvedEncoder -eq "auto") {
    if ($gpuVendor -eq "nvidia" -and (Test-FfmpegEncoder "hevc_nvenc")) {
        $resolvedEncoder = "hevc_nvenc"
    } elseif ($gpuVendor -eq "amd" -and (Test-FfmpegEncoder "hevc_amf")) {
        $resolvedEncoder = "hevc_amf"
    } else {
        $resolvedEncoder = "libx265"
    }
}

if (-not (Test-Path $InputFile)) {
    throw "Input file not found: $InputFile"
}
$InputFile = (Resolve-Path $InputFile).Path

# Probe input metadata
$probeJson = & ffprobe -v error -select_streams v:0 -show_entries stream=width,height,sample_aspect_ratio,display_aspect_ratio,r_frame_rate,field_order,codec_name -show_entries format=duration -of json $InputFile | ConvertFrom-Json
$stream = $probeJson.streams[0]
$inW = [int]$stream.width
$inH = [int]$stream.height
$sar = if ($stream.sample_aspect_ratio -and $stream.sample_aspect_ratio -ne "0:1") { $stream.sample_aspect_ratio } else { "1:1" }
$dar = $stream.display_aspect_ratio
$fieldOrder = if ($stream.field_order) { $stream.field_order.ToLower() } else { "unknown" }

# Compute numeric DAR to reliably distinguish 16:9 vs 4:3
$darRatio = 0.0
if ($dar -match '^(\d+):(\d+)$') {
    $darRatio = [double]$Matches[1] / [double]$Matches[2]
} else {
    $darRatio = [double]$inW / [double]$inH
}

if ($Resolution -eq "native") {
    $outW = 0; $outH = 0
    $resLabel = "native4x"
    $resDisplay = "native 4x (SAR $sar)"
} else {
    if ($darRatio -ge 1.5) {
        $outW = 1920; $outH = 1080
    } else {
        $outW = 1440; $outH = 1080
    }
    $resLabel = "1080p"
    $resDisplay = "${outW}x${outH}"
}

# Auto-detect deinterlace mode (samples ~30 frames via BestSource comb score so sparse idet doesn't miss moving scenes)
$resolvedDeint = $Deint
$deintNote = ""
if ($Deint -eq "auto") {
    if ($fieldOrder -in @("tt", "tb", "bb", "bt")) {
        $vsPy = Join-Path $scriptDir ".venv\Scripts\python.exe"
        $combChecked = 0; $combHit = 0; $maxComb = 0.0
        if (Test-Path $vsPy) {
            $combCode = @'
import os, vapoursynth as vs, numpy as np
core = vs.core
c = core.bs.VideoSource(source=os.environ['DVD_COMB_SRC'])
n = c.num_frames
step = max(1, n // 30)
hits = 0; total = 0; mx = 0.0
for i in range(0, n, step):
    y = np.asarray(c.get_frame(i)[0], dtype=np.float32)
    d1 = np.abs(y[1:-1] - y[:-2]) + np.abs(y[1:-1] - y[2:])
    d2 = np.abs(y[2:] - y[:-2])
    s = float(np.mean(np.maximum(0, d1 - d2 - 5)))
    total += 1
    if s > mx: mx = s
    if s > 0.5: hits += 1
print(f'COMB:{hits}:{total}:{mx:.3f}')
'@
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                $env:DVD_COMB_SRC = $InputFile
                $combOut = $combCode | & $vsPy - 2>&1 | Out-String
            } finally {
                Remove-Item Env:DVD_COMB_SRC -ErrorAction SilentlyContinue
                $ErrorActionPreference = $prevEap
            }
            if ($combOut -match 'COMB:(\d+):(\d+):([\d.]+)') {
                $combHit = [int]$Matches[1]
                $combChecked = [int]$Matches[2]
                $maxComb = [double]$Matches[3]
            }
        }
        $combRatio = if ($combChecked -gt 0) { $combHit / [double]$combChecked } else { 1.0 }
        if ($combChecked -gt 0 -and $combRatio -lt 0.05 -and $maxComb -lt 0.8) {
            $resolvedDeint = "none"
            $deintNote = " (comb check: progressive $combHit/$combChecked, max=$maxComb)"
        } elseif ($fieldOrder -in @("tt", "tb")) {
            $resolvedDeint = if ($Target30fps) { "single" } else { "bob" }
            $deintNote = if ($combChecked -gt 0) { " (comb check: $combHit/$combChecked >0.5, max=$maxComb)" } else { " (header '$fieldOrder')" }
        } else {
            $resolvedDeint = if ($Target30fps) { "single_bff" } else { "bob_bff" }
            $deintNote = if ($combChecked -gt 0) { " (comb check: $combHit/$combChecked >0.5, max=$maxComb)" } else { " (header '$fieldOrder')" }
        }
    } else {
        $resolvedDeint = "none"
    }
}

Write-Host "=== Input Info ===" -ForegroundColor Cyan
Write-Host "File      : $InputFile"
Write-Host "Codec     : $($stream.codec_name) | ${inW}x${inH} | DAR: $dar ($([math]::Round($darRatio,2))) | FPS: $($stream.r_frame_rate) | Field: $fieldOrder"
Write-Host "Auto Plan : GPU=$gpuVendor (dev $(if ($gpuList.Count -gt 1) { $gpuList -join ',' } else { $DeviceId })) | Backend=$resolvedBackend | Encoder=$resolvedEncoder | Deint=$resolvedDeint$deintNote | PreClean=$PreClean | Blend=$Blend | 30fps=$Target30fps | Pre540p=$($inH -gt 600) | Output=$resDisplay" -ForegroundColor Yellow

# Optional lossless pre-clean intermediate (bwdif + weak deblock + atadenoise)
$processInput = $InputFile
$processDeint = $resolvedDeint
$processStart = $StartSeconds
$processTest  = $TestSeconds
$cleanTemp    = ""
if ($PreClean -eq "light" -and $FirstFrame -lt 0) {
    $cleanDir = Join-Path $scriptDir "output"
    New-Item -ItemType Directory -Force -Path $cleanDir | Out-Null
    $baseTmp = [System.IO.Path]::GetFileNameWithoutExtension($InputFile)
    $cleanTemp = Join-Path $cleanDir "${baseTmp}_preclean_tmp.mkv"
    $vfClean = @()
    if ($resolvedDeint -eq "single")     { $vfClean += "bwdif=mode=send_frame:parity=tff:deint=all" }
    elseif ($resolvedDeint -eq "single_bff") { $vfClean += "bwdif=mode=send_frame:parity=bff:deint=all" }
    elseif ($resolvedDeint -eq "bob")        { $vfClean += "bwdif=mode=send_field:parity=tff:deint=all" }
    elseif ($resolvedDeint -eq "bob_bff")    { $vfClean += "bwdif=mode=send_field:parity=bff:deint=all" }
    $vfClean += "deblock=filter=weak:block=8:alpha=0.10:beta=0.06:gamma=0.06:delta=0.06"
    $vfClean += "atadenoise=0a=0.04:0b=0.08:1a=0.04:1b=0.08:2a=0.04:2b=0.08:s=7"
    $cArgs = @("-y", "-hide_banner", "-stats")
    if ($StartSeconds -gt 0) { $cArgs += @("-ss", "$StartSeconds") }
    if ($TestSeconds -gt 0)  { $cArgs += @("-t", "$TestSeconds") }
    $cArgs += @("-i", $InputFile, "-vf", ($vfClean -join ","), "-c:v", "ffv1", "-level", "3", "-an", $cleanTemp)
    Write-Host "`n=== PreClean [light]: deblock + atadenoise (lossless FFV1) ===" -ForegroundColor Cyan
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & ffmpeg @cArgs
        $cCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($cCode -ne 0) { throw "PreClean failed with exit code $cCode" }
    $processInput = $cleanTemp
    $processDeint = "none"
    $processStart = 0
    $processTest  = 0
}

# Preset definitions (file, tile_w, tile_h, overlap, num_streams, description)
$presets = @{
    "sharp"      = @{ file = "4x-ClearRealityV1-fp32-opset17.onnx";                      tile = 0;   overlap = -1; streams = 2; desc = "ClearRealityV1 4x (crisp live-action)" }
    "strong"     = @{ file = "4xNomos8k_span_otf_strong_fp32_opset17.onnx";              tile = 0;   overlap = -1; streams = 2; desc = "Nomos8k SPAN Strong 4x (heavy deblur/DVD cleanup)" }
    "natural"    = @{ file = "4xLSDIRCompactv2.onnx";                                    tile = 0;   overlap = -1; streams = 2; desc = "LSDIR Compact v2 4x (natural photographic texture)" }
    "photo_span" = @{ file = "4xPurePhoto-Span.onnx";                                    tile = 0;   overlap = -1; streams = 2; desc = "PurePhoto SPAN 4x (ultra-fast portrait/photo)" }
    "photo"      = @{ file = "4xPurePhoto-RealPLSKR.onnx";                               tile = 0;   overlap = -1; streams = 2; desc = "PurePhoto RealPLKSR 4x (natural skin & hair)" }
    "nomos2"     = @{ file = "4xNomos2_realplksr_dysample_256_fp32_fullyoptimized.onnx"; tile = 256; overlap = 12; streams = 2; desc = "Nomos2 RealPLKSR DySample 4x (256x256 tiles, ov=12, clean portrait)" }
    "mosr"       = @{ file = "4xNomos2_hq_mosr_fp32.onnx";                               tile = 0;   overlap = -1; streams = 2; desc = "Nomos2 HQ MOSR 4x (fast next-gen balance)" }
}

$compareGroups = @{
    "compare"         = @("sharp", "strong", "natural")
    "compare_gravure" = @("photo_span", "mosr", "photo", "nomos2")
    "compare_all"     = @("sharp", "strong", "natural", "photo_span", "mosr", "photo", "nomos2")
}

$runList = @()
if ($Model) {
    $runList += @{ name = "custom"; path = $Model; tile = 480; overlap = -1; streams = 1; desc = (Split-Path -Leaf $Model) }
} elseif ($compareGroups.ContainsKey($ModelPreset)) {
    foreach ($k in $compareGroups[$ModelPreset]) {
        $p = $presets[$k]
        $runList += @{ name = $k; path = (Join-Path $scriptDir "models\$($p.file)"); tile = $p.tile; overlap = $p.overlap; streams = $p.streams; desc = $p.desc }
    }
} else {
    $p = $presets[$ModelPreset]
    $runList += @{ name = $ModelPreset; path = (Join-Path $scriptDir "models\$($p.file)"); tile = $p.tile; overlap = $p.overlap; streams = $p.streams; desc = $p.desc }
}

function Quote-Arg([string]$a) {
    if ($a -match '[\s"&|<>^]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}

$results = @()

foreach ($job in $runList) {
    if (-not (Test-Path $job.path)) {
        throw "Model not found: $($job.path)"
    }

    if ($OutputFile -and $runList.Count -eq 1) {
        $jobOut = $OutputFile
    } else {
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($InputFile)
        $testTag = if ($TestSeconds -gt 0) { "_test${TestSeconds}s" } else { "" }
        $jobOut = Join-Path $scriptDir "output\${baseName}_${resLabel}_$($job.name)${testTag}.mp4"
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $jobOut) | Out-Null

    $effStreams = if ($NumStreams -gt 0) { $NumStreams } else { $job.streams }
    $useParallel = ($gpuList.Count -gt 1) -and ($FirstFrame -lt 0)

    Write-Host "`n=== Running [$($job.name)]: $($job.desc) ===" -ForegroundColor Green
    Write-Host "Output    : $jobOut"

    $vsPreClean = if ($PreClean -eq "hq") { "hq" } else { "none" }

    if ($useParallel) {
        # 1. Index source once & pre-build TRT engine via vspipe -i (avoids .bsindex and .engine write races)
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $infoOut = & $vspipe -i -a "src=$processInput" -a "model=$($job.path)" -a "deint=$processDeint" -a "pre_clean=$vsPreClean" -a "target_30fps=$(if ($Target30fps) { 1 } else { 0 })" -a "pre_scale_hd=1" -a "blend=$Blend" -a "fp16=1" -a "backend=$resolvedBackend" -a "device_id=$($gpuList[0])" -a "use_cuda_graph=$(if ($UseCudaGraph) { 1 } else { 0 })" -a "num_streams=$effStreams" -a "tile_w=$($job.tile)" -a "tile_h=$($job.tile)" -a "tile_overlap=$($job.overlap)" -a "out_w=$outW" -a "out_h=$outH" $pipeline 2>&1 | Out-String
            $infoCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }
        if ($infoCode -ne 0) {
            throw "Failed to probe source / pre-build engine for [$($job.name)]: $infoOut"
        }
        $totalFrames = 0
        if ($infoOut -match 'Frames:\s*(\d+)') {
            $totalFrames = [int]$Matches[1]
        }
        $fpsNum = 30000.0; $fpsDen = 1001.0
        if ($stream.r_frame_rate -match '^(\d+)/(\d+)$') {
            $fpsNum = [double]$Matches[1]; $fpsDen = [double]$Matches[2]
        }
        $fpsVal = $fpsNum / $fpsDen
        if ($processStart -gt 0 -or $processTest -gt 0) {
            $rangeStart = [int][math]::Round($processStart * $fpsVal)
            $rangeEnd = if ($processTest -gt 0) {
                [math]::Min($totalFrames - 1, $rangeStart + [int][math]::Round($processTest * $fpsVal) - 1)
            } else {
                $totalFrames - 1
            }
        } else {
            $rangeStart = 0
            $rangeEnd = $totalFrames - 1
        }
        $rangeCount = $rangeEnd - $rangeStart + 1
        if ($rangeCount -le 0) {
            throw "Invalid frame range: $rangeStart..$rangeEnd (total=$totalFrames)"
        }

        $n = $gpuList.Count
        $chunkSize = [math]::Ceiling($rangeCount / [double]$n)
        $partFiles = @()
        $procs = @()
        $outDir = Split-Path -Parent $jobOut
        $outStem = [System.IO.Path]::GetFileNameWithoutExtension($jobOut)
        $selfScript = $MyInvocation.MyCommand.Path

        Write-Host "Parallel  : $rangeCount frames ($rangeStart..$rangeEnd) split across GPUs $($gpuList -join ', ')" -ForegroundColor Yellow
        $sw = [System.Diagnostics.Stopwatch]::StartNew()

        for ($i = 0; $i -lt $n; $i++) {
            $cStart = $rangeStart + ($i * $chunkSize)
            if ($cStart -gt $rangeEnd) { break }
            $cEnd = [math]::Min($rangeEnd, $cStart + $chunkSize - 1)
            $gpuId = $gpuList[$i]
            $partPath = Join-Path $outDir "${outStem}_part${i}.mp4"
            $partLog  = Join-Path $outDir "${outStem}_part${i}.log"
            $partErr  = Join-Path $outDir "${outStem}_part${i}.err.log"
            $partFiles += $partPath

            $workerArgs = @(
                "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $selfScript,
                "-InputFile", $processInput,
                "-OutputFile", $partPath,
                "-Model", $job.path,
                "-Resolution", $Resolution,
                "-Deint", $processDeint,
                "-PreClean", $vsPreClean,
                "-Blend", "$Blend",
                "-Backend", $resolvedBackend,
                "-DeviceId", "$gpuId",
                "-NumStreams", "$effStreams",
                "-Encoder", $resolvedEncoder,
                "-Quality", "$Quality",
                "-Grain", "$Grain",
                "-FirstFrame", "$cStart",
                "-LastFrame", "$cEnd",
                "-NoAudio"
            )
            if ($UseCudaGraph) { $workerArgs += "-UseCudaGraph" }
            # Pass tile size via custom env var so custom -Model preserves preset tile settings (e.g. nomos2 256)
            $workerArgs = $workerArgs | ForEach-Object { Quote-Arg $_ }
            Write-Host "  [GPU $gpuId] frames $cStart..$cEnd -> $(Split-Path -Leaf $partPath)"
            $env:DVD_UPSCALER_TILE = "$($job.tile)"
            $env:DVD_UPSCALER_OVERLAP = "$($job.overlap)"
            $env:DVD_UPSCALER_TARGET30 = if ($Target30fps) { "1" } else { "0" }
            $p = Start-Process -FilePath "powershell.exe" -ArgumentList $workerArgs -NoNewWindow -PassThru -RedirectStandardOutput $partLog -RedirectStandardError $partErr
            $null = $p.Handle
            $procs += [PSCustomObject]@{ Proc = $p; Gpu = $gpuId; Part = $partPath; Log = $partLog; Err = $partErr }
        }
        Remove-Item Env:DVD_UPSCALER_TILE, Env:DVD_UPSCALER_OVERLAP, Env:DVD_UPSCALER_TARGET30 -ErrorAction SilentlyContinue

        foreach ($w in $procs) {
            $w.Proc.WaitForExit()
            if ($w.Proc.ExitCode -ne 0) {
                $errTail = (Get-Content $w.Err -Tail 20 -ErrorAction SilentlyContinue) -join "`n"
                throw "Worker GPU $($w.Gpu) failed (exit $($w.Proc.ExitCode)):`n$errTail"
            }
        }

        # Concatenate video chunks + mux original audio cleanly once (UTF-8 without BOM, leaf names relative to concat.txt)
        $concatList = Join-Path $outDir "${outStem}_concat.txt"
        $listLines = $partFiles | ForEach-Object { "file '$([System.IO.Path]::GetFileName($_).Replace("'", "'\''"))'" }
        [System.IO.File]::WriteAllLines($concatList, $listLines, (New-Object System.Text.UTF8Encoding($false)))

        $muxArgs = @("-y", "-hide_banner", "-f", "concat", "-safe", "0", "-i", $concatList)
        if ($StartSeconds -gt 0) { $muxArgs += @("-ss", "$StartSeconds") }
        if ($TestSeconds -gt 0) { $muxArgs += @("-t", "$TestSeconds") }
        $muxArgs += @("-i", $InputFile, "-map", "0:v:0", "-map", "1:a?", "-c:v", "copy", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", $jobOut)
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            & ffmpeg @muxArgs 2>&1 | Out-Null
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }
        $sw.Stop()
        if ($exitCode -ne 0) {
            throw "Concat/mux failed for [$($job.name)] with exit code $exitCode"
        }

        # Clean up temporary part files & logs
        Remove-Item $concatList -Force -ErrorAction SilentlyContinue
        foreach ($w in $procs) {
            Remove-Item $w.Part, $w.Log, $w.Err -Force -ErrorAction SilentlyContinue
        }

        $sizeMB = [math]::Round((Get-Item $jobOut).Length / 1MB, 2)
        $sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
        $effFps = [math]::Round($rangeCount / [math]::Max(0.1, $sw.Elapsed.TotalSeconds), 2)
        Write-Host "  Done: $rangeCount frames in ${sec}s (${effFps} fps effective)" -ForegroundColor Cyan
        $results += [PSCustomObject]@{ Preset = $job.name; ElapsedSec = $sec; EffectiveFPS = $effFps; SizeMB = $sizeMB; Output = $jobOut }
        continue
    }

    $effTile = $job.tile
    if ($env:DVD_UPSCALER_TILE -match '^\d+$') {
        $effTile = [int]$env:DVD_UPSCALER_TILE
    }
    $effOverlap = $job.overlap
    if ($env:DVD_UPSCALER_OVERLAP -match '^-?\d+$') {
        $effOverlap = [int]$env:DVD_UPSCALER_OVERLAP
    }
    $effTarget30 = $Target30fps
    if ($env:DVD_UPSCALER_TARGET30 -in @("0", "1")) {
        $effTarget30 = ($env:DVD_UPSCALER_TARGET30 -eq "1")
    }

    $vsArgs = @(
        "-c", "y4m",
        "-a", "src=$processInput",
        "-a", "model=$($job.path)",
        "-a", "deint=$processDeint",
        "-a", "pre_clean=$vsPreClean",
        "-a", "target_30fps=$(if ($effTarget30) { 1 } else { 0 })",
        "-a", "pre_scale_hd=1",
        "-a", "blend=$Blend",
        "-a", "fp16=1",
        "-a", "backend=$resolvedBackend",
        "-a", "device_id=$DeviceId",
        "-a", "use_cuda_graph=$(if ($UseCudaGraph) { 1 } else { 0 })",
        "-a", "num_streams=$effStreams",
        "-a", "tile_w=$effTile",
        "-a", "tile_h=$effTile",
        "-a", "tile_overlap=$effOverlap",
        "-a", "out_w=$outW",
        "-a", "out_h=$outH",
        "-a", "start_sec=$processStart",
        "-a", "duration_sec=$processTest",
        "-a", "first_frame=$FirstFrame",
        "-a", "last_frame=$LastFrame",
        $pipeline,
        "-"
    )

    $ffArgs = @("-y", "-hide_banner", "-stats", "-f", "yuv4mpegpipe", "-i", "-")
    if (-not $NoAudio) {
        if ($StartSeconds -gt 0) { $ffArgs += @("-ss", "$StartSeconds") }
        if ($TestSeconds -gt 0) { $ffArgs += @("-t", "$TestSeconds") }
        $ffArgs += @("-i", $InputFile, "-map", "0:v:0", "-map", "1:a?")
    } else {
        $ffArgs += @("-map", "0:v:0")
    }

    $vfParts = @()
    if ($Grain -gt 0) {
        $vfParts += "noise=alls=${Grain}:allf=t+u"
    }
    if ($Resolution -eq "native" -and $sar -match '^(\d+):(\d+)$' -and $sar -ne "1:1") {
        $vfParts += "setsar=$($Matches[1])/$($Matches[2])"
    }
    if ($vfParts.Count -gt 0) {
        $ffArgs += @("-vf", ($vfParts -join ","))
    }

    if ($resolvedEncoder -eq "hevc_nvenc") {
        $ffArgs += @("-c:v", "hevc_nvenc", "-gpu", "$DeviceId", "-preset", "p6", "-tune", "hq", "-rc", "vbr", "-cq", "$Quality", "-b:v", "0", "-spatial-aq", "1", "-temporal-aq", "1", "-pix_fmt", "yuv420p", "-tag:v", "hvc1")
    } elseif ($resolvedEncoder -eq "h264_nvenc") {
        $ffArgs += @("-c:v", "h264_nvenc", "-gpu", "$DeviceId", "-preset", "p6", "-tune", "hq", "-rc", "vbr", "-cq", "$Quality", "-b:v", "0", "-spatial-aq", "1", "-temporal-aq", "1", "-pix_fmt", "yuv420p")
    } elseif ($resolvedEncoder -eq "av1_nvenc") {
        $ffArgs += @("-c:v", "av1_nvenc", "-gpu", "$DeviceId", "-preset", "p6", "-tune", "hq", "-rc", "vbr", "-cq", "$Quality", "-b:v", "0", "-spatial-aq", "1", "-temporal-aq", "1", "-pix_fmt", "yuv420p")
    } elseif ($resolvedEncoder -eq "hevc_amf") {
        $ffArgs += @("-c:v", "hevc_amf", "-quality", "quality", "-rc", "cqp", "-qp_i", "$Quality", "-qp_p", "$Quality", "-pix_fmt", "yuv420p", "-tag:v", "hvc1")
    } elseif ($resolvedEncoder -eq "av1_amf") {
        $ffArgs += @("-c:v", "av1_amf", "-quality", "quality", "-rc", "cqp", "-qp_i", "$Quality", "-qp_p", "$Quality", "-pix_fmt", "yuv420p")
    } else {
        $ffArgs += @("-c:v", "libx265", "-preset", "medium", "-crf", "$Quality", "-pix_fmt", "yuv420p", "-tag:v", "hvc1")
    }

    if (-not $NoAudio) {
        $ffArgs += @("-c:a", "aac", "-b:a", "192k")
    } else {
        $ffArgs += @("-an")
    }
    $ffArgs += @(
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
        "-movflags", "+faststart",
        $jobOut
    )
    if ($resolvedEncoder -in @("hevc_nvenc", "hevc_amf", "libx265")) {
        $ffArgs = $ffArgs[0..($ffArgs.Count - 2)] + @("-bsf:v", "hevc_metadata=colour_primaries=1:transfer_characteristics=1:matrix_coefficients=1", $jobOut)
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $vsCmd = (Quote-Arg $vspipe) + " " + (($vsArgs | ForEach-Object { Quote-Arg $_ }) -join " ")
    $ffCmd = "ffmpeg " + (($ffArgs | ForEach-Object { Quote-Arg $_ }) -join " ")

    cmd.exe /c "$vsCmd | $ffCmd"
    $exitCode = $LASTEXITCODE
    $sw.Stop()

    if ($exitCode -ne 0) {
        throw "Pipeline failed for [$($job.name)] with exit code $exitCode"
    }

    $sizeMB = [math]::Round((Get-Item $jobOut).Length / 1MB, 2)
    $sec = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    $results += [PSCustomObject]@{ Preset = $job.name; ElapsedSec = $sec; EffectiveFPS = "-"; SizeMB = $sizeMB; Output = $jobOut }
}

if ($cleanTemp) {
    Remove-Item $cleanTemp, "$cleanTemp.bsindex" -Force -ErrorAction SilentlyContinue
}

Write-Host "`n=== Summary ===" -ForegroundColor Cyan
$results | Format-Table -AutoSize
