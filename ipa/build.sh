set -e
cd "$(dirname "$0")"
CL="C:/Users/pierr/AppData/Local/Android/Sdk/ndk/27.2.12479018/toolchains/llvm/prebuilt/windows-x86_64/bin/clang++.exe"
SDK="$PWD/toolchain/sdks/iPhoneOS16.5.sdk"
L=third_party/luau
O="$TEMP/ipabuild/o"
mkdir -p "$O"
objs=""
for f in $(find src -name "*.mm"); do
  o="$O/$(echo $f | tr '/' '_').o"
  "$CL" -target arm64-apple-ios14.0 -isysroot "$SDK" -I toolchain/include -F "$SDK/System/Cryptexes/OS/System/Library/Frameworks" -I src -I $L/Common/include -I $L/Ast/include -I $L/Bytecode/include -I $L/Compiler/include -fobjc-arc -fobjc-arc-exceptions -std=c++17 -O2 -x objective-c++ -c "$f" -o "$o" &
  objs="$objs $o"
done
wait
for o in $objs; do test -s "$o" || { echo MISSING $o; exit 1; }; done
"C:/Program Files/Windhawk/Compiler/bin/ld.lld.exe" -flavor darwin -arch arm64 -dylib -platform_version ios 14.0 16.5 -syslibroot "$SDK" -o troojinfromohio.dylib $objs $L/build/libluau_compiler.a -framework UIKit -framework Foundation -framework CoreGraphics -framework QuartzCore -framework Security -framework UniformTypeIdentifiers -framework AVFoundation -F "$SDK/System/Cryptexes/OS/System/Library/Frameworks" -framework WebKit -lc++ -lSystem -install_name @executable_path/Frameworks/troojinfromohio.dylib
echo BUILD_OK
