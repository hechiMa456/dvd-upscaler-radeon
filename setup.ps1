param(
    # Inference backend to install:
    #   auto : detect GPU vendor (NVIDIA -> trt+cuda+dml, others -> dml)
    #   dml  : DirectML only (lightweight; AMD / Intel / NVIDIA)
    #   cuda : ORT CUDA + DirectML (NVIDIA; downloads CUDA/cuDNN runtime)
    #   trt  : TensorRT + ORT CUDA + DirectML (NVIDIA; fastest, downloads CUDA/cuDNN/TRT runtime)
    [ValidateSet("auto", "dml", "cuda", "trt")]
    [string]$Backend = "auto",

    # Automatically install missing prerequisites (uv, FFmpeg, 7-Zip) via winget
    [switch]$InstallDeps,

    # Re-download models and re-extract plugins even if they already exist
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$dlDir     = Join-Path $scriptDir "downloads"
$modelsDir = Join-Path $scriptDir "models"
$outputDir = Join-Path $scriptDir "output"
$vsR74Dir  = Join-Path $scriptDir "vs-r74"

New-Item -ItemType Directory -Force -Path $dlDir, $modelsDir, $outputDir | Out-Null

function Find-7Zip {
    $cmd = Get-Command 7z -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @("C:\Program Files\7-Zip\7z.exe", "C:\Program Files (x86)\7-Zip\7z.exe")) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

# 1. Check prerequisites
Write-Host "=== 1. Checking prerequisites ===" -ForegroundColor Cyan

$missing = @()
if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
    $missing += @{ Name = "uv"; WingetId = "astral-sh.uv" }
}
if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) {
    $missing += @{ Name = "FFmpeg"; WingetId = "Gyan.FFmpeg" }
}
$sevenZip = Find-7Zip
if (-not $sevenZip) {
    Write-Host "  [info] System 7-Zip not found; will download standalone 7zr.exe into downloads/ (and use Expand-Archive for .zip)." -ForegroundColor Yellow
}

if ($missing.Count -gt 0) {
    Write-Host "Missing prerequisite(s): $(($missing | ForEach-Object { $_.Name }) -join ', ')" -ForegroundColor Yellow
    if ($InstallDeps) {
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
            throw "winget is not available. Please install the missing tools manually."
        }
        foreach ($dep in $missing) {
            Write-Host "Installing $($dep.Name) ($($dep.WingetId)) via winget..." -ForegroundColor Green
            winget install --id $dep.WingetId -e --accept-source-agreements --accept-package-agreements
        }
        Write-Host "`nPrerequisites installed. Please restart your terminal and re-run .\setup.ps1 so PATH updates take effect." -ForegroundColor Yellow
        exit 0
    } else {
        Write-Host "`nPlease install the missing tool(s) first, or re-run with -InstallDeps:" -ForegroundColor Cyan
        foreach ($dep in $missing) {
            Write-Host "  winget install -e --id $($dep.WingetId)"
        }
        Write-Host "`nOr run:"
        Write-Host "  .\setup.ps1 -InstallDeps" -ForegroundColor Green
        exit 1
    }
}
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

$gpuVendor = Detect-GpuVendor
$resolvedBackend = $Backend
if ($resolvedBackend -eq "auto") {
    $resolvedBackend = if ($gpuVendor -eq "nvidia") { "trt" } else { "dml" }
}
$installCuda = $resolvedBackend -in @("cuda", "trt")
$installTrt  = $resolvedBackend -eq "trt"

Write-Host "GPU vendor: $gpuVendor | Setup backend: $resolvedBackend (CUDA runtime: $installCuda, TensorRT: $installTrt)" -ForegroundColor Cyan

function Download-File([string]$Url, [string]$Dest, [string]$Label) {
    if ((Test-Path $Dest) -and (-not $Force)) {
        Write-Host "  [skip] $Label (already exists)"
        return
    }
    Write-Host "  [get]  $Label ..."
    curl.exe -L -f -sS -o $Dest $Url
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to download $Url"
    }
    $mb = [math]::Round((Get-Item $Dest).Length / 1MB, 2)
    Write-Host "         saved ($mb MB)"
}

if (-not $sevenZip) {
    $sevenZip = Join-Path $dlDir "7zr.exe"
    Download-File -Url "https://www.7-zip.org/a/7zr.exe" -Dest $sevenZip -Label "7-Zip standalone console (7zr.exe)"
}
Write-Host "OK: uv, ffmpeg, and 7-Zip extractor ready ($sevenZip)." -ForegroundColor Green

# 2. Download VapourSynth R74 + compatible plugins
#    Note: VapourSynth R74 supports API R4.2 & R3.6, which is required for vs-mlrt (API 3) and BestSource R16.
Write-Host "`n=== 2. Downloading VapourSynth R74 & plugins ===" -ForegroundColor Cyan

