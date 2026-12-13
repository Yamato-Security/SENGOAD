# Run locally on the IIS host under Windows PowerShell 5.1 or later.
function Read-AppcmdXml([string[]]$Arguments) {
    $appcmd = Join-Path $env:SystemRoot 'System32\inetsrv\appcmd.exe'
    $text = (& $appcmd @Arguments /xml) -join "`n"
    if ($LASTEXITCODE -ne 0) { throw "appcmd $($Arguments -join ' ') failed (exit $LASTEXITCODE)." }
    $xml = New-Object Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.LoadXml($text)
    return $xml
}

function Get-IisProbeRequest([string]$Binding, [string]$Marker, [bool]$UseStem) {
    # AppCmd includes the protocol, IP (possibly bracketed IPv6), port and host header.
    if ($Binding -notmatch '^http/(?<ip>\[[^\]]+\]|[^:]*):(?<port>\d+):(?<name>[^:]*)$') {
        throw "Cannot parse IIS HTTP binding '$Binding'."
    }
    $address = $Matches.ip.Trim('[]')
    $port = [int]$Matches.port
    $hostName = $Matches.name -replace '^\*\.', 'iis-check.'
    if ($address -in '*', '', '0.0.0.0') { $address = '127.0.0.1' }
    if ($address -eq '::') { $address = '::1' }
    $ip = [Net.IPAddress]::Parse($address)
    if (-not [Net.IPAddress]::IsLoopback($ip)) {
        $local = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            ForEach-Object { $_.GetIPProperties().UnicastAddresses.Address }
        if ($ip -notin $local) { throw "The IIS binding '$Binding' does not use a local IP address." }
    }

    # Connect to the local IP even for name-based bindings. Never follow a redirect off site.
    $uri = [UriBuilder]::new('http', $ip.ToString(), $port)
    # A stem-only configuration needs a unique path. No file is created.
    if ($UseStem) { $uri.Path = "/$Marker.html" }
    $uri.Query = $Marker
    $request = [Net.WebRequest]::CreateHttp($uri.Uri)
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Timeout = 15000
    $request.UserAgent = $Marker
    if ($hostName) {
        $request.Host = if ($port -eq 80) { $hostName } else { "$($hostName):$port" }
    }
    return $request
}

function Send-IisRequest($Request) {
    try { $response = $Request.GetResponse() }
    catch [Net.WebException] {
        # A 4xx or 5xx can also be logged. A connection error proves nothing about logging.
        $response = $_.Exception.Response
        if (-not $response) { throw "HTTP probe to $($Request.RequestUri) failed: $($_.Exception.Message)" }
    }
    try { return [int]$response.StatusCode } finally { $response.Dispose() }
}

function Get-IisLogFile([string]$Folder) {
    # HTTP.sys creates the site folder on the first write.
    if (Test-Path -LiteralPath $Folder -PathType Container -ErrorAction Stop) {
        Get-ChildItem -LiteralPath $Folder -File -Filter '*.log' -ErrorAction Stop
    }
}

function Get-W3CHeader($Stream, [long]$Offset, $Probe) {
    # An append normally has no header. Only look back when a new row contains
    # our nonce, and use the most recent declaration even after a field change.
    $buffer = [byte[]]::new(64KB)
    $suffix = ''
    while ($Offset -gt 0) {
        if ($Probe.Timer.Elapsed.TotalSeconds -ge $Probe.Timeout) {
            throw "Timed out locating the W3C #Fields header in $($Stream.Name)."
        }
        $size = [Math]::Min([long]$buffer.Length, $Offset)
        $Offset -= $size
        $Stream.Position = $Offset
        if ($Stream.Read($buffer, 0, $size) -ne $size) { throw 'IIS log changed while reading its header.' }
        $text = [Text.Encoding]::UTF8.GetString($buffer, 0, $size).TrimStart([char]0xFEFF) + $suffix
        $headers = [regex]::Matches($text, '(?im)^#Fields:[ \t]*([^\r\n]+)')
        if ($headers.Count -and ($Offset -eq 0 -or $headers[-1].Index -gt 0)) {
            return $headers[-1].Groups[1].Value.Trim() -split '\s+'
        }
        $suffix = $text.Substring(0, [Math]::Min($text.Length, 64KB))
    }
}

