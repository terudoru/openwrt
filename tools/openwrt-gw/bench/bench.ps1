<#
.SYNOPSIS
Measures parallel internet throughput with Windows curl.exe.
.DESCRIPTION
Streams cycle through -Url for downloads and -UpUrl for uploads. Each download
URL has its own sequence of 350 MB byte ranges. Uploads POST the same 300 MB
file to Cloudflare by default. -Preset jp supplies Japanese download mirrors
and probes them over the selected IP family when -Url is omitted.
A timed-out stream contributes its partial speed if the speed is positive and
the HTTP status is 206 for downloads (200 also works with -AllowFullBody) or
2xx for uploads. If any stream fails, the run has a blank Mbps value and is
excluded from the summary statistics.
.EXAMPLE
powershell -NoProfile -File tools/openwrt-gw/bench/bench.ps1 -Streams 1,4 -Repeat 1 -Seconds 8
#>
[CmdletBinding()]
param(
    [ValidateSet(4, 6)]
    [int]$Family = 4,

    # Windows PowerShell -File collapses "1,4" to 14 when binding directly to int[].
    [string[]]$Streams = @('1', '4', '8', '16'),

    [ValidateRange(1, 2147483647)]
    [int]$Repeat = 3,

    [ValidateRange(1, 2147483647)]
    [int]$Seconds = 15,

    [ValidateSet('down', 'up', 'both')]
    [string]$Direction = 'down',

    [string[]]$Url = @('https://ftp.udx.icscoe.jp/Linux/ubuntu-releases/noble/ubuntu-24.04.4-desktop-amd64.iso'),

    [string]$Label = '',

    [string]$OutCsv,

    [string[]]$UpUrl = @('https://speed.cloudflare.com/__up'),

    [switch]$AllowFullBody,

    [ValidateSet('none', 'jp')]
    [string]$Preset = 'none'
)

$ErrorActionPreference = 'Stop'
$curl = 'C:\Windows\System32\curl.exe'
$invariant = [System.Globalization.CultureInfo]::InvariantCulture
$rangeSize = 350000000L

[int[]]$streamCounts = foreach ($entry in $Streams -split ',') {
    [int]$count = 0
    if (-not [int]::TryParse($entry, [ref]$count) -or $count -lt 1 -or $count -gt 64) {
        throw "Invalid stream count '$entry'. Use integers from 1 to 64, such as 1,4,8."
    }
    $count
}
if ($streamCounts.Count -eq 0) {
    throw 'Specify at least one stream count.'
}

$directions = @($Direction.ToLowerInvariant())
if ($Direction -eq 'both') {
    $directions = @('down', 'up')
}
if (-not (Test-Path -LiteralPath $curl -PathType Leaf)) {
    throw "Windows curl.exe is missing at $curl."
}

