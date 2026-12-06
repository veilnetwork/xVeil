# Stand-only OS-vault qualification. All probe artifacts, including the SDK
# copy and synthetic DPAPI store, must live off the system drive.
param(
    [Parameter(Mandatory=$true)][string]$Root,
    [Parameter(Mandatory=$true)][string]$SdkSeed,
    [Parameter(Mandatory=$true)][string]$PubSeed,
    [string]$FlutterRevision = '559ffa3f75e7402d65a8def9c28389a9b2e6fe42',
    [string]$SecureStorageVersion = '10.3.4',
    [string]$WindowsStorageVersion = '4.1.0',
    [string]$PathProviderInterfaceVersion = '2.1.3',
    [string]$VisualStudioInstance = ''
)
$ErrorActionPreference = 'Stop'
$Root = [IO.Path]::GetFullPath($Root)
if ($Root -notmatch '^[YZ]:\\xveil-vault-probe-[a-f0-9]+$') {
    throw 'Use a fresh Y: or Z: xveil-vault-probe directory'
}
if ((Get-PSDrive $Root.Substring(0,1)).Free -lt 10GB) { throw 'Insufficient space' }
if (Test-Path (Join-Path $Root 'source')) { throw 'Probe workspace already used' }
foreach ($dir in @('tmp','home','appdata','localappdata','nuget','vault')) {
    New-Item -ItemType Directory -Path (Join-Path $Root $dir) | Out-Null
}
$env:TEMP = $env:TMP = Join-Path $Root 'tmp'
$env:HOME = $env:USERPROFILE = Join-Path $Root 'home'
$env:APPDATA = Join-Path $Root 'appdata'
$env:LOCALAPPDATA = Join-Path $Root 'localappdata'
$env:PUB_CACHE = Join-Path $Root 'pub-cache'
$env:NUGET_PACKAGES = Join-Path $Root 'nuget'
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:DART_SUPPRESS_ANALYTICS = 'true'
$env:XVEIL_VAULT_PROBE_DIRECTORY = Join-Path $Root 'vault'
$env:GIT_CONFIG_GLOBAL = Join-Path $Root 'gitconfig'
# Use the installed instance with ATL when several VS installations coexist.
if ($VisualStudioInstance) {
    if (!(Test-Path $VisualStudioInstance -PathType Container)) { throw 'VS instance missing' }
}
$Sdk = Join-Path $Root 'flutter'
function Copy-Seed($from, $to, $name) {
    & robocopy $from $to /E /XJ /R:1 /W:1 /NFL /NDL /NP | Out-File (Join-Path $Root "$name.log")
    if ($LASTEXITCODE -ge 8) { throw "$name seed copy failed: $LASTEXITCODE" }
}
function Run-Checked($exe, [string[]]$arguments) {
    & $exe @arguments
    if ($LASTEXITCODE -ne 0) { throw "$exe failed: $LASTEXITCODE" }
}
Write-Output 'Copying SDK and package cache to test drive'
Copy-Seed $SdkSeed $Sdk 'sdk-copy'
# Only hosted package content and hashes, not login state or other cache data.
foreach ($cachePart in @('hosted','hosted-hashes')) {
    Copy-Seed (Join-Path $PubSeed $cachePart) (Join-Path $env:PUB_CACHE $cachePart) "pub-$cachePart"
}
Run-Checked git @('-C',$Sdk,'checkout','--detach',$FlutterRevision)
$Flutter = Join-Path $Sdk 'bin\flutter.bat'
Run-Checked $Flutter @('--version')
$Source = Join-Path $Root 'source'
Run-Checked $Flutter @('create','--no-pub','--empty','--platforms=windows','--project-name','xveil_vault_probe','--org','network.veil.test',$Source)
@"
name: xveil_vault_probe
publish_to: none
environment:
  sdk: ^3.12.0
dependencies:
  flutter:
    sdk: flutter
  flutter_secure_storage: "$SecureStorageVersion"
  path_provider_platform_interface: "$PathProviderInterfaceVersion"
dependency_overrides:
  flutter_secure_storage_windows: "$WindowsStorageVersion"
flutter:
  uses-material-design: true
