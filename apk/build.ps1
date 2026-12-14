param(
    [string]$NdkPath = ""
)

$root = $PSScriptRoot
$sdkRoot = "$env:LOCALAPPDATA\Android\Sdk"

if (-not $NdkPath) {
    if ($env:ANDROID_NDK_HOME -and (Test-Path $env:ANDROID_NDK_HOME)) {
        $NdkPath = $env:ANDROID_NDK_HOME
    } elseif ($env:ANDROID_NDK_ROOT -and (Test-Path $env:ANDROID_NDK_ROOT)) {
        $NdkPath = $env:ANDROID_NDK_ROOT
    } else {
        $candidates = Get-ChildItem -Path "$sdkRoot\ndk" -ErrorAction SilentlyContinue | Sort-Object Name -Descending
        if ($candidates -and $candidates.Count -gt 0) {
            $NdkPath = $candidates[0].FullName
        }
    }
}

if (-not $NdkPath -or -not (Test-Path "$NdkPath\build\cmake\android.toolchain.cmake")) {
    Write-Error "Android NDK not found. Install Android NDK and pass -NdkPath <path> or set ANDROID_NDK_HOME."
    exit 1
}

$cmakeExe = "cmake"
$ninjaExe = $null
$cmakeBins = Get-ChildItem -Path "$sdkRoot\cmake\*\bin" -ErrorAction SilentlyContinue | Sort-Object FullName -Descending
if ($cmakeBins -and $cmakeBins.Count -gt 0) {
    $binDir = $cmakeBins[0].FullName
    if (Test-Path "$binDir\cmake.exe") { $cmakeExe = "$binDir\cmake.exe" }
    if (Test-Path "$binDir\ninja.exe") { $ninjaExe = "$binDir\ninja.exe" }
}

$buildDir = "$root\build\arm64-v8a"
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
$luauLink = "$root\build\luau"
$luauTarget = (Resolve-Path "$root\..\ipa\third_party\luau").Path
if (-not (Test-Path $luauLink)) {
    cmd /c mklink /J "$luauLink" "$luauTarget" | Out-Null
}

$cmakeArgs = @(
    "-S", $root,
    "-B", $buildDir,
    "-DCMAKE_TOOLCHAIN_FILE=$NdkPath\build\cmake\android.toolchain.cmake",
    "-DANDROID_ABI=arm64-v8a",
    "-DANDROID_PLATFORM=android-26",
    "-DCMAKE_BUILD_TYPE=Release"
)
if ($ninjaExe) {
    $cmakeArgs += @("-G", "Ninja", "-DCMAKE_MAKE_PROGRAM=$ninjaExe")
}

& $cmakeExe @cmakeArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

& $cmakeExe --build $buildDir --config Release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Copy-Item "$buildDir\libaetheric.so" "$root\libaetheric.so" -Force
Write-Output "Built: $root\libaetheric.so"
