param(
    [string]$NdkPath = ""
)

$root = $PSScriptRoot
if (-not $NdkPath) {
    if ($env:ANDROID_NDK_HOME -and (Test-Path $env:ANDROID_NDK_HOME)) {
        $NdkPath = $env:ANDROID_NDK_HOME
    } elseif ($env:ANDROID_NDK_ROOT -and (Test-Path $env:ANDROID_NDK_ROOT)) {
        $NdkPath = $env:ANDROID_NDK_ROOT
    } else {
        $candidates = Get-ChildItem -Path "$env:LOCALAPPDATA\Android\Sdk\ndk" -ErrorAction SilentlyContinue | Sort-Object Name -Descending
        if ($candidates -and $candidates.Count -gt 0) {
            $NdkPath = $candidates[0].FullName
        }
    }
}

if (-not $NdkPath -or -not (Test-Path "$NdkPath\build\cmake\android.toolchain.cmake")) {
    Write-Error "Android NDK not found. Install Android NDK and pass -NdkPath <path> or set ANDROID_NDK_HOME."
    exit 1
}

$buildDir = "$root\build\arm64-v8a"
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

& cmake -S $root -B $buildDir `
    -DCMAKE_TOOLCHAIN_FILE="$NdkPath\build\cmake\android.toolchain.cmake" `
    -DANDROID_ABI=arm64-v8a `
    -DANDROID_PLATFORM=android-26 `
    -DCMAKE_BUILD_TYPE=Release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& cmake --build $buildDir --config Release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Copy-Item "$buildDir\libaetheric.so" "$root\libaetheric.so" -Force
Write-Output "Built: $root\libaetheric.so"
