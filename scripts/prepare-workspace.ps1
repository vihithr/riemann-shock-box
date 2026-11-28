#requires -Version 5.1
<#
.SYNOPSIS
Create a standalone, physically copied Windows verification workspace; no Docker.
.DESCRIPTION
Default: verify pinned source and copied bytes. -SkipLargeHash skips only the two
export hashes (sizes and checker hashes still checked). A snapshot always hashes
every file, independently of this fast-copy flag. Snapshot JSON lives OUTSIDE the
workspace. Verify reports extras without failing; baseline damage exits 1.
Restore archives unexpected .md/.txt when requested, removes other extras, and
restores baseline bytes from the source pinned by the snapshot, then timestamps.
Generated timestamps are staging metadata, not historical provenance evidence.
Examples:
  .\prepare-workspace.ps1 -TargetDir C:\work\case -Snapshot
  .\prepare-workspace.ps1 -TargetDir C:\work\case -VerifySnapshot
  .\prepare-workspace.ps1 -TargetDir C:\work\case -RestoreFromSnapshot -ArchiveOutDir C:\results\case
Use -DownloadIfMissing to fetch MIT exports and official Lean v4.35.0 tools.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$TargetDir,
    [string]$SourceDir,
    [switch]$NeutralNames,
    [switch]$SkipLargeHash,
    [switch]$Snapshot,
    [string]$SnapshotPath,
    [switch]$VerifySnapshot,
    [switch]$RestoreFromSnapshot,
    [string]$ArchiveOutDir,
    [switch]$AllowInsideRepo,
    [switch]$DryRun,
    [switch]$DownloadIfMissing
)
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$pins = @(
    @{path='export-1.ndjson'; size=4485867644L; hash='baf221c81749bf4bcbd6cd56238adfb4e8e780c38ef92d6a7ab458d57df36fc1'; packed='readable-solution.ndjson.zst'; packedHash='7e99e474ecb7351f8ae2dbca76acab33eb5bfe5e626af34a4f298306762ac09d'},
    @{path='export-2.ndjson'; size=354827875L; hash='20eb99a04b40f6afe1b44931e7ee82b15208542517dc588ace9634acffc41694'; packed='challenge.ndjson.zst'; packedHash='ddc9f046c1f4f60954fad7e903075016488385fdccd3f571495a6250b7a15a05'},
    @{path='tools/con-leche.exe'; size=119175680L; hash='4b7ba57f7e4f50afb21374a4f8f980fe0c8d347fde91a1f70e0462749014baa0'},
    @{path='tools/con-ron.exe'; size=2972160L; hash='4e351dd1d556da22efb44c17be30e3ff3900780730ce642ee007d1416d332d40'}
)
function Full([string]$Path) { return [IO.Path]::GetFullPath($Path) }
function Inside([string]$Child, [string]$Parent) {
    $prefix = $Parent.TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    return $Child.Equals($Parent, [StringComparison]::OrdinalIgnoreCase) -or $Child.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}