function Test-IisLogEntry($File, $Cursor, $Probe) {
    # Only Windows provides a stable creation time here. Unix may report the last write.
    $replaced = [Environment]::OSVersion.Platform -eq 'Win32NT' -and $File.CreationTimeUtc -ne $Cursor.Created
    if ($File.Length -lt $Cursor.Offset -or $replaced) {
        $Cursor.Offset = 0L
        $Cursor.Created = $File.CreationTimeUtc
        $Cursor.Fields = $null
    }
    if ($File.Length -eq $Cursor.Offset) { return $false }

    # Read only what was appended. Keep an incomplete line for the next poll.
    $stream = [IO.File]::Open($File.FullName, 'Open', 'Read', 'ReadWrite, Delete')
    try {
        $stream.Position = $Cursor.Offset
        $bytes = [byte[]]::new([Math]::Min(1MB, [long]($File.Length - $Cursor.Offset)))
        $count = $stream.Read($bytes, 0, $bytes.Length)
        if (-not $count) { return $false }
        $last = [Array]::LastIndexOf($bytes, [byte]10, $count - 1)
        if ($last -lt 0) {
            if ($count -eq 1MB) { throw "No W3C line break in 1 MiB of $($File.FullName)." }
            return $false
        }
        $text = [Text.Encoding]::UTF8.GetString($bytes, 0, $last + 1).TrimStart([char]0xFEFF)
        foreach ($line in $text -split '\r?\n') {
            if ($line -match '^#Fields:\s+(.+)$') {
                $Cursor.Fields = $Matches[1].Trim() -split '\s+'
                if ($Probe.Central -and 's-sitename' -notin $Cursor.Fields) {
                    $Probe.Reason = 'Central W3C log lacks s-sitename. Enable the SiteName field.'
                } elseif ('cs-uri-query' -notin $Cursor.Fields -and 'cs(User-Agent)' -notin $Cursor.Fields -and
                          -not ($Probe.UseStem -and 'cs-uri-stem' -in $Cursor.Fields)) {
                    $Probe.Reason = 'Active W3C #Fields header lacks a field carrying the probe marker.'
                }
                continue
            }
            if ($line.StartsWith('#') -or -not $line.Contains($Probe.Marker)) { continue }
            if (-not $Cursor.Fields) {
                $Cursor.Fields = @(Get-W3CHeader -Stream $stream -Offset $Cursor.Offset -Probe $Probe)
            }
            if (-not $Cursor.Fields) { $Probe.Reason = 'Missing W3C #Fields header.'; continue }
            $values = $line.Trim() -split '\s+'
            if ($values.Count -ne $Cursor.Fields.Count) { $Probe.Reason = 'Malformed W3C row.'; continue }
            $row = @{}
            for ($i = 0; $i -lt $values.Count; $i++) { $row[$Cursor.Fields[$i]] = $values[$i] }
            if ($Probe.Central -and -not $row['s-sitename']) {
                $Probe.Reason = 'Central W3C log lacks s-sitename. Enable the SiteName field.'
                continue
            }
            if ($row['s-sitename'] -and $row['s-sitename'] -notin $Probe.SiteNames) {
                $Probe.Reason = "Probe reached another site (s-sitename=$($row['s-sitename']))."
                continue
            }
            if ($row['cs-uri-query'] -ceq $Probe.Marker -or $row['cs(User-Agent)'] -ceq $Probe.Marker -or
                ($Probe.UseStem -and $row['cs-uri-stem'] -ceq "/$($Probe.Marker).html")) { return $true }
            $Probe.Reason = 'Marker not in a W3C request field.'
        }
        $Cursor.Offset += $last + 1
    } finally { $stream.Dispose() }
    return $false
}