$packages = @(
    @{
        File  = "VapourSynth64-Portable-R74.zip"
        Url   = "https://github.com/vapoursynth/vapoursynth/releases/download/R74/VapourSynth64-Portable-R74.zip"
        Label = "VapourSynth R74 Portable"
    },
    @{
        File  = "VSORT-Windows-x64.v15.16.7z"
        Url   = "https://github.com/AmusementClub/vs-mlrt/releases/download/v15.16/VSORT-Windows-x64.v15.16.7z"
        Label = "vs-mlrt v15.16 (ONNX Runtime / DirectML & CUDA)"
    },
    @{
        File  = "scripts.v15.16.7z"
        Url   = "https://github.com/AmusementClub/vs-mlrt/releases/download/v15.16/scripts.v15.16.7z"
        Label = "vs-mlrt v15.16 scripts (vsmlrt.py)"
    },
    @{
        File  = "BestSource-R16-VS-only-ci.7z"
        Url   = "https://github.com/vapoursynth/bestsource/releases/download/R16/BestSource-R16-VS-only-ci.7z"
        Label = "BestSource R16"
    },
    @{
        File  = "Bwdif-r4.1-win64.7z"
        Url   = "https://github.com/HolyWu/VapourSynth-Bwdif/releases/download/r4.1/Bwdif-r4.1-win64.7z"
        Label = "Bwdif r4.1 (deinterlacer)"
    },
    @{
        File  = "znedi3_r3.3.7z"
        Url   = "https://github.com/sekrit-twc/znedi3/releases/download/r3.3/znedi3_r3.3.7z"
        Label = "znedi3 r3.3 (NNEDI3 deinterlacer for -PreClean hq)"
    },
    @{
        File  = "vapoursynth-mvtools-v24-win64.7z"
        Url   = "https://github.com/dubhatervapoursynth/vapoursynth-mvtools/releases/download/v24/vapoursynth-mvtools-v24-win64.7z"
        Label = "mvtools v24 (MDegrain2 temporal denoiser for -PreClean hq)"
    }
)

if ($installTrt) {
    $packages += @{
        File  = "VSTRT-Windows-x64.v15.16.7z"
        Url   = "https://github.com/AmusementClub/vs-mlrt/releases/download/v15.16/VSTRT-Windows-x64.v15.16.7z"
        Label = "vs-mlrt v15.16 (TensorRT plugin + trtexec)"
    }
}

if ($installCuda) {
    $packages += @(
        @{
            File  = "vsmlrt-cuda.v15.16.7z.001"
            Url   = "https://github.com/AmusementClub/vs-mlrt/releases/download/v15.16/vsmlrt-cuda.v15.16.7z.001"
            Label = "vs-mlrt v15.16 CUDA/cuDNN/TensorRT runtime (part 1/2, ~2.0 GB)"
        },
        @{
            File  = "vsmlrt-cuda.v15.16.7z.002"
            Url   = "https://github.com/AmusementClub/vs-mlrt/releases/download/v15.16/vsmlrt-cuda.v15.16.7z.002"
            Label = "vs-mlrt v15.16 CUDA/cuDNN/TensorRT runtime (part 2/2, ~0.4 GB)"
        }
    )
}

foreach ($pkg in $packages) {
    Download-File -Url $pkg.Url -Dest (Join-Path $dlDir $pkg.File) -Label $pkg.Label
}

# 3. Create Python 3.12 venv and install VapourSynth + plugins
Write-Host "`n=== 3. Setting up Python 3.12 venv & plugins ===" -ForegroundColor Cyan

