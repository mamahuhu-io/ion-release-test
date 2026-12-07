# Keep two stable desktop entries; preserve installations and user data.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$CurrentDirectory,
    [Parameter(Mandatory)][string]$PreviousDirectory,
    [Parameter(Mandatory)][string]$DataDirectory,
    [Parameter(Mandatory)][string]$PreviewRoot,
    [Parameter(Mandatory)][string]$BackupDirectory
)
$ErrorActionPreference = 'Stop'
$previewPrefix = [IO.Path]::GetFullPath($PreviewRoot).TrimEnd('\') + '\'
foreach ($directory in @($CurrentDirectory, $PreviousDirectory)) {
    $full = [IO.Path]::GetFullPath($directory).TrimEnd('\') + '\'
    if (!$full.StartsWith($previewPrefix, [StringComparison]::OrdinalIgnoreCase) -or !(Test-Path (Join-Path $directory 'Ion.App.exe') -PathType Leaf)) { throw "Invalid preview directory: $directory" }
}
if ($DataDirectory.Contains('"')) { throw 'Invalid data directory' }
if (Test-Path $BackupDirectory) { throw 'Use a fresh shortcut backup directory' }
$desktop = [Environment]::GetFolderPath('Desktop')
$names = @('Ion Windows 当前测试版.lnk', 'Ion Windows 上一测试版.lnk')
$shell = New-Object -ComObject WScript.Shell
$owned = @(Get-ChildItem $desktop -Filter 'Ion Windows*.lnk' | Where-Object {
    $link = $shell.CreateShortcut($_.FullName)
    $link.TargetPath.StartsWith($previewPrefix, [StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($link.TargetPath) -eq 'Ion.App.exe'
})
foreach ($name in $names) {
    $path = Join-Path $desktop $name
    if ((Test-Path $path) -and $path -notin $owned.FullName) { throw "Unrecognized existing shortcut: $name" }
}
New-Item -ItemType Directory $BackupDirectory | Out-Null
foreach ($link in $owned) { Copy-Item -LiteralPath $link.FullName -Destination $BackupDirectory }
$directories = @($CurrentDirectory, $PreviousDirectory)
for ($i = 0; $i -lt 2; $i++) {
    $link = $shell.CreateShortcut((Join-Path $desktop $names[$i]))
    $link.TargetPath = Join-Path $directories[$i] 'Ion.App.exe'
    $link.WorkingDirectory = $directories[$i]
    $link.Arguments = '--data-dir "' + $DataDirectory + '"'
    $link.Save()
    $verify = $shell.CreateShortcut((Join-Path $desktop $names[$i]))
    if ($verify.TargetPath -ne (Join-Path $directories[$i] 'Ion.App.exe') -or $verify.Arguments -ne $link.Arguments) { throw 'Shortcut verification failed; original links remain backed up' }
}
foreach ($link in $owned | Where-Object Name -NotIn $names) { Remove-Item -LiteralPath $link.FullName }
"Preview shortcuts updated; backed up $($owned.Count) original links to $BackupDirectory"