function Invoke-IisLoggingCheck([int]$TimeoutSeconds = 90) {
    $ErrorActionPreference = 'Stop'
    $siteName = 'Default Web Site'
    $site = (Read-AppcmdXml @('list', 'site')).SelectSingleNode("//SITE[@SITE.NAME='$siteName']")
    if (-not $site) { return "$siteName does not exist. Skipping the IIS log check." }
    $binding = $site.GetAttribute('bindings') -split ',\s*' |
        Where-Object { $_ -like 'http/*' } | Select-Object -First 1
    if (-not $binding) { return "$siteName has no HTTP binding. Skipping the IIS log check." }
    if ($site.GetAttribute('state') -ne 'Started') { throw "$siteName is $($site.GetAttribute('state')). Start it before checking logging." }

    $siteId = $site.GetAttribute('SITE.ID')
    if ($siteId -notmatch '^\d+$') { throw "Missing IIS site ID for $siteName." }
    $settings = (Read-AppcmdXml @('list', 'config', '-section:system.applicationHost/log', '/config:*')).SelectSingleNode('//*[@centralLogFileMode]')
    $mode = $settings.GetAttribute('centralLogFileMode')
    if ($mode -eq 'CentralW3C') {
        $log = $settings.SelectSingleNode('centralW3CLogFile')
        $subfolder = 'W3SVC'
    } elseif ($mode -eq 'Site') {
        # /config:* includes schema defaults. Overlay only explicitly configured site attributes.
        $sites = @('list', 'config', '-section:system.applicationHost/sites')
        $log = (Read-AppcmdXml ($sites + '/config:*')).SelectSingleNode('//siteDefaults/logFile')
        $overrides = (Read-AppcmdXml $sites).SelectSingleNode("//site[@name='$siteName']/logFile")
        if ($overrides) {
            foreach ($attr in $overrides.Attributes) { $log.SetAttribute($attr.Name, $attr.Value) }
        }
        if ($log.GetAttribute('logFormat') -ne 'W3C') { throw "$siteName does not use W3C file logging." }
        if ($log.HasAttribute('logTargetW3C') -and $log.GetAttribute('logTargetW3C') -notmatch 'File') {
            throw "Enable the File target for W3C logging on $siteName."
        }
        $subfolder = "W3SVC$siteId"
    } else { throw "Cannot verify W3C text logs with centralLogFileMode=$mode." }

    if ($log.GetAttribute('enabled') -eq 'false') { throw "W3C logging is disabled (enabled=false, mode=$mode)." }
    $folder = Join-Path ([Environment]::ExpandEnvironmentVariables($log.GetAttribute('directory'))) $subfolder
    $flags = $log.GetAttribute('logExtFileFlags') -split '[,\s]+'
    if ($mode -eq 'CentralW3C' -and 'SiteName' -notin $flags) {
        throw 'Cannot identify the site in central W3C logs. Enable SiteName (s-sitename).'
    }
    $useStem = 'UriQuery' -notin $flags -and 'UserAgent' -notin $flags
    if ($useStem -and 'UriStem' -notin $flags) {
        throw 'Cannot identify the probe in W3C logs. Enable UriQuery, UserAgent or UriStem.'
    }

    $http = (Read-AppcmdXml @('list', 'config', "$siteName/", '-section:system.webServer/httpLogging', '/config:*')).SelectSingleNode('//*[@dontLog]')
    if ($http.GetAttribute('dontLog') -eq 'true') { throw "HTTP logging disabled on $siteName (dontLog=true)." }
    $policy = $http.GetAttribute('selectiveLogging')
    $probe = @{
        Marker = 'sengoad-logcheck-' + [guid]::NewGuid().ToString('N')
        Central = $mode -eq 'CentralW3C'
        SiteNames = @("W3SVC$siteId", $siteId, $siteName.Replace(' ', '+'), $siteName.Replace(' ', '%20'))
        UseStem = $useStem
        Reason = 'No matching W3C request row.'
    }

    $request = Get-IisProbeRequest -Binding $binding -Marker $probe.Marker -UseStem $useStem
    $cursors = @{}
    foreach ($file in Get-IisLogFile $folder) {
        $cursors[$file.FullName] = @{ Offset = $file.Length; Created = $file.CreationTimeUtc }
    }
    $status = Send-IisRequest $request
    if (($policy -eq 'LogSuccessful' -and $status -ge 400) -or ($policy -eq 'LogError' -and $status -lt 400)) {
        throw "HTTP $status for $binding is excluded by selectiveLogging=$policy. Check the logging policy or enable a different probe field."
    }

    # A failed flush does not prove a logging failure. Allow a normal buffered write to arrive.
    $flush = 'ok'
    try {
        $null = netsh.exe http flush logbuffer
        if ($LASTEXITCODE -ne 0) { $flush = "exit $LASTEXITCODE" }
    } catch { $flush = $_.Exception.Message }
    if ($flush -ne 'ok') { Write-Warning "netsh http flush logbuffer failed ($flush). Waiting for the ordinary flush." }

    $probe.Timer = [Diagnostics.Stopwatch]::StartNew()
    $probe.Timeout = $TimeoutSeconds
    do {
        foreach ($file in Get-IisLogFile $folder) {
            if (-not $cursors.ContainsKey($file.FullName)) {
                $cursors[$file.FullName] = @{ Offset = 0L; Created = $file.CreationTimeUtc }
            }
            $cursor = $cursors[$file.FullName]
            try {
                # Drain a burst of new data without sleeping between 1 MiB blocks.
                do {
                    $before = $cursor.Offset
                    if (Test-IisLogEntry -File $file -Cursor $cursor -Probe $probe) {
                        return "IIS logged the test request for $siteName (HTTP $status) in $($file.FullName)."
                    }
                } while ($cursor.Offset -gt $before -and $cursor.Offset -lt $file.Length -and
                         $probe.Timer.Elapsed.TotalSeconds -lt $TimeoutSeconds)
            } catch [IO.FileNotFoundException] { continue } # Rotation between enumeration and open.
        }
        $remaining = $TimeoutSeconds * 1000 - $probe.Timer.ElapsedMilliseconds
        if ($remaining -le 0) { break }
        Start-Sleep -Milliseconds ([Math]::Min(3000, $remaining))
    } while ($true)

    $modules = Read-AppcmdXml @('list', 'config', "$siteName/", '-section:system.webServer/modules', '/config:*')
    $active = [bool]$modules.SelectSingleNode("//add[@name='HttpLoggingModule']")
    throw ("Cannot verify W3C request logging for $siteName. $($probe.Reason) " +
        "Binding=$binding, HTTP $status, HttpLoggingModule active=$active, selectiveLogging=$policy, " +
        "mode=$mode, fields=$($flags -join ','), folder=$folder, flush=$flush.")
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-IisLoggingCheck }
