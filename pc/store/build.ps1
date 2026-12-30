# Makes out\Dropferry.msix from dist\Dropferry (see .github/workflows/windows-store.yml). It is not signed:
# Microsoft signs it after the review. identity.json must say exactly what Partner Center shows under Product identity.
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'
$kit = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\makeappx.exe" | Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
$kit = $kit.DirectoryName
$id = Get-Content "$PSScriptRoot\identity.json" -Raw | ConvertFrom-Json
$folder = 'dist\Package'
Remove-Item $folder -Recurse -Force -ErrorAction SilentlyContinue
Copy-Item dist\Dropferry $folder -Recurse
Copy-Item $folder\Dropferry.exe $folder\DropferryStart.exe
Copy-Item "$PSScriptRoot\images" $folder -Recurse
$text = Get-Content "$PSScriptRoot\AppxManifest.xml" -Raw
foreach ($pair in @{IDENTITY_NAME = $id.name; IDENTITY_PUBLISHER = $id.publisher; PUBLISHER_NAME = $id.publisherName; IDENTITY_VERSION = "$Version.0"}.GetEnumerator()) {
  $text = $text.Replace($pair.Key, [Security.SecurityElement]::Escape($pair.Value))
}
[IO.File]::WriteAllText("$PWD\$folder\AppxManifest.xml", $text)
New-Item out -ItemType Directory -Force | Out-Null
# The index that lets Windows pick the right size of each picture.
& "$kit\makepri.exe" createconfig /cf out\pri.xml /dq en-US /pv 10.0.0 /o | Out-Null
& "$kit\makepri.exe" new /pr $folder /cf out\pri.xml /mn "$folder\AppxManifest.xml" /of "$folder\resources.pri" /o | Out-Null
if ($LASTEXITCODE) { throw 'makepri' }
& "$kit\makeappx.exe" pack /d $folder /p out\Dropferry.msix /o | Select-Object -Last 3
if ($LASTEXITCODE) { throw 'makeappx' }
$kit | Set-Content out\kit.txt