function ConvertTo-BenchUris {
    param([string[]]$Values, [string]$ParameterName)

    if (-not $Values.Count) {
        throw "Specify at least one URL for -$ParameterName."
    }
    foreach ($value in $Values) {
        [uri]$uri = $null
        if (-not [uri]::TryCreate($value, [System.UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -notin @('http', 'https')) {
            throw "-$ParameterName must contain only absolute HTTP or HTTPS URLs."
        }
        [uri]($uri.GetLeftPart([System.UriPartial]::Query))
    }
}

function Get-JpPresetUrls {
    # Each mirror passed a 1 MB HTTP 206 probe over IPv4 and IPv6.
    $mirrors = @(
        'https://ftp.udx.icscoe.jp/Linux/ubuntu-releases/noble/ubuntu-24.04.4-desktop-amd64.iso'
        'https://ftp.jaist.ac.jp/pub/Linux/ubuntu-releases/noble/ubuntu-24.04.4-desktop-amd64.iso'
        'https://ftp.tsukuba.wide.ad.jp/Linux/ubuntu-releases/noble/ubuntu-24.04.4-desktop-amd64.iso'
        'https://ftp.iij.ad.jp/pub/linux/ubuntu/releases/noble/ubuntu-24.04.4-desktop-amd64.iso'
    )
    $available = @(foreach ($mirror in $mirrors) {
        $headers = & $curl --disable "-$Family" --silent --globoff --output NUL --max-time 7 `
            --max-filesize 1000000 --range 0-999999 --dump-header - `
            --write-out '%{http_code} %{size_download}' --url $mirror
        $probeExit = $LASTEXITCODE
        $metrics = $headers | Select-Object -Last 1
        $contentRange = $headers -match '^Content-Range: bytes 0-999999/\d+\s*$' | Select-Object -Last 1
        if ($probeExit -eq 0 -and $metrics -eq '206 1000000' -and
            $contentRange -match '/(\d+)\s*$' -and [long]$Matches[1] -gt 2000000000L) {
            [pscustomobject]@{ Url = $mirror; Length = [long]$Matches[1] }
        } else {
            Write-Warning "Preset jp dropped $(([uri]$mirror).Host) on IPv$Family (curl exit $probeExit, HTTP $(($metrics -split ' ')[0]))."
        }
    })
    if (-not $available.Count) {
        throw "Preset jp found no usable IPv$Family download mirrors."
    }

    $maxStreams = ($streamCounts | Measure-Object -Maximum).Maximum
    for ($index = 0; $index -lt [math]::Min($available.Count, $maxStreams); $index++) {
        $lastRangeStart = [math]::Floor(($maxStreams - 1 - $index) / $available.Count) * $rangeSize
        if ($lastRangeStart -ge $available[$index].Length) {
            throw "Preset jp has too few byte ranges for $maxStreams streams across the $($available.Count) usable mirrors."
        }
    }
    $available.Url
}

function Resolve-BenchCsvPath {
    param([string]$Path)

    $expectedHeader = 'timestamp,label,family,direction,streams,repeat,mbps,note,detail'
    $candidate = $Path
    $extension = [System.IO.Path]::GetExtension($Path)
    $stem = $Path.Substring(0, $Path.Length - $extension.Length)
    $version = 2
    while (Test-Path -LiteralPath $candidate) {
        $header = Get-Content -LiteralPath $candidate -TotalCount 1
        if (($header -replace '"') -ceq $expectedHeader -or (Get-Item -LiteralPath $candidate).Length -eq 0) {
            break
        }
        $candidate = "$stem-v$version$extension"
        $version++
    }
    if ($candidate -cne $Path) {
        Write-Host "CSV header differs in '$Path'. Writing to '$candidate'."
    }
    $candidate
}

$urlsByDirection = @{}
if ('down' -in $directions) {
    if ($Preset -eq 'jp' -and -not $PSBoundParameters.ContainsKey('Url')) {
        $Url = @(Get-JpPresetUrls)
    }
    $urlsByDirection.down = @(ConvertTo-BenchUris -Values $Url -ParameterName 'Url')
}
if ('up' -in $directions) {
    $urlsByDirection.up = @(ConvertTo-BenchUris -Values $UpUrl -ParameterName 'UpUrl')
}
if ($OutCsv) {
    $OutCsv = Resolve-BenchCsvPath -Path $OutCsv
}

function Invoke-BenchRun {
    param([int]$Count, [string]$RunDirection, [string]$UploadPath, [uri[]]$Urls)

    $requests = [System.Collections.Generic.List[object]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $targetsByUrl = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $activeTargets = [System.Collections.Generic.List[object]]::new()
    $commonArgs = "--disable -$Family --silent --show-error --fail --globoff --output NUL --max-time $Seconds"

    try {
        # Start every stream before waiting for any of them.
        for ($stream = 1; $stream -le $Count; $stream++) {
            $targetUri = $Urls[($stream - 1) % $Urls.Count]
            $targetUrl = $targetUri.AbsoluteUri
            if (-not $targetsByUrl.ContainsKey($targetUrl)) {
                $target = @{ Uri = $targetUri; NextRangeStart = 0L; BytesPerSecond = 0.0 }
                $targetsByUrl.Add($targetUrl, $target)
                $activeTargets.Add($target)
            }
            $target = $targetsByUrl[$targetUrl]
            if ($RunDirection -eq 'down') {
                $start = $target.NextRangeStart
                $target.NextRangeStart += $rangeSize
                $end = $target.NextRangeStart - 1
                $transferArgs = '--range {0}-{1} --write-out "%{{speed_download}} %{{http_code}}" --url "{2}"' -f $start, $end, $targetUrl
            } else {
                # --upload-file streams from disk. --request POST sets Cloudflare's method.
                $transferArgs = '--request POST --upload-file "{0}" --header "Content-Type: application/octet-stream" --header "Expect:" --write-out "%{{speed_upload}} %{{http_code}}" --url "{1}"' -f $UploadPath, $targetUrl
            }

            $process = [System.Diagnostics.Process]::new()
            $process.StartInfo.FileName = $curl
            $process.StartInfo.Arguments = "$commonArgs $transferArgs"
            $process.StartInfo.UseShellExecute = $false
            $process.StartInfo.CreateNoWindow = $true
            $process.StartInfo.RedirectStandardOutput = $true
            $process.StartInfo.RedirectStandardError = $true
            # Schannel diagnostics use the Windows ANSI code page.
            $process.StartInfo.StandardErrorEncoding = [System.Text.Encoding]::Default
            try {
                if (-not $process.Start()) {
                    throw 'Process.Start returned false.'
                }
            } catch {
                $process.Dispose()
                $notes.Add("stream $stream could not start curl ($($_.Exception.Message))")
                continue
            }
            $request = @{
                Stream = $stream
                Process = $process
                Target = $target
            }
            $requests.Add($request)
            $request.Stdout = $process.StandardOutput.ReadToEndAsync()
            $request.Stderr = $process.StandardError.ReadToEndAsync()
        }

        foreach ($request in $requests) {
            $process = $request.Process
            $process.WaitForExit()
            $values = $request.Stdout.GetAwaiter().GetResult().Trim() -split '\s+'
            $stderr = $request.Stderr.GetAwaiter().GetResult().Trim() -replace '\s+', ' '
            $stream = $request.Stream
            [double]$speed = 0

            # curl exit 28 can still report a measurement at the time limit.
            if ($process.ExitCode -ne 0 -and $process.ExitCode -ne 28) {
                $notes.Add("stream $stream curl exit $($process.ExitCode) $stderr".TrimEnd())
            } elseif ($values.Count -ne 2 -or
                -not [double]::TryParse($values[0], [System.Globalization.NumberStyles]::AllowDecimalPoint, $invariant, [ref]$speed)) {
                $notes.Add("stream $stream returned invalid curl metrics")
            } elseif ($speed -le 0) {
                $notes.Add("stream $stream returned zero speed")
            } elseif ($values[1] -notmatch '^2\d\d$' -or
                ($RunDirection -eq 'down' -and $values[1] -ne '206' -and
                    (-not $AllowFullBody -or $values[1] -ne '200'))) {
                $notes.Add("stream $stream returned unexpected HTTP status $($values[1])")
            } else {
                $request.Target.BytesPerSecond += $speed
            }
        }
    } finally {
        foreach ($request in $requests) {
            $process = $request.Process
            try {
                if (-not $process.HasExited) {
                    $process.Kill()
                    $process.WaitForExit()
                }
            } catch [System.InvalidOperationException] {
                if (-not $process.HasExited) { throw }
            } finally {
                $process.Dispose()
            }
        }
    }

    $totalMbps = 0.0
    $detail = foreach ($target in $activeTargets) {
        $targetMbps = $target.BytesPerSecond * 8 / 1000000
        $totalMbps += $targetMbps
        $name = $target.Uri.Host
        if (@($activeTargets | Where-Object { $_.Uri.Host -eq $name }).Count -gt 1) {
            $name = $target.Uri.AbsoluteUri
        }
        '{0} {1}' -f $name, $targetMbps.ToString('F2', $invariant)
    }
    $mbps = $null
    if ($notes.Count -eq 0) {
        $mbps = $totalMbps
    }
    [pscustomobject]@{ Mbps = $mbps; Note = $notes -join ' | '; Detail = '[' + ($detail -join ', ') + ']' }
}

$uploadPath = $null
try {
    if ('up' -in $directions) {
        $candidatePath = Join-Path $env:TEMP ('openwrt-bench-{0}.bin' -f [guid]::NewGuid())
        $uploadFile = [System.IO.File]::Open($candidatePath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
        $uploadPath = $candidatePath
        try {
            $uploadFile.SetLength(300000000L)
        } finally {
            $uploadFile.Dispose()
        }
    }

    $summary = foreach ($runDirection in $directions) {
        foreach ($count in $streamCounts) {
            $speeds = [System.Collections.Generic.List[double]]::new()
            for ($run = 1; $run -le $Repeat; $run++) {
                $timestamp = Get-Date -Format 'o'
                $result = Invoke-BenchRun -Count $count -RunDirection $runDirection -UploadPath $uploadPath -Urls $urlsByDirection[$runDirection]
                $mbpsText = ''
                if ($null -eq $result.Mbps) {
                    $outcome = "FAILED ($($result.Note))"
                } else {
                    $speeds.Add($result.Mbps)
                    $mbpsText = $result.Mbps.ToString('F2', $invariant)
                    $outcome = "$mbpsText Mb/s"
                }

                Write-Host "IPv$Family $runDirection $count stream(s), run $run/$Repeat - $outcome $($result.Detail)"
                if ($OutCsv) {
                    [pscustomobject][ordered]@{
                        timestamp = $timestamp
                        label = $Label
                        family = $Family
                        direction = $runDirection
                        streams = $count
                        repeat = $run
                        mbps = $mbpsText
                        note = $result.Note
                        detail = $result.Detail
                    } | Export-Csv -LiteralPath $OutCsv -Append -NoTypeInformation -Encoding UTF8
                }
            }

            $medianText = ''
            $maxText = ''
            if ($speeds.Count -gt 0) {
                $speeds.Sort()
                $lower = [int][math]::Floor(($speeds.Count - 1) / 2)
                $upper = [int][math]::Floor($speeds.Count / 2)
                $medianText = (($speeds[$lower] + $speeds[$upper]) / 2).ToString('F2', $invariant)
                $maxText = $speeds[$speeds.Count - 1].ToString('F2', $invariant)
            }
            [pscustomobject][ordered]@{
                Family = "IPv$Family"
                Direction = $runDirection
                Streams = $count
                Valid = "$($speeds.Count)/$Repeat"
                'Median (Mb/s)' = $medianText
                'Max (Mb/s)' = $maxText
            }
        }
    }
    $summary | Format-Table -AutoSize
} finally {
    if ($uploadPath) {
        [System.IO.File]::Delete($uploadPath)
    }
}
