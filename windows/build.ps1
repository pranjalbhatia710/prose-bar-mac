[CmdletBinding()]
param([switch] $Test, [switch] $Demo, [switch] $Accent, [switch] $InstallWhisper)
if ($InstallWhisper -and !$Accent) { throw 'Use -InstallWhisper with -Accent only for the disposable runner benchmark.' }
$ErrorActionPreference = 'Stop'
$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
if (!(Test-Path "$framework\csc.exe")) {
    $framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319'
}
if (!(Test-Path "$framework\csc.exe")) {
    throw 'Install the Windows .NET Framework 4.8 runtime and compiler.'
}
$outDir = Join-Path $PSScriptRoot 'out'
$exe = Join-Path $outDir 'ProseWindows.exe'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

# The desktop runtime may omit speech on Windows Server. Keep manual review usable.
$refs = @('/reference:System.dll', '/reference:System.Core.dll', '/reference:System.Drawing.dll',
          '/reference:System.Windows.Forms.dll', '/reference:System.Runtime.Serialization.dll',
          '/reference:System.IO.Compression.dll')
$speech = @("$framework\WPF\System.Speech.dll",
            "$framework\System.Speech.dll",
            "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\System.Speech\v4.0_4.0.0.0__31bf3856ad364e35\System.Speech.dll",
            "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\System.Speech\v4.0_4.0.0.0__b03f5f7f11d50a3a\System.Speech.dll")
$speechAssembly = $speech | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if ($speechAssembly) {
    $refs += @("/reference:$speechAssembly", '/define:LOCAL_SPEECH')
    Write-Host 'Building with the installed Windows speech runtime.'
} else {
    Write-Host 'No Windows speech runtime found. Building for typed or pasted input.'
}
$sources = @("$PSScriptRoot\ProseWindows.cs", "$PSScriptRoot\WindowChecks.cs",
             "$PSScriptRoot\Demo.cs", "$PSScriptRoot\SpeechProbe.cs", "$PSScriptRoot\AccentBench.cs",
             "$PSScriptRoot\LocalModel.cs", "$PSScriptRoot\WaveCapture.cs", "$PSScriptRoot\SpeechOptions.cs")
& "$framework\csc.exe" /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 /warn:4 /warnaserror+ @refs "/out:$exe" @sources
if ($LASTEXITCODE -ne 0) { throw 'The Windows companion did not compile.' }
Copy-Item -LiteralPath "$PSScriptRoot\README.md" -Destination $outDir -Force
if ($Test) {
    $report = Join-Path $outDir 'evidence\results.json'
    if (Test-Path -LiteralPath $report) { Remove-Item -LiteralPath $report -Force }
    $process = Start-Process -FilePath $exe -WorkingDirectory $outDir -ArgumentList '--test' -PassThru
    if (!$process.WaitForExit(90000)) {
        $process.Kill()
        throw 'Windows checks exceeded 90 seconds.'
    }
    if (!(Test-Path -LiteralPath $report)) { throw "No report, exit code $($process.ExitCode)." }
    $result = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
    $result.checks | ForEach-Object { Write-Host $_ }
    Write-Host "Native windows: $($result.windows), captures: $($result.images.Count), speech: $($result.speech)"
    if ($process.ExitCode -ne 0 -or !$result.passed -or $result.windows -ne 3 -or $result.images.Count -ne 8) {
        throw "Native window checks failed. $($result.failure)"
    }
    $probe = Get-Content -LiteralPath "$outDir\evidence\speech.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host "Synthetic speech: $($probe.status). $($probe.detail)"
    foreach ($take in $probe.takes) {
        Write-Host "Expected '$($take.reference)', heard '$($take.transcript)' ($($take.state)). Edits $($take.wordEdits)/$($take.referenceWords), $($take.elapsedMs) ms."
    }
}
if ($Demo) {
    $manifest = Join-Path $outDir 'demo\frames.json'
    if (Test-Path -LiteralPath $manifest) { Remove-Item -LiteralPath $manifest -Force }
    $process = Start-Process -FilePath $exe -WorkingDirectory $outDir -ArgumentList '--demo' -PassThru
    if (!$process.WaitForExit(60000)) {
        $process.Kill()
        throw 'The scripted demo exceeded 60 seconds.'
    }
    if (!(Test-Path -LiteralPath $manifest)) { throw "No frame manifest, exit code $($process.ExitCode)." }
    $recording = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($process.ExitCode -ne 0 -or !$recording.passed -or $recording.frames.Count -lt 60) {
        throw "The scripted demo failed. $($recording.failure)"
    }
    if (!(Test-Path -LiteralPath "$outDir\demo\frames.ffconcat")) { throw 'No capture timing file.' }
    Write-Host "Scripted native typing: $($recording.frames.Count) captures in $($recording.elapsedMs) ms."
}
if ($Accent) {
    if (!$env:PROSE_ACCENT_DIR -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {
        throw 'Stage the pinned accent subset on a disposable hosted Windows runner before testing.'
    }
    $scores = Join-Path $outDir 'evidence\accents.json'
    if (Test-Path -LiteralPath $scores) { Remove-Item -LiteralPath $scores -Force }
    $mode = if ($InstallWhisper) { '--accent-whisper' } else { '--accent' }
    $process = Start-Process -FilePath $exe -WorkingDirectory $outDir -ArgumentList $mode -PassThru
    if (!$process.WaitForExit(690000)) {
        $process.Kill()
        throw 'Accent check exceeded its 11.5 minute limit.'
    }
    if (!(Test-Path -LiteralPath $scores)) { throw "No accent report, exit code $($process.ExitCode)." }
    $pairs = Get-Content -LiteralPath $scores -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($engine in $pairs.engines) {
        Write-Host "$($engine.engine) edits $($engine.wordEdits)/$($engine.referenceWords), swapped $($engine.swappedEdits), missing $($engine.missingFinals), p50 $($engine.p50Ms) ms, p95 $($engine.p95Ms) ms."
    }
    if ($pairs.controlStatus -eq 'failed-control') {
        Write-Warning 'FAILED CONTROL. Windows speech missed a final or did not verify an edit. Its misses remain in the denominator.'
    }
    if ($process.ExitCode -ne 0 -or !$pairs.requiredPassed) {
        throw "Accent status $($pairs.status). $($pairs.failure) See evidence/accents.json."
    }
    if ($InstallWhisper) {
        $baseline = $pairs.engines[0]
        $candidate = $pairs.engines[1]
        if ($pairs.requiredEngine -ne 'whisper' -or $baseline.engine -ne 'windows' -or $candidate.engine -ne 'whisper' -or
            !$candidate.complete -or $candidate.rows.Count -ne 16 -or $baseline.rows.Count -ne 16 -or
            $candidate.referenceWords -ne 167 -or $baseline.referenceWords -ne 167 -or
            $candidate.wordEdits -ge $baseline.wordEdits -or $candidate.wordEdits -ge $candidate.swappedEdits) {
            throw 'Whisper must have complete, paired results and beat both Windows and swapped references.'
        }
        for ($index = 0; $index -lt 16; $index++) {
            $row = $candidate.rows[$index]
            $other = $baseline.rows[$index]
            if ($row.id -ne $other.id -or $row.referenceWords -ne $other.referenceWords -or
                $row.state -ne 'recognized' -or !$row.insertVerified -or !$row.undoVerified -or
                $row.decoder.exitCode -ne 0 -or $row.decoder.diagnostic -ne 'received') {
                throw "Whisper failed pairing, recognition, insertion or undo at clip $index."
            }
        }
        Write-Host "Whisper passed. Windows control status $($pairs.controlStatus)."
    }
}
