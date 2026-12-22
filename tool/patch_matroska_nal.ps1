param(
  [Parameter(Mandatory=$true)][string]$OriginalAar,
  [Parameter(Mandatory=$true)][string]$PatchedAar,
  [Parameter(Mandatory=$true)][string]$Jdk
)
$ErrorActionPreference='Stop'
$original=(Resolve-Path $OriginalAar).Path
$dest=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($PatchedAar)
if ($original -eq $dest) { throw 'Use a separate destination for the patched AAR' }
if ((Get-FileHash -LiteralPath $original).Hash -ne 'D611A11F7BC6CEF11F789C1CAE4FE75AB9332A9E393405E98CFA8E147D698316') {
  throw 'The patch requires the pinned custom Media3 extractor AAR'
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$scratch=Join-Path ([IO.Path]::GetTempPath()) ('ltv-matroska-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $scratch | Out-Null
$jar=Join-Path $scratch 'classes.jar'
$before=Join-Path $scratch 'before.class'
$after=Join-Path $scratch 'after.class'
$name='androidx/media3/extractor/mkv/MatroskaExtractor.class'
$zip=[IO.Compression.ZipFile]::OpenRead($original)
try {[IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry('classes.jar'),$jar,$false)} finally {$zip.Dispose()}
$zip=[IO.Compression.ZipFile]::OpenRead($jar)
try {[IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry($name),$before,$false)} finally {$zip.Dispose()}
& "$Jdk/bin/java.exe" --add-exports java.base/jdk.internal.org.objectweb.asm=ALL-UNNAMED --add-exports java.base/jdk.internal.org.objectweb.asm.tree=ALL-UNNAMED (Join-Path $PSScriptRoot 'PatchMatroskaNal.java') $before $after
if ($LASTEXITCODE) { throw 'Matroska bytecode patch failed' }
function ReplaceEntry($archive,$entry,$file) {
  $zip=[IO.Compression.ZipFile]::Open($archive,[IO.Compression.ZipArchiveMode]::Update)
  try {
    $zip.GetEntry($entry).Delete()
    $new=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$file,$entry)
    $new.LastWriteTime=[DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
  } finally {$zip.Dispose()}
}
ReplaceEntry $jar $name $after
Copy-Item -LiteralPath $original -Destination $dest
ReplaceEntry $dest 'classes.jar' $jar

