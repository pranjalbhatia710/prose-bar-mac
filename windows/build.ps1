[CmdletBinding()]
param([switch] $Test)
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
          '/reference:System.Windows.Forms.dll', '/reference:System.Runtime.Serialization.dll')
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
& "$framework\csc.exe" /nologo /target:winexe /platform:anycpu /optimize+ /codepage:65001 /warn:4 /warnaserror+ @refs "/out:$exe" "$PSScriptRoot\ProseWindows.cs" "$PSScriptRoot\WindowChecks.cs"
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
    if ($process.ExitCode -ne 0 -or !$result.passed -or $result.windows -ne 3 -or $result.images.Count -lt 5) {
        throw "Native window checks failed. $($result.failure)"
    }
}
