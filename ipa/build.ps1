param(
    [string]$IpaPath = ""
)

$root = $PSScriptRoot
$clang = "C:\Program Files\LLVM\bin\clang++.exe"
$ar = "C:\Program Files\LLVM\bin\llvm-ar.exe"
$sdk = "$root\toolchain\sdks\iPhoneOS16.5.sdk"
$inc = "$root\toolchain\include"

$luauRoot = "$root\third_party\luau"
$luauBuild = "$luauRoot\build"
$luauLib = "$luauBuild\libluau_compiler.a"

$luauIncludes = @(
    "-I", "$luauRoot\Common\include",
    "-I", "$luauRoot\Ast\include",
    "-I", "$luauRoot\Bytecode\include",
    "-I", "$luauRoot\Compiler\include"
)

if (-not (Test-Path $luauLib)) {
    New-Item -ItemType Directory -Force -Path $luauBuild | Out-Null
    $luauSources = @(
        "$luauRoot\Common\src\BytecodeWire.cpp",
        "$luauRoot\Common\src\StringUtils.cpp",
        "$luauRoot\Common\src\TimeTrace.cpp",
        "$luauRoot\Ast\src\Allocator.cpp",
        "$luauRoot\Ast\src\Ast.cpp",
        "$luauRoot\Ast\src\Confusables.cpp",
        "$luauRoot\Ast\src\Cst.cpp",
        "$luauRoot\Ast\src\Lexer.cpp",
        "$luauRoot\Ast\src\Location.cpp",
        "$luauRoot\Ast\src\Parser.cpp",
        "$luauRoot\Bytecode\src\BytecodeBuilder.cpp",
        "$luauRoot\Compiler\src\BuiltinFolding.cpp",
        "$luauRoot\Compiler\src\Builtins.cpp",
        "$luauRoot\Compiler\src\Compiler.cpp",
        "$luauRoot\Compiler\src\ConstantFolding.cpp",
        "$luauRoot\Compiler\src\CostModel.cpp",
        "$luauRoot\Compiler\src\TableShape.cpp",
        "$luauRoot\Compiler\src\Types.cpp",
        "$luauRoot\Compiler\src\ValueTracking.cpp"
    )
    $luauObjs = @()
    foreach ($src in $luauSources) {
        $obj = "$luauBuild\$([System.IO.Path]::GetFileNameWithoutExtension($src)).o"
        $luauObjs += $obj
        & $clang `
          -target arm64-apple-ios14.0 `
          -isysroot $sdk `
          -I $inc `
          -std=c++17 `
          -O2 `
          -fvisibility=hidden `
          @luauIncludes `
          -c $src `
          -o $obj
        if ($LASTEXITCODE -ne 0) {
            exit $LASTEXITCODE
        }
    }
    & $ar rcs $luauLib @luauObjs
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
}

& $clang `
  -target arm64-apple-ios14.0 `
  -isysroot $sdk `
  -I $inc `
  -I "$root\src" `
  @luauIncludes `
  -fobjc-arc `
  -std=c++17 `
  -O2 `
  -dynamiclib `
  -fuse-ld=lld `
  -install_name "@executable_path/Frameworks/troojinfromohio.dylib" `
  -framework UIKit `
  -framework Foundation `
  -framework CoreGraphics `
  -framework QuartzCore `
  -framework Security `
  -framework UniformTypeIdentifiers `
  -framework AVFoundation `
  -x objective-c++ `
  "$root\src\Tweak.mm" `
  "$root\src\crash\CrashReporter.mm" `
  "$root\src\hooks\Hooks.mm" `
  "$root\src\fs\VirtualFS.mm" `
  "$root\src\runtime\network\Networking.mm" `
  "$root\src\runtime\env\API.mm" `
  "$root\src\runtime\env\Lib.mm" `
  "$root\src\runtime\env\Roblox.mm" `
  "$root\src\runtime\bridge\ScriptBridge.mm" `
  "$root\src\menu\Menu.mm" `
  "$root\src\ui\MenuView.mm" `
  -x none `
  $luauLib `
  -o "$root\troojinfromohio.dylib"

if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

if ($IpaPath -ne "") {
    python "$root\inject.py" $IpaPath
}
