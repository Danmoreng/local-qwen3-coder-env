#requires -Version 7.0
<# Qwen4-35B-A3B CUDA launcher for a single user on a 16 GB NVIDIA GPU. #>

[CmdletBinding()]
param(
    [string]$ServerPath,
    [string]$CacheDir,
    [ValidateSet('UD-Q4_K_XL', 'UD-Q4_K_M', 'UD-Q4_K_S', 'UD-IQ4_NL', 'UD-IQ4_XS')]
    [string]$Quantization = 'UD-IQ4_NL',
    [ValidateRange(8192, 1048576)][int]$ContextSize = 225280,
    [ValidateSet('q8_0', 'f16')][string]$KvCacheType = 'f16',
    [ValidateRange(128, 8192)][int]$BatchSize = 2048,
    [ValidateRange(128, 2048)][int]$MicroBatchSize = 2048,
    [ValidateRange(0, 40)][int]$CpuMoeLayers = 33,
    [ValidateRange(1, 8192)][int]$FitTargetMiB,
    [ValidateRange(0, 8192)][int]$MoeCacheMiB = 2048,
    [ValidateRange(0, 4)][int]$MtpDraftTokens = 0,
    [ValidateRange(1, 65535)][int]$Port = 8080,
    [switch]$MemoryMapped,
    [switch]$Vision,
    [switch]$DownloadOnly
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

if ($FitTargetMiB -and $PSBoundParameters.ContainsKey('CpuMoeLayers')) {
    throw 'Choose either -FitTargetMiB for automatic expert placement or -CpuMoeLayers for fixed placement.'
}

$Quantization = $Quantization.ToUpperInvariant()
$KvCacheType = $KvCacheType.ToLowerInvariant()
$ModelRepo = 'unsloth/Qwen4-35B-A3B-GGUF'
$ModelRevision = '85a51187d937d87d799be9a10fa30732ee31432c'
$ModelFile = "$Quantization/Qwen4-35B-A3B-$Quantization-00001-of-00002.gguf"
$EngramFile = 'engram/Qwen4-35B-A3B-engram-Q8_0.gguf_file'
$ProjectorFile = 'mmproj-BF16.gguf'
$SharedCache = 'D:\Shared\Models\HuggingFace\hub'

if (-not $DownloadOnly) {
    if (-not $ServerPath -and $env:LLAMA_CPP_HOME) {
        $ServerPath = Join-Path $env:LLAMA_CPP_HOME 'build/bin/llama-server.exe'
    }
    if (-not $ServerPath) {
        $server = Get-Command llama.exe, llama-server.exe -CommandType Application -ErrorAction SilentlyContinue |
            Select-Object -First 1
        $ServerPath = if ($server) { $server.Source } else { 'C:\llama.cpp\build\bin\llama-server.exe' }
    }
    if (-not (Test-Path -LiteralPath $ServerPath -PathType Leaf)) {
        throw "llama.cpp executable not found at '$ServerPath'. Install a Qwen4-capable CUDA release or supply -ServerPath."
    }
    $ServerPath = (Resolve-Path -LiteralPath $ServerPath).Path
    $ServerPrefix = @()
    if ((Split-Path -Leaf $ServerPath) -ieq 'llama.exe') {
        $ServerPrefix = @('serve')
    }
    $version = (& $ServerPath @ServerPrefix --version 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $version -notmatch '\bbuild\s+(\d+)' -or [int]$Matches[1] -lt 12973) {
        throw "Qwen4 needs a compatible llama.cpp CUDA build (b12973 or newer). '$ServerPath' reported '$version'."
    }
    Write-Host $version
}

if (-not $CacheDir) {
    $CacheDir = if ($env:HF_HUB_CACHE) {
        $env:HF_HUB_CACHE
    } elseif ($env:HUGGINGFACE_HUB_CACHE) {
        $env:HUGGINGFACE_HUB_CACHE
    } elseif ($env:HF_HOME) {
        Join-Path $env:HF_HOME 'hub'
    } elseif (Test-Path -LiteralPath $SharedCache -PathType Container) {
        $SharedCache
    } elseif ($env:XDG_CACHE_HOME) {
        Join-Path $env:XDG_CACHE_HOME 'huggingface/hub'
    } else {
        Join-Path $HOME '.cache/huggingface/hub'
    }
}
$CacheDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CacheDir)
$Snapshot = Join-Path $CacheDir "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/$ModelRevision"
$ModelPath = Join-Path $Snapshot $ModelFile
$EngramPath = Join-Path $Snapshot $EngramFile
$ProjectorPath = Join-Path $Snapshot $ProjectorFile