Push-Location $scriptDir
try {
    if ($Force -or (-not (Test-Path "$vsR74Dir\wheel"))) {
        Remove-Item -Recurse -Force $vsR74Dir -ErrorAction SilentlyContinue
        $vsZip = Join-Path $dlDir "VapourSynth64-Portable-R74.zip"
        if ($sevenZip -match '7zr\.exe$') {
            Expand-Archive -Path $vsZip -DestinationPath $vsR74Dir -Force
        } else {
            & $sevenZip x $vsZip "-o$vsR74Dir" -y | Out-Null
        }
    }

    if ($Force -or (-not (Test-Path ".venv\Scripts\python.exe"))) {
        uv venv --python 3.12 .venv
    }

    $whl = Get-ChildItem "$vsR74Dir\wheel\*.whl" | Select-Object -First 1
    if (-not $whl) { throw "VapourSynth wheel not found in $vsR74Dir\wheel" }
    uv pip install --python .venv\Scripts\python.exe --reinstall $whl.FullName
    # Required by vsmlrt.get_input_name() when ONNX models use non-'input' tensor names (e.g. 'image', 'onnx::Conv_0')
    uv pip install --python .venv\Scripts\python.exe onnx

    $vsPkgDir = & .venv\Scripts\python.exe -c "import vapoursynth, os; print(os.path.dirname(vapoursynth.__file__))"
    $plugDir  = Join-Path $vsPkgDir "plugins"
    $sitePkg  = & .venv\Scripts\python.exe -c "import site; print(site.getsitepackages()[-1])"
    New-Item -ItemType Directory -Force -Path $plugDir | Out-Null

    & $sevenZip x (Join-Path $dlDir "VSORT-Windows-x64.v15.16.7z") "-o$plugDir" -y | Out-Null
    & $sevenZip x (Join-Path $dlDir "BestSource-R16-VS-only-ci.7z") "-o$plugDir" -y | Out-Null
    & $sevenZip x (Join-Path $dlDir "Bwdif-r4.1-win64.7z") "-o$plugDir" -y | Out-Null
    & $sevenZip x (Join-Path $dlDir "znedi3_r3.3.7z") "-o$plugDir" -y | Out-Null
    & $sevenZip x (Join-Path $dlDir "vapoursynth-mvtools-v24-win64.7z") "-o$plugDir" -y | Out-Null
    & $sevenZip x (Join-Path $dlDir "scripts.v15.16.7z") "-o$sitePkg" -y | Out-Null

    if ($installCuda) {
        Write-Host "  [extract] vsmlrt-cuda runtime DLLs (this may take a moment) ..."
        & $sevenZip x (Join-Path $dlDir "vsmlrt-cuda.v15.16.7z.001") "-o$plugDir" -y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract vsmlrt-cuda runtime archive." }
    } else {
        # DirectML-only setup: remove CUDA provider DLL (DirectML uses DirectML.dll + onnxruntime.dll)
        Remove-Item (Join-Path $plugDir "vsort\onnxruntime_providers_cuda.dll") -ErrorAction SilentlyContinue
    }

    if ($installTrt) {
        Write-Host "  [extract] VSTRT plugin & trtexec ..."
        & $sevenZip x (Join-Path $dlDir "VSTRT-Windows-x64.v15.16.7z") "-o$plugDir" -y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract VSTRT archive." }
    }

    # Configure VSScript for this venv
    & .venv\Scripts\vapoursynth.exe config
} finally {
    Pop-Location
}

# 4. Download 4x realistic ONNX models
Write-Host "`n=== 4. Downloading 4x realistic ONNX models ===" -ForegroundColor Cyan

$hfBase = "https://huggingface.co/notaneimu/onnx-image-models/resolve/main"
$models = @(
    # Fast lightweight presets (sharp / strong / natural)
    "4x-ClearRealityV1-fp32-opset17.onnx",
    "4xNomos8k_span_otf_strong_fp32_opset17.onnx",
    "4xLSDIRCompactv2.onnx",
    # Gravure / live-action portrait candidates (photo_span / mosr / photo / nomos2)
    "4xPurePhoto-Span.onnx",
    "4xPurePhoto-RealPLSKR.onnx",
    "4xNomos2_realplksr_dysample_256_fp32_fullyoptimized.onnx",
    "4xNomos2_hq_mosr_fp32.onnx"
)
foreach ($m in $models) {
    Download-File -Url "$hfBase/$m" -Dest (Join-Path $modelsDir $m) -Label $m
}

# 5. Clean up temporary downloads
Remove-Item -Recurse -Force $dlDir -ErrorAction SilentlyContinue

# 6. Verify installation
Write-Host "`n=== 5. Verifying VapourSynth & plugins ===" -ForegroundColor Cyan
$requiredPlugins = if ($installTrt) { "('bs', 'bwdif', 'znedi3', 'mv', 'ort', 'trt')" } else { "('bs', 'bwdif', 'znedi3', 'mv', 'ort')" }
$verifyCode = @"
import vapoursynth as vs
import vsmlrt
core = vs.core
ok = True
for name in ${requiredPlugins}:
    present = hasattr(core, name)
    print(f"  plugin {name:6s}: {'OK' if present else 'MISSING'}")
    ok = ok and present
if not ok:
    raise SystemExit(1)
"@
$verifyCode | & (Join-Path $scriptDir ".venv\Scripts\python.exe") -
if ($LASTEXITCODE -ne 0) {
    throw "Plugin verification failed."
}

Write-Host "`n=== Setup complete! ===" -ForegroundColor Green
Write-Host "Try a 10-second 3-model comparison:"
Write-Host '  .\upscale.ps1 -InputFile "path\to\video.mkv" -ModelPreset compare -StartSeconds 60 -TestSeconds 10' -ForegroundColor Cyan