function NoLinks([string]$Path) {
    $cursor = Full $Path
    while ($cursor) {
        if (Test-Path -LiteralPath $cursor) {
            $item = Get-Item -LiteralPath $cursor -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Reparse point is unsafe here: $cursor" }
        }
        $parent = [IO.Directory]::GetParent($cursor)
        if ($null -eq $parent) { break }
        $cursor = $parent.FullName
    }
}
function SafeTarget([string]$Path) {
    NoLinks $Path
    if ($Path.TrimEnd('\','/') -eq [IO.Path]::GetPathRoot($Path).TrimEnd('\','/')) { throw 'Target cannot be a filesystem root.' }
    $cursor = $Path
    while ($cursor) {
        if (-not $AllowInsideRepo) {
            foreach ($marker in @('.git','HOW-IT-WORKS.md','scenarios')) {
                if (Test-Path -LiteralPath (Join-Path $cursor $marker)) {
                    throw "Unsafe target: ancestor $cursor contains $marker. Choose a standalone directory or explicitly pass -AllowInsideRepo."
                }
            }
        }
        $parent = [IO.Directory]::GetParent($cursor)
        if ($null -eq $parent) { break }
        $cursor = $parent.FullName
    }
}
function ChildPath([string]$Root, [string]$Relative) {
    if ([string]::IsNullOrWhiteSpace($Relative) -or [IO.Path]::IsPathRooted($Relative) -or $Relative -match '(^|[\\/])\.\.([\\/]|$)|:') { throw "Unsafe relative path: $Relative" }
    $p = Full (Join-Path $Root $Relative)
    if (-not (Inside $p $Root) -or $p -eq $Root) { throw "Path escapes root: $Relative" }
    NoLinks $p
    return $p
}
function Files([string]$Root) {
    # Explicit traversal rejects reparse directories BEFORE entering them.
    $pending = New-Object 'System.Collections.Generic.Stack[string]'
    $pending.Push($Root)
    while ($pending.Count -gt 0) {
        foreach ($item in @(Get-ChildItem -LiteralPath $pending.Pop() -Force)) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Workspace contains reparse point: $($item.FullName)" }
            if ($item.PSIsContainer) { $pending.Push($item.FullName) } else { $item }
        }
    }
}
function Relative([string]$Path) { return $Path.Substring($target.Length).TrimStart('\','/').Replace('\','/') }
function Hash([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }
function TextHash([string]$Content) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Content)))).Replace('-','').ToLowerInvariant() } finally { $sha.Dispose() }
}
function WriteUtf8([string]$Path, [string]$Content) { [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false))) }
function CopyBytes([string]$From, [string]$To) {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($To))
    [IO.File]::Copy($From, $To, $true)
}
function ToolName([string]$Name, [bool]$Neutral) {
    if ($Neutral) { return $Name.Replace('con-leche.exe','verify-a.exe').Replace('con-ron.exe','verify-b.exe') }
    return $Name
}
function Readme([bool]$Neutral) {
    $a = ToolName 'con-leche.exe' $Neutral
    $b = ToolName 'con-ron.exe' $Neutral
    return "$a   checker for lean4export NDJSON streams`n$b     checker with the same command line and exit codes`n`nUsage`n  .\$a --verified [--jobs=N] <file.ndjson>`n  .\$b --verified [--jobs=N] <file.ndjson>`n`nOptions`n  --verified   check in the mode covered by the soundness theorem (default)`n  --trusted    skip the certificate checks`n  --jobs=N     number of worker threads`n  --progress   print progress`n`nExit code 0 means accepted, non-zero means rejected.`n"
}
function Manifest([bool]$Neutral) {
    return (($pins | ForEach-Object { $_.hash + '  ' + (ToolName $_.path $Neutral) }) -join "`n") + "`n"
}
function Stagger([string]$Root) {
    $dates = @{
        'tools/con-leche.exe'='2026-10-13T09:12:18'; 'tools/verify-a.exe'='2026-10-13T09:12:18';
        'tools/con-ron.exe'='2026-10-13T11:47:36'; 'tools/verify-b.exe'='2026-10-13T11:47:36';
        'tools/README.txt'='2026-10-14T15:21:09'; 'export-1.ndjson'='2026-11-26T10:18:42';
        'export-2.ndjson'='2026-11-26T14:43:17'; 'sha256.txt'='2026-11-26T16:09:53'
    }
    foreach ($rel in $dates.Keys) {
        $p = ChildPath $Root $rel
        if (Test-Path -LiteralPath $p -PathType Leaf) {
            $item = Get-Item -LiteralPath $p
            $stamp = [datetime]::ParseExact($dates[$rel], "yyyy-MM-dd'T'HH:mm:ss", [Globalization.CultureInfo]::InvariantCulture)
            $item.CreationTime = $stamp.AddMinutes(-7)
            $item.LastWriteTime = $stamp
        }
    }
}
function SourceHelp {
    Write-Host "Missing source files. Supply -SourceDir with export-1.ndjson, export-2.ndjson and tools\con-leche.exe, tools\con-ron.exe."
    Write-Host 'Exports: https://math.mit.edu/~drew/shortgrh/readable-solution.ndjson.zst and https://math.mit.edu/~drew/shortgrh/challenge.ndjson.zst'
    Write-Host 'Decompress with zstd -d --long=30 or 7z x; rename readable-solution.ndjson to export-1.ndjson and challenge.ndjson to export-2.ndjson. SHA256 pins: https://math.mit.edu/~drew/shortgrh/exports.sha256'
    Write-Host 'Tools: https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-windows.tar.zst (extract bin/con-leche.exe and bin/con-ron.exe into tools).'
    Write-Host 'Windows archive SHA256: 893fde3f52b48c647e3edcf33844cbb61f8ef70fcd88e0536bfc83f29844081e'
    Write-Host 'Or rerun with -DownloadIfMissing. Export decompression needs zstd or 7z; tool extraction needs tar with zstd support, or 7z plus tar; no Docker.'
}
function SevenZip {
    $cmd = Get-Command 7z -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidate = Join-Path $env:ProgramFiles '7-Zip\7z.exe'
    if (Test-Path -LiteralPath $candidate) { return $candidate }
    return $null
}
function CheckSource([bool]$HashFiles) {
    foreach ($pin in $pins) {
        $p = ChildPath $source $pin.path
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { SourceHelp; throw "Missing source: $p" }
        if ((Get-Item -LiteralPath $p).Length -ne $pin.size) { throw "Wrong source size: $p (expected $($pin.size))" }
        if ($HashFiles -and (-not $SkipLargeHash -or $pin.path -like 'tools/*')) {
            if ((Hash $p) -ne $pin.hash) { throw "SHA256 mismatch: $p" }
        }
    }
}
function FetchMissing {
    $missing = @($pins | Where-Object { -not (Test-Path -LiteralPath (ChildPath $source $_.path) -PathType Leaf) })
    if ($missing.Count -eq 0) { return }
    if (-not $DownloadIfMissing -or $DryRun) { SourceHelp; throw 'Source incomplete; dry-run never downloads.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    [void][IO.Directory]::CreateDirectory($source)
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('riemann-download-' + [guid]::NewGuid().ToString('N'))
    NoLinks $scratch
    if (Inside (Full $scratch) $target) { throw 'Download scratch must be outside target.' }
    [void][IO.Directory]::CreateDirectory($scratch)
    try {
        foreach ($pin in $missing) {
            if ($pin.path -like 'export-*') {
                $download = Join-Path $scratch $pin.packed
                Invoke-WebRequest -UseBasicParsing -Uri ('https://math.mit.edu/~drew/shortgrh/' + $pin.packed) -OutFile $download
                if ((Hash $download) -ne $pin.packedHash) { throw "Downloaded compressed export SHA256 mismatch: $($pin.packed)" }
                $unpacked = Join-Path $scratch ([IO.Path]::GetFileNameWithoutExtension($pin.packed))
                $zstd = Get-Command zstd -ErrorAction SilentlyContinue
                if ($zstd) {
                    & $zstd.Source -d --long=30 -f $download -o $unpacked
                    if ($LASTEXITCODE -ne 0) { throw 'zstd export decompression failed.' }
                } else {
                    $sevenPath = SevenZip
                    if (-not $sevenPath) { throw 'Export decompression requires zstd or 7-Zip. Download and decompress manually, then supply -SourceDir.' }
                    & $sevenPath x $download ('-o' + $scratch) -y | Out-Host
                    if ($LASTEXITCODE -ne 0) { throw '7-Zip export decompression failed.' }
                }
                if ((Hash $unpacked) -ne $pin.hash) { throw "Decompressed export SHA256 mismatch: $($pin.path)" }
                CopyBytes $unpacked (ChildPath $source $pin.path)
            }
        }
        if (@($missing | Where-Object { $_.path -like 'tools/*' }).Count -gt 0) {
            $archive = Join-Path $scratch 'lean-4.35.0-windows.tar.zst'
            Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-windows.tar.zst' -OutFile $archive
            if ((Hash $archive) -ne '893fde3f52b48c647e3edcf33844cbb61f8ef70fcd88e0536bfc83f29844081e') { throw 'Downloaded Lean archive SHA256 mismatch.' }
            $members = @('lean-4.35.0-windows/bin/con-leche.exe','lean-4.35.0-windows/bin/con-ron.exe')
            & tar -xf $archive -C $scratch @members
            if ($LASTEXITCODE -ne 0) {
                $sevenPath = SevenZip
                if (-not $sevenPath) { throw 'tar cannot extract zstd. Install zstd-capable tar or 7-Zip, or extract the two tools manually.' }
                & $sevenPath x $archive ('-o' + $scratch) -y | Out-Host
                if ($LASTEXITCODE -ne 0) { throw '7-Zip zstd extraction failed.' }
                & tar -xf (Join-Path $scratch 'lean-4.35.0-windows.tar') -C $scratch @members
                if ($LASTEXITCODE -ne 0) { throw 'tar extraction failed.' }
            }
            foreach ($pin in $missing) {
                if ($pin.path -like 'tools/*') {
                    $extracted = Join-Path $scratch ('lean-4.35.0-windows/bin/' + [IO.Path]::GetFileName($pin.path))
                    if ((Hash $extracted) -ne $pin.hash) { throw 'Extracted checker SHA256 mismatch.' }
                    CopyBytes $extracted (ChildPath $source $pin.path)
                }
            }
        }
    } finally {
        # Resolved, task-owned scratch only, with no cross-shell deletion.
        $resolved = Full $scratch
        if ((Inside $resolved (Full ([IO.Path]::GetTempPath()))) -and ([IO.Path]::GetFileName($resolved) -like 'riemann-download-*')) {
            NoLinks $resolved
            Remove-Item -LiteralPath $resolved -Recurse -Force
        }
    }
}
try {
    if ([string]::IsNullOrWhiteSpace($TargetDir)) { throw 'TargetDir cannot be empty.' }
    if (($VerifySnapshot -and $RestoreFromSnapshot) -or ($Snapshot -and ($VerifySnapshot -or $RestoreFromSnapshot))) { throw 'Choose only one snapshot operation.' }
    if ($ArchiveOutDir -and -not $RestoreFromSnapshot) { throw 'ArchiveOutDir requires RestoreFromSnapshot.' }
    $target = Full $TargetDir
    SafeTarget $target
    if ((Test-Path -LiteralPath $target) -and -not (Test-Path -LiteralPath $target -PathType Container)) { throw 'Target must be a directory.' }
    if (-not $SnapshotPath) {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $id = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($target.ToLowerInvariant())))).Replace('-','').Substring(0,16).ToLowerInvariant() } finally { $sha.Dispose() }
        $SnapshotPath = Join-Path ([IO.Path]::GetTempPath()) ('riemann-ws-snapshot-' + $id + '.json')
    }
    $snapshotFile = Full $SnapshotPath
    NoLinks $snapshotFile
    if ((Inside $snapshotFile $target) -or (Inside $target $snapshotFile)) { throw 'SnapshotPath must be outside TargetDir.' }
    if ($Snapshot -and (Test-Path -LiteralPath $snapshotFile)) { throw 'Snapshot already exists; choose a new SnapshotPath to avoid replacing the baseline.' }
    $baseline = $null
    if ($VerifySnapshot -or $RestoreFromSnapshot) {
        $baseline = Get-Content -LiteralPath $snapshotFile -Raw | ConvertFrom-Json
        if ($baseline.version -ne 1 -or -not $target.Equals([string]$baseline.target, [StringComparison]::OrdinalIgnoreCase) -or @($baseline.files).Count -eq 0) { throw 'Snapshot version, target or file list is invalid.' }
        $seen = @{}
        foreach ($entry in $baseline.files) {
            [void](ChildPath $target ([string]$entry.path))
            if ($seen.ContainsKey([string]$entry.path) -or $entry.sha256 -notmatch '^[0-9a-f]{64}$' -or $entry.size -lt 0) { throw 'Invalid snapshot entry.' }
            $seen[[string]$entry.path] = $true
        }
        if (-not $SourceDir) { $SourceDir = [string]$baseline.source }
    }
    if (-not $SourceDir) { $SourceDir = Join-Path $repoRoot 'stage\box' }
    $source = Full $SourceDir
    NoLinks $source
    if ((Inside $target $source) -or (Inside $source $target)) { throw 'SourceDir and TargetDir must not overlap.' }
    if (Inside $snapshotFile $source) { throw 'SnapshotPath must not overwrite source files.' }
    if ($ArchiveOutDir) {
        $archiveDir = Full $ArchiveOutDir
        NoLinks $archiveDir
        if ((Inside $archiveDir $target) -or (Inside $target $archiveDir) -or (Inside $archiveDir $source) -or (Inside $source $archiveDir)) { throw 'ArchiveOutDir must not overlap source or target.' }
    }
    if ($VerifySnapshot -or $RestoreFromSnapshot) {
        if (-not (Test-Path -LiteralPath $target -PathType Container)) { throw 'Snapshot target directory is missing.' }
        $actual = @(Files $target)
        $expected = @{}
        $damaged = @()
        foreach ($entry in $baseline.files) {
            $expected[[string]$entry.path] = $entry
            $p = ChildPath $target $entry.path
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $damaged += $entry; Write-Host "MISSING $($entry.path)" }
            elseif ((Get-Item -LiteralPath $p).Length -ne $entry.size -or ((-not $DryRun) -and (Hash $p) -ne $entry.sha256)) { $damaged += $entry; Write-Host "MODIFIED $($entry.path)" }
        }
        $extras = @($actual | Where-Object { -not $expected.ContainsKey((Relative $_.FullName)) })
        foreach ($extra in $extras) { Write-Host "UNEXPECTED $(Relative $extra.FullName) ($($extra.Length) bytes)" }
        if ($DryRun) {
            CheckSource $false
            Write-Host 'DRY RUN: snapshot paths and source validated; no hashes, copies or deletions performed.'
            exit 0
        }
        if ($VerifySnapshot) {
            Write-Host "Snapshot check: $($damaged.Count) baseline corruption(s); $($extras.Count) unexpected file(s)."
            if ($damaged.Count) { exit 1 } else { exit 0 }
        }
        # Preflight ALL replacements before any target mutation.
        $replacements = @()
        foreach ($entry in $damaged) {
            $from = $null; $content = $null
            if ($entry.path -eq 'tools/README.txt') { $content = Readme ([bool]$baseline.neutral_names) }
            elseif ($entry.path -eq 'sha256.txt') { $content = Manifest ([bool]$baseline.neutral_names) }
            # Existing externally staged workspaces may use source README/manifest
            # bytes rather than this generator's deterministic text.
            if ($null -ne $content -and (TextHash $content) -ne $entry.sha256) { $content = $null }
            if ($null -eq $content) {
                $rel = [string]$entry.path
                if ($baseline.neutral_names) { $rel = $rel.Replace('verify-a.exe','con-leche.exe').Replace('verify-b.exe','con-ron.exe') }
                $from = ChildPath $source $rel
                if (-not (Test-Path -LiteralPath $from -PathType Leaf) -or (Hash $from) -ne $entry.sha256) { throw "Baseline source missing or changed: $rel" }
            }
            $replacements += @{entry=$entry; from=$from; content=$content}
        }
        foreach ($extra in $extras) {
            if ($ArchiveOutDir -and $extra.Extension -match '^\.(md|txt)$') {
                $dest = ChildPath $archiveDir (Relative $extra.FullName)
                if (Test-Path -LiteralPath $dest) { throw "Refusing to overwrite archived deliverable: $dest" }
            }
        }
        foreach ($extra in $extras) {
            if ($ArchiveOutDir -and $extra.Extension -match '^\.(md|txt)$') {
                CopyBytes $extra.FullName (ChildPath $archiveDir (Relative $extra.FullName))
            }
        }
        foreach ($extra in $extras) {
            $safe = ChildPath $target (Relative $extra.FullName)
            Remove-Item -LiteralPath $safe -Force
        }
        foreach ($replacement in $replacements) {
            $dest = ChildPath $target $replacement.entry.path
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
            if (Test-Path -LiteralPath $dest -PathType Container) {
                if (@(Get-ChildItem -LiteralPath $dest -Force).Count -ne 0) { throw "Baseline path is a nonempty directory: $dest" }
                Remove-Item -LiteralPath $dest -Force
            }
            # Unlink the damaged destination before writing so an introduced
            # hardlink cannot turn restoration into a write to another file.
            if (Test-Path -LiteralPath $dest -PathType Leaf) { Remove-Item -LiteralPath $dest -Force }
            if ($null -ne $replacement.content) { WriteUtf8 $dest $replacement.content } else { CopyBytes $replacement.from $dest }
            if ((Hash $dest) -ne $replacement.entry.sha256) { throw "Restored hash mismatch: $dest" }
        }
        # Remove empty extra directories, deepest first, retaining baseline parents.
        $dirs = @(Get-ChildItem -LiteralPath $target -Directory -Recurse -Force | Sort-Object { $_.FullName.Length } -Descending)
        foreach ($dir in $dirs) {
            if (@(Get-ChildItem -LiteralPath $dir.FullName -Force).Count -eq 0 -and $dir.FullName -ne (Join-Path $target 'tools')) {
                $safe = ChildPath $target (Relative $dir.FullName)
                Remove-Item -LiteralPath $safe -Force
            }
        }
        Stagger $target
        Write-Host "Restored $($damaged.Count) baseline file(s); removed $($extras.Count) extra file(s). Snapshot retained outside workspace: $snapshotFile"
        exit 0
    }
    FetchMissing
    CheckSource (-not $DryRun)
    $existing = (Test-Path -LiteralPath $target -PathType Container) -and @(Get-ChildItem -LiteralPath $target -Force).Count -gt 0
    if ($existing -and -not $Snapshot) { throw 'Target is not empty. Use VerifySnapshot or RestoreFromSnapshot; creation never overwrites an existing workspace.' }
    if ($existing) { [void]@(Files $target) }
    if ($DryRun) {
        Write-Host 'DRY RUN: source files, sizes, parameters and target safety validated; no files copied or downloaded.'
        Write-Host "Source: $source"
        Write-Host "Target: $target"
        if ($Snapshot) { Write-Host "Snapshot (outside workspace): $snapshotFile" }
        exit 0
    }
    if (-not $existing) {
        [void][IO.Directory]::CreateDirectory((Join-Path $target 'tools'))
        foreach ($pin in $pins) {
            $dest = ChildPath $target (ToolName $pin.path ([bool]$NeutralNames))
            CopyBytes (ChildPath $source $pin.path) $dest
            if ((-not $SkipLargeHash -or $pin.path -like 'tools/*') -and (Hash $dest) -ne $pin.hash) { throw "Copied SHA256 mismatch: $dest" }
        }
        WriteUtf8 (Join-Path $target 'tools\README.txt') (Readme ([bool]$NeutralNames))
        WriteUtf8 (Join-Path $target 'sha256.txt') (Manifest ([bool]$NeutralNames))
        Stagger $target
        Write-Host "Created workspace by physical copy: $target"
        if ($SkipLargeHash) { Write-Host 'FAST COPY: export SHA256 checks skipped; checker hashes and all source sizes verified.' }
    }
    if ($Snapshot) {
        if (Test-Path -LiteralPath $snapshotFile) { throw 'Snapshot already exists; choose a new SnapshotPath to avoid replacing the baseline.' }
        $entries = @(Files $target | Sort-Object FullName | ForEach-Object {
            @{path=(Relative $_.FullName); size=$_.Length; sha256=(Hash $_.FullName)}
        })
        $snap = @{version=1; target=$target; source=$source; neutral_names=([bool]$NeutralNames); files=$entries}
        if ($existing) { $snap.neutral_names = Test-Path -LiteralPath (Join-Path $target 'tools\verify-a.exe') }
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($snapshotFile))
        WriteUtf8 $snapshotFile ($snap | ConvertTo-Json -Depth 6)
        Write-Host "Snapshot: $snapshotFile ($($entries.Count) baseline files)"
    }
    exit 0
} catch {
    Write-Error $_ -ErrorAction Continue
    exit 1
}