# The separate Q8 engram replaces the stock second shard.
$files = @($ModelFile, $EngramFile)
if ($Vision) {
    $files += $ProjectorFile
}
$missing = @($files | Where-Object {
    -not (Test-Path -LiteralPath (Join-Path $Snapshot $_) -PathType Leaf)
})
if ($missing.Count) {
    $hf = Get-Command hf -CommandType Application -ErrorAction SilentlyContinue
    if (-not $hf) {
        throw "Install the Hugging Face CLI ('hf') to fetch the missing Qwen4 files into '$CacheDir'."
    }
    Write-Host "Downloading Qwen4 files into $CacheDir"
    $previousXetCache = $env:HF_XET_CACHE
    try {
        if (-not $previousXetCache -and $CacheDir -eq $SharedCache) {
            $env:HF_XET_CACHE = Join-Path (Split-Path -Parent $SharedCache) 'xet'
        }
        & $hf.Source download $ModelRepo @missing --revision $ModelRevision --cache-dir $CacheDir
        if ($LASTEXITCODE -ne 0) {
            throw "Hugging Face download failed with exit code $LASTEXITCODE."
        }
    } finally {
        $env:HF_XET_CACHE = $previousXetCache
    }
    foreach ($file in $missing) {
        if (-not (Test-Path -LiteralPath (Join-Path $Snapshot $file) -PathType Leaf)) {
            throw "The download did not produce '$file' in '$Snapshot'."
        }
    }
}
Write-Host "Qwen4 snapshot: $Snapshot"
if ($DownloadOnly) {
    return
}

$loadMode = if ($MemoryMapped) { 'mmap' } else { 'none' }
$lazyMode = if ($MemoryMapped) { 'on' } else { 'off' }
if ($FitTargetMiB) {
    # Qwen4's input-layer engram already stays on the CPU. Manual overrides block the fitter.
    $placementArgs = @('--fit', 'on', '--fit-target', $FitTargetMiB)
    $placement = "automatic placement, $FitTargetMiB MiB fit target"
} else {
    $placementArgs = @('-ngl', 'all', '--fit', 'off', '-ncmoe', $CpuMoeLayers, '-ot', 'per_layer_token_embd=CPU')
    $placement = "$CpuMoeLayers CPU MoE layers"
}
$serverArgs = @(
    '--model', $ModelPath, '--ple', $EngramPath,
    '--alias', 'unsloth/Qwen4-35B-A3B',
    '--host', '127.0.0.1', '--port', $Port, '-np', '1',
    '--device', 'CUDA0', '--moe-cache-mib', $MoeCacheMiB,
    '--load-mode', $loadMode, '--lazy-mode', $lazyMode,
    '-c', $ContextSize, '-b', $BatchSize, '-ub', $MicroBatchSize,
    '--flash-attn', 'on', '-ctk', $KvCacheType, '-ctv', $KvCacheType,
    '--jinja', '--reasoning-effort', 'high',
    '--temp', '1.0', '--top-p', '0.95', '--top-k', '20', '--min-p', '0.0',
    '--presence-penalty', '0.0', '--repeat-penalty', '1.0'
) + $placementArgs
if ($Vision) {
    $serverArgs += @('--mmproj', $ProjectorPath, '--no-mmproj-offload', '--mmproj-device', 'none')
} else {
    $serverArgs += '--no-mmproj'
}
if ($MtpDraftTokens) {
    $serverArgs += @(
        '--spec-type', 'draft-mtp', '--spec-draft-n-max', $MtpDraftTokens,
        '--spec-draft-type-k', 'q8_0', '--spec-draft-type-v', 'q8_0'
    )
} else {
    $serverArgs += @('--spec-type', 'none')
}

Write-Host "Serving Qwen4 $Quantization at http://127.0.0.1:$Port/v1 ($ContextSize context, $placement, $MoeCacheMiB MiB MoE cache, $MtpDraftTokens MTP draft tokens)."
& $ServerPath @ServerPrefix @serverArgs
if ($LASTEXITCODE -ne 0) {
    throw "llama.cpp exited with code $LASTEXITCODE."
}
