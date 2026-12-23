$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$dist = Join-Path $root "dist"
$stage = Join-Path $dist "stage"
if (Test-Path $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }
New-Item -ItemType Directory -Path $stage | Out-Null

Push-Location (Join-Path $root "web")
node node_modules/next/dist/bin/next build
Pop-Location

dotnet build (Join-Path $root "Aetheric.csproj") -c Release -o (Join-Path $dist "app")
if ($LASTEXITCODE -ne 0) { exit 1 }
$app = Join-Path $dist "app"

foreach ($f in "Aetheric.dll", "Microsoft.Web.WebView2.Core.dll", "Microsoft.Web.WebView2.WinForms.dll") {
    Copy-Item (Join-Path $app $f) $stage
}
Copy-Item (Join-Path $app "runtimes\win-x64\native\WebView2Loader.dll") $stage
Copy-Item (Join-Path $app "web") (Join-Path $stage "web") -Recurse

$ver = (Get-Content (Join-Path $root "web\config.json") -Raw | ConvertFrom-Json).version
New-Item -ItemType Directory -Path (Join-Path $dist "aetheric") | Out-Null
$zip = Join-Path $dist "aetheric\Aetheric-app.zip"
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip -CompressionLevel Optimal
$sha = (Get-FileHash $zip -Algorithm SHA256).Hash

$manifest = [ordered]@{
    version = $ver
    files   = [ordered]@{ windowsApp = "aetheric/Aetheric-app.zip" }
    sha256  = [ordered]@{ windowsApp = $sha }
    roblox  = [ordered]@{ version = "version-c1f9d027352b4852" }
}
[System.IO.File]::WriteAllText((Join-Path $dist "version.json"), ($manifest | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))

dotnet publish (Join-Path $root "Boot\Boot.csproj") -c Release -o (Join-Path $dist "boot")
if ($LASTEXITCODE -ne 0) { exit 1 }
Copy-Item (Join-Path $dist "boot\AethericBoot.exe") (Join-Path $dist "Aetheric.exe")

Remove-Item -LiteralPath $stage, $app, (Join-Path $dist "boot") -Recurse -Force
Get-ChildItem $dist | Select-Object Name, Length