"@ | Set-Content -Encoding utf8 (Join-Path $Source 'pubspec.yaml')
Copy-Item (Join-Path $Root 'trusted_renewal_vault.dart') (Join-Path $Source 'lib\trusted_renewal_vault.dart')
(Get-Content -Raw (Join-Path $Root 'probe.dart')).Replace('package:xveil/data/storage/trusted_renewal_vault.dart','trusted_renewal_vault.dart') |
    Set-Content -Encoding utf8 (Join-Path $Source 'lib\probe.dart')
# Redirect only the probe's application-support path, so the real DPAPI plugin
# never writes its test data to the installed user's application directory.
@'
import 'dart:io';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'probe.dart' as probe;

class ProbePathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async {
    final path = Platform.environment['XVEIL_VAULT_PROBE_DIRECTORY'];
    if (path == null || !RegExp(r'^[YZ]:[\\/]').hasMatch(path)) {
      throw StateError('Probe requires an external workspace');
    }
    return path;
  }
}

void main() {
  PathProviderPlatform.instance = ProbePathProvider();
  probe.main();
}
'@ | Set-Content -Encoding utf8 (Join-Path $Source 'lib\main.dart')
Push-Location $Source
try {
    Run-Checked $Flutter @('pub','get','--offline')
    if ($VisualStudioInstance) {
        # The Flutter tool supplies -G explicitly, so CMAKE_GENERATOR_INSTANCE
        # in the environment is not enough to override its auto-selected VS.
        Run-Checked $Flutter @('build','windows','--release','--config-only','--no-pub')
        $Build = Join-Path $Source 'build\windows\x64'
        Rename-Item $Build 'x64-autoselected'
        $Cmake = Join-Path $VisualStudioInstance 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
        Run-Checked $Cmake @('-S',(Join-Path $Source 'windows'),'-B',$Build,
            '-G','Visual Studio 17 2022','-A','x64',
            "-DCMAKE_GENERATOR_INSTANCE=$VisualStudioInstance",'-DFLUTTER_TARGET_PLATFORM=windows-x64')
        Run-Checked $Cmake @('--build',$Build,'--config','Release','--target','INSTALL')
    } else {
        Run-Checked $Flutter @('build','windows','--release','--no-pub')
    }
} finally { Pop-Location }
$Exe = Join-Path $Source 'build\windows\x64\runner\Release\xveil_vault_probe.exe'
if (!(Test-Path $Exe)) { throw 'Probe executable missing' }
$env:XVEIL_VAULT_PROBE_HANDLE = [Guid]::NewGuid().ToString('N')
function Invoke-Probe($mode) {
    $env:XVEIL_VAULT_PROBE_MODE = $mode
    $env:XVEIL_VAULT_PROBE_RESULT = Join-Path $Root "$mode.log"
    $proc = Start-Process -FilePath $Exe -WorkingDirectory (Split-Path $Exe) -PassThru
    try {
        if (!$proc.WaitForExit(45000)) { throw "$mode timed out" }
        $expected = "XVEIL_VAULT_PROBE:$($env:XVEIL_VAULT_PROBE_HANDLE):${mode}:ok"
        if ($proc.ExitCode -ne 0 -or !(Test-Path $env:XVEIL_VAULT_PROBE_RESULT) -or
            (Get-Content -Raw $env:XVEIL_VAULT_PROBE_RESULT).Trim() -ne $expected) {
            throw "$mode failed; see result file in $Root"
        }
        Write-Output "$mode passed"
    } finally {
        if (!$proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
        $proc.Dispose()
    }
}
try {
    Invoke-Probe 'enroll'
    $store = Join-Path $env:XVEIL_VAULT_PROBE_DIRECTORY 'flutter_secure_storage.dat'
    if (!(Test-Path $store -PathType Leaf) -or (Get-Item $store).Length -eq 0) {
        throw 'Expected nonempty DPAPI store on test drive'
    }
    Get-FileHash $store -Algorithm SHA256 | Format-Table -AutoSize
    Invoke-Probe 'verify'
} finally { Invoke-Probe 'forget' }
Invoke-Probe 'absent'
Write-Output "PASS: Windows DPAPI roundtrip, cold read, deletion and cold absence. $Root"
