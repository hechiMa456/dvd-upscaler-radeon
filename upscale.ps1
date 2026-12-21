param(
    [Parameter(Mandatory = $true)]
    [string]$InputFile,

    [string]$OutputFile = "",

    # Model preset:
    #   sharp   : 4x-ClearRealityV1 (fast & crisp live-action 4x -> 1080p)
    #   strong  : 4xNomos8k_span_otf_strong (fast & heavy deblur/compression cleanup 4x -> 1080p)
    #   natural : 4xLSDIRCompactv2 (fast Compact architecture, natural photographic detail 4x -> 1080p)
    #   compare : run ALL 3 models on the same clip for side-by-side comparison
    [ValidateSet("sharp", "strong", "natural", "compare")]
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

    # Encoder: hevc_amf (fast AMD HW), av1_amf (smaller AMD HW), libx265 (CPU best compression)
    [ValidateSet("hevc_amf", "av1_amf", "libx265")]
    [string]$Encoder = "hevc_amf",

    # Quality (CQP for AMF: 18-24, lower=better; CRF for libx265: 18-22)
    [int]$Quality = 20,

    # Subtle film grain strength (0 = off, 2 = subtle natural skin texture)
    [int]$Grain = 2,

    # Test mode: process only a short clip (seconds)
    [double]$StartSeconds = 0,
    [double]$TestSeconds = 0
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$vspipe = Join-Path $scriptDir ".venv\Lib\site-packages\vapoursynth\vspipe.exe"
$pipeline = Join-Path $scriptDir "pipeline.vpy"

if (-not (Test-Path $InputFile)) {
    throw "Input file not found: $InputFile"
}
$InputFile = (Resolve-Path $InputFile).Path

# Probe input metadata
$probeJson = & ffprobe -v error -select_streams v:0 -show_entries stream=width,height,display_aspect_ratio,r_frame_rate,field_order,codec_name -show_entries format=duration -of json $InputFile | ConvertFrom-Json
$stream = $probeJson.streams[0]
$inW = [int]$stream.width
$inH = [int]$stream.height
$dar = $stream.display_aspect_ratio
$fieldOrder = if ($stream.field_order) { $stream.field_order.ToLower() } else { "unknown" }

# Compute numeric DAR to reliably distinguish 16:9 vs 4:3 (always output 1080p, never 4K)
$darRatio = 0.0
if ($dar -match '^(\d+):(\d+)$') {
    $darRatio = [double]$Matches[1] / [double]$Matches[2]
} else {
    $darRatio = [double]$inW / [double]$inH
}

if ($darRatio -ge 1.5) {
    $outW = 1920; $outH = 1080
} else {
    $outW = 1440; $outH = 1080
}

# Auto-detect deinterlace mode
$resolvedDeint = $Deint
if ($Deint -eq "auto") {
    if ($fieldOrder -in @("tt", "tb")) {
        $resolvedDeint = if ($Target30fps) { "single" } else { "bob" }
    } elseif ($fieldOrder -in @("bb", "bt")) {
        $resolvedDeint = if ($Target30fps) { "single_bff" } else { "bob_bff" }
    } else {
        $resolvedDeint = "none"
    }
}

Write-Host "=== Input Info ===" -ForegroundColor Cyan
Write-Host "File      : $InputFile"
Write-Host "Codec     : $($stream.codec_name) | ${inW}x${inH} | DAR: $dar ($([math]::Round($darRatio,2))) | FPS: $($stream.r_frame_rate) | Field: $fieldOrder"
Write-Host "Auto Plan : Deint=$resolvedDeint | 30fps=$Target30fps | Pre540p=$($inH -gt 600) | Output=${outW}x${outH}" -ForegroundColor Yellow

# Preset definitions (file, tile_w, tile_h, num_streams, description)
$presets = @{
    "sharp"   = @{ file = "4x-ClearRealityV1-fp32-opset17.onnx";         tile = 0; streams = 2; desc = "ClearRealityV1 4x (crisp live-action)" }
    "strong"  = @{ file = "4xNomos8k_span_otf_strong_fp32_opset17.onnx"; tile = 0; streams = 2; desc = "Nomos8k SPAN Strong 4x (heavy deblur/DVD cleanup)" }
    "natural" = @{ file = "4xLSDIRCompactv2.onnx";                       tile = 0; streams = 2; desc = "LSDIR Compact v2 4x (natural photographic texture)" }
}

$runList = @()
if ($Model) {
    $runList += @{ name = "custom"; path = $Model; tile = 480; streams = 1; desc = (Split-Path -Leaf $Model) }
} elseif ($ModelPreset -eq "compare") {
    foreach ($k in @("sharp", "strong", "natural")) {
        $p = $presets[$k]
        $runList += @{ name = $k; path = (Join-Path $scriptDir "models\$($p.file)"); tile = $p.tile; streams = $p.streams; desc = $p.desc }
    }
} else {
    $p = $presets[$ModelPreset]
    $runList += @{ name = $ModelPreset; path = (Join-Path $scriptDir "models\$($p.file)"); tile = $p.tile; streams = $p.streams; desc = $p.desc }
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
        $jobOut = Join-Path $scriptDir "output\${baseName}_1080p_$($job.name)${testTag}.mp4"
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $jobOut) | Out-Null

    Write-Host "`n=== Running [$($job.name)]: $($job.desc) ===" -ForegroundColor Green
    Write-Host "Output    : $jobOut"

    $vsArgs = @(
        "-c", "y4m",
        "-a", "src=$InputFile",
        "-a", "model=$($job.path)",
        "-a", "deint=$resolvedDeint",
        "-a", "target_30fps=$(if ($Target30fps) { 1 } else { 0 })",
        "-a", "pre_scale_hd=1",
        "-a", "blend=$Blend",
        "-a", "fp16=1",
        "-a", "num_streams=$($job.streams)",
        "-a", "tile_w=$($job.tile)",
        "-a", "tile_h=$($job.tile)",
        "-a", "out_w=$outW",
        "-a", "out_h=$outH",
        "-a", "start_sec=$StartSeconds",
        "-a", "duration_sec=$TestSeconds",
        $pipeline,
        "-"
    )

    $ffArgs = @("-y", "-hide_banner", "-stats", "-f", "yuv4mpegpipe", "-i", "-")
    if ($StartSeconds -gt 0) { $ffArgs += @("-ss", "$StartSeconds") }
    if ($TestSeconds -gt 0) { $ffArgs += @("-t", "$TestSeconds") }
    $ffArgs += @("-i", $InputFile, "-map", "0:v:0", "-map", "1:a?")

    if ($Grain -gt 0) {
        $ffArgs += @("-vf", "noise=alls=${Grain}:allf=t+u")
    }

    if ($Encoder -eq "hevc_amf") {
        $ffArgs += @("-c:v", "hevc_amf", "-quality", "quality", "-rc", "cqp", "-qp_i", "$Quality", "-qp_p", "$Quality", "-pix_fmt", "yuv420p", "-tag:v", "hvc1")
    } elseif ($Encoder -eq "av1_amf") {
        $ffArgs += @("-c:v", "av1_amf", "-quality", "quality", "-rc", "cqp", "-qp_i", "$Quality", "-qp_p", "$Quality", "-pix_fmt", "yuv420p")
    } else {
        $ffArgs += @("-c:v", "libx265", "-preset", "medium", "-crf", "$Quality", "-pix_fmt", "yuv420p", "-tag:v", "hvc1")
    }

    $ffArgs += @(
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709",
        "-c:a", "aac", "-b:a", "192k",
        "-movflags", "+faststart",
        $jobOut
    )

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
    $results += [PSCustomObject]@{ Preset = $job.name; ElapsedSec = $sec; SizeMB = $sizeMB; Output = $jobOut }
}

Write-Host "`n=== Summary ===" -ForegroundColor Cyan
$results | Format-Table -AutoSize
