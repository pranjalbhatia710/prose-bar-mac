[CmdletBinding()]
param([switch] $Test, [switch] $Demo, [switch] $Accent, [switch] $InstallWhisper, [switch] $InstallParakeet,
      [switch] $Spoken, [switch] $QuickCheck)
if (($InstallWhisper -or $InstallParakeet) -and !$Accent) {
    throw 'Model setup flags require -Accent on a disposable hosted Windows runner.'
}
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
             "$PSScriptRoot\LocalModel.cs", "$PSScriptRoot\WaveCapture.cs", "$PSScriptRoot\SpeechOptions.cs",
             "$PSScriptRoot\Parakeet.cs", "$PSScriptRoot\SpokenDemo.cs", "$PSScriptRoot\Motion.cs",
             "$PSScriptRoot\QuickReview.cs", "$PSScriptRoot\QuickChecks.cs", "$PSScriptRoot\Style.cs",
             "$PSScriptRoot\QuickPaste.cs", "$PSScriptRoot\StartupCheck.cs")
if ($InstallParakeet) {
    if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {
        throw 'Packaging requires the disposable hosted Windows runner.'
    }
    $packageScript = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\benchmarks\win-local\check.py'))
    $decoderDir = [IO.Path]::GetFullPath((Join-Path $outDir 'decoder'))
    & python $packageScript --package $decoderDir
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath "$decoderDir\ProseDecoder.exe")) {
        throw 'The x64 Parakeet worker could not be packaged.'
    }
    & python "$PSScriptRoot\pack_icon.py"
    if ($LASTEXITCODE -ne 0) { throw 'The Prose icon could not be packaged.' }
    $refs += "/win32icon:$outDir\Prose.ico"
}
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
    if ($env:RUNNER_ENVIRONMENT -eq 'github-hosted' -and $env:RUNNER_OS -eq 'Windows' -and !$result.styleChecked) {
        throw 'The native F6 preview and restore checks did not finish.'
    }
    $probe = Get-Content -LiteralPath "$outDir\evidence\speech.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host "Synthetic speech: $($probe.status). $($probe.detail)"
    foreach ($take in $probe.takes) {
        Write-Host "Expected '$($take.reference)', heard '$($take.transcript)' ($($take.state)). Edits $($take.wordEdits)/$($take.referenceWords), $($take.elapsedMs) ms."
    }
}
if ($QuickCheck) {
    if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows' -or $env:GITHUB_ACTIONS -ne 'true') {
        throw 'Quick Review focus checks require a disposable GitHub-hosted Windows runner.'
    }
    $quickFile = Join-Path $outDir 'evidence\quick.json'
    $quickImage = Join-Path $outDir 'evidence\09-quick-review.png'
    foreach ($file in @($quickFile, $quickImage)) {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    }
    $process = Start-Process -FilePath $exe -WorkingDirectory $outDir -ArgumentList '--quick-check' -PassThru
    if (!$process.WaitForExit(50000)) {
        $process.Kill()
        throw 'Quick Review checks exceeded 50 seconds.'
    }
    if (!(Test-Path -LiteralPath $quickFile)) { throw "No Quick Review report, exit code $($process.ExitCode)." }
    $quick = Get-Content -LiteralPath $quickFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $quick.checks | ForEach-Object { Write-Host $_ }
    if ($env:PROSE_QUICK_PASTE -eq 'public') {
        $clip = $quick.clipboard
        Write-Host "Native clipboard: $($clip.status). $($clip.failure)"
        if ($clip.status -eq 'passed') {
            if (!$clip.copied -or !$clip.returned -or !$clip.pasted -or !$clip.undone -or !$clip.cleared) {
                throw 'Incomplete native paste verification.'
            }
        } elseif ($clip.status -notlike 'unsupported-*') { throw 'The native paste control failed.' }
    }
    if ($process.ExitCode -ne 0 -or !$quick.passed -or !$quick.registered -or !$quick.externalForeground -or
        !$quick.returnedAfterEscape -or !$quick.returnedAfterCopy -or !$quick.childUnchanged -or
        $quick.explicitCopies -ne 1 -or !(Test-Path -LiteralPath $quickImage)) {
        throw "Quick Review check failed. $($quick.failure)"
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
    $mode = if ($InstallWhisper -and $InstallParakeet) { '--accent-all' }
            elseif ($InstallParakeet) { '--accent-parakeet' }
            elseif ($InstallWhisper) { '--accent-whisper' }
            else { '--accent' }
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
    if ($InstallWhisper -or $InstallParakeet) {
        $name = if ($InstallParakeet) { 'parakeet' } else { 'whisper' }
        $baseline = $pairs.engines[0]
        $candidate = $pairs.engines[-1]
        if ($pairs.requiredEngine -ne $name -or $baseline.engine -ne 'windows' -or $candidate.engine -ne $name -or
            !$candidate.complete -or $candidate.rows.Count -ne 16 -or $baseline.rows.Count -ne 16 -or
            $candidate.referenceWords -ne 167 -or $baseline.referenceWords -ne 167 -or
            $candidate.wordEdits -ge $baseline.wordEdits -or $candidate.wordEdits -ge $candidate.swappedEdits) {
            throw "The required $name engine must have complete, paired results and beat both Windows and swapped references."
        }
        if ($InstallWhisper -and $InstallParakeet -and ($pairs.engines.Count -ne 3 -or $pairs.engines[1].engine -ne 'whisper')) {
            throw 'The three-engine comparison is incomplete.'
        }
        foreach ($engine in $pairs.engines) {
            if ($engine.rows.Count -ne 16 -or $engine.referenceWords -ne 167) { throw 'Incomplete paired rows.' }
            for ($index = 0; $index -lt 16; $index++) {
                $row = $engine.rows[$index]
                $other = $baseline.rows[$index]
                if ($row.id -ne $other.id -or $row.referenceWords -ne $other.referenceWords -or
                    $row.pace -ne $other.pace -or $row.seconds -ne $other.seconds) {
                    throw "Fixture alignment failed for $($engine.engine) at clip $index."
                }
                if ($row.state -ne 'recognized' -and $row.wordEdits -ne $row.referenceWords) {
                    throw 'A missing final must cost every reference word.'
                }
                if ($engine.engine -eq $name -and
                    ($row.state -ne 'recognized' -or !$row.insertVerified -or !$row.undoVerified)) {
                    throw "$name failed recognition, insertion or undo at clip $index."
                }
                if ($engine.engine -eq 'whisper' -and $row.state -eq 'recognized' -and
                    ($row.decoder.exitCode -ne 0 -or $row.decoder.diagnostic -ne 'received' -or $row.decoder.audioContext -ne 0)) {
                    throw "Whisper decoder check failed at clip $index."
                }
            }
        }
        Write-Host "Required engine $name passed. Windows control status $($pairs.controlStatus)."
    }
}
if ($Spoken) {
    if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:RUNNER_OS -ne 'Windows') {
        throw 'The spoken demo needs an already staged Parakeet model on the disposable Windows runner.'
    }
    $manifest = Join-Path $outDir 'spoken\frames.json'
    if (Test-Path -LiteralPath $manifest) { Remove-Item -LiteralPath $manifest -Force }
    $process = Start-Process -FilePath $exe -WorkingDirectory $outDir -ArgumentList '--spoken' -PassThru
    if (!$process.WaitForExit(95000)) {
        $process.Kill()
        throw 'The synthesized speech demo exceeded 95 seconds.'
    }
    if (!(Test-Path -LiteralPath $manifest)) { throw "No spoken demo manifest, exit code $($process.ExitCode)." }
    $evidenceDir = Join-Path $outDir 'evidence'
    New-Item -ItemType Directory -Force -Path $evidenceDir | Out-Null
    Copy-Item -LiteralPath $manifest -Destination (Join-Path $evidenceDir 'spoken.json') -Force
    $voice = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
    $steps = ($voice.frames | Select-Object -ExpandProperty scene | Get-Unique) -join ','
    if ($process.ExitCode -ne 0 -or !$voice.passed -or !$voice.approved -or !$voice.undoVerified -or
        $voice.label -ne 'Synthesized voice  /  local Parakeet' -or $voice.voiceRate -ne 2 -or
        $voice.voiceLocale -ne 'en-US' -or $voice.decodeMs -ge $voice.deadlineMs -or
        $steps -ne 'voice-target,voice-speaking,voice-decoding,voice-review,voice-approved,voice-undo') {
        throw "Spoken demo failed. $($voice.failure) Synthetic result '$($voice.syntheticTranscript)'."
    }
    Write-Host "Local Parakeet heard '$($voice.syntheticTranscript)' in $($voice.decodeMs) ms after a $($voice.voiceMs) ms synthetic take."
}
