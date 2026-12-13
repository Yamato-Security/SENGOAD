# Run with powershell -NoProfile -File scripts/test-iis-logging.ps1 (or pwsh).
# Mock IIS and transport only. Exercise the real request builder, folders, files and W3C parser.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../ansible/roles/iis/files/Verify-IisRequestLogging.ps1')

function Read-AppcmdXml([string[]]$Arguments) {
    $command = $Arguments -join ' '
    if ($command -eq 'list site') {
        if ($case -eq 'missing site') { return [xml]'<appcmd/>' }
        $state = if ($case -like 'stopped*') { 'Stopped' } else { 'Started' }
        return [xml]"<appcmd><SITE SITE.NAME='Default Web Site' SITE.ID='7' bindings='$binding' state='$state'/></appcmd>"
    }
    $root = [Security.SecurityElement]::Escape($dir)
    switch -Wildcard ($command) {
        '*applicationHost/log*' {
            return [xml]"<log centralLogFileMode='$mode'><centralW3CLogFile directory='$root' logExtFileFlags='$flags'/></log>"
        }
        '*applicationHost/sites*' {
            return [xml]"<sites><siteDefaults><logFile directory='$root' enabled='true' logFormat='W3C' logExtFileFlags='$flags'/></siteDefaults><site name='Default Web Site'><logFile $overrides/></site></sites>"
        }
        'list config Default Web Site/ -section:system.webServer/httpLogging /config:*' {
            $disabled = ($case -eq 'dontLog').ToString().ToLowerInvariant()
            return [xml]"<httpLogging dontLog='$disabled' selectiveLogging='$policy'/>"
        }
        'list config Default Web Site/ -section:system.webServer/modules /config:*' {
            if ($case -eq 'module absent') { return [xml]'<modules/>' }
            return [xml]'<modules><add name="HttpLoggingModule"/></modules>'
        }
        default { throw "Unexpected AppCmd invocation: $command" }
    }
}

function netsh.exe {
    if ("$args" -ne 'http flush logbuffer') { throw 'Unexpected netsh command' }
    $script:LASTEXITCODE = if ($case -like 'flush failure*') { 1 } else { 0 }
}

function Send-IisRequest($Request) {
    $uri = $Request.RequestUri
    $token = $uri.Query.TrimStart('?')
    if ($Request.Proxy -or $Request.AllowAutoRedirect -or -not $uri.IsLoopback -or
        $token -notmatch '^sengoad-logcheck-[a-f0-9]{32}$' -or $Request.UserAgent -cne $token) {
        throw 'Unexpected request settings'
    }
    $path = if ($mode -eq 'CentralW3C') { Join-Path $dir 'W3SVC/u_ex260101.log' } else { $logPath }
    $header = 'date time cs-uri-stem cs-uri-query sc-status'
    $row = "2026-01-01 00:00:00 / $token 200"
    switch ($case) {
        'IPv6 with host' {
            if ($uri.Host -ne '[::1]' -or $uri.Port -ne 8090 -or $Request.Host -ne 'web.example.invalid:8090') {
                throw 'Wrong endpoint or Host header'
            }
        }
        'user agent only' { $header = 'cs(User-Agent) sc-status'; $row = "$token 200" }
        'stem only' {
            if ($uri.AbsolutePath -ne "/$token.html") { throw 'Missing URI marker' }
            $header = 'cs-uri-stem sc-status'; $row = "$($uri.AbsolutePath) 404"
        }
        'wrong folder' { $path = Join-Path $dir 'W3SVC8/u_ex260101.log' }
        'missing active field' { $header = 'date time sc-status'; $row = '2026-01-01 00:00:00 200' }
        'comment' { $row = "#Note: $token" }
        'partial marker' { $row = "2026-01-01 00:00:00 / $token-extra 200" }
        'wrong field' { $header = 'date time cs-uri-stem cs(Referer) sc-status' }
        'plain text' { $header = $null; $row = "diagnostic $token" }
        'truncated row' { $row = "2026-01-01 00:00:00 / $token" }
        'central missing site' { }
        'central wrong site' { $header += ' s-sitename'; $row += ' W3SVC8' }
        'central' { $header += ' s-sitename'; $row += ' W3SVC7' }
        'central by name' { $header += ' s-sitename'; $row += ' Default+Web+Site' }
        'append' { $header = $null }
        'truncate' { [IO.File]::WriteAllText($logPath, '') }
        'burst' { $row = ("2026-01-01 00:00:00 / - 200`r`n" * 40000) + $row }
        'module absent' { return 200 }
        'rotate' { $path = Join-Path $dir 'W3SVC7/u_ex260102.log' }
        'site override' { $path = Join-Path $dir 'custom/W3SVC7/u_ex260101.log' }
        'no write' { return 200 }
        'flush failure no write' { return 200 }
        'filtered' { return 200 }
    }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $text = if ($header) { "#Fields: $header`r`n" } else { '' }
    [IO.File]::AppendAllText($path, "$text$row`r`n")
    if ($case -eq 'stem only') { return 404 }
    return 200
}

$success = 'IIS logged the test request'
$cases = [ordered]@{
    'stock' = $success
    'IPv6 with host' = $success
    'user agent only' = $success
    'stem only' = $success
    'no marker fields' = 'Enable UriQuery'
    'wrong folder' = 'No matching W3C'
    'missing active field' = 'Active W3C #Fields header'
    'comment' = 'No matching W3C'
    'partial marker' = 'Marker not in a W3C request field'
    'wrong field' = 'Marker not in a W3C request field'
    'plain text' = 'Missing W3C #Fields'
    'truncated row' = 'Malformed W3C row'
    'central' = $success
    'central by name' = $success
    'central wrong site' = 'another site'
    'central missing site' = 'lacks s-sitename'
    'central no site field' = 'Enable SiteName'
    'append' = $success
    'rotate' = $success
    'truncate' = $success
    'burst' = $success
    'module absent' = 'HttpLoggingModule active=False'
    'dontLog' = 'dontLog=true'
    'ETW only' = 'Enable the File target'
    'non-W3C' = 'does not use W3C file logging'
    'central binary' = 'centralLogFileMode=CentralBinary'
    'site override' = $success
    'disabled' = 'enabled=false'
    'filtered' = 'selectiveLogging=LogError'
    'no write' = 'No matching W3C'
    'flush failure no write' = 'flush=exit 1'
    'flush failure with write' = $success
    'missing site' = 'Skipping'
    'stopped HTTPS only' = 'Skipping'
    'stopped HTTP' = 'is Stopped'
}

foreach ($case in $cases.Keys) {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('iis-log-check-' + [guid]::NewGuid().ToString('N'))
    $logPath = Join-Path $dir 'W3SVC7/u_ex260101.log'
    $mode = if ($case -like 'central*') { 'CentralW3C' } else { 'Site' }
    $binding = 'http/*:80:'
    $policy = 'LogAll'
    $flags = 'Date,Time,UriStem,UriQuery,HttpStatus,SiteName'
    $overrides = ''
    [void][IO.Directory]::CreateDirectory((Join-Path $dir 'W3SVC7'))
    try {
        switch ($case) {
            'IPv6 with host' { $binding = 'https/*:443:,http/[::1]:8090:web.example.invalid' }
            'user agent only' { $flags = 'UserAgent,HttpStatus' }
            'stem only' { $flags = 'UriStem,HttpStatus' }
            'no marker fields' { $flags = 'Date,Time' }
            'central no site field' { $flags = 'UriQuery' }
            'disabled' { $overrides = "enabled='false'" }
            'ETW only' { $overrides = "logTargetW3C='ETW'" }
            'non-W3C' { $overrides = "logFormat='IIS'" }
            'central binary' { $mode = 'CentralBinary' }
            'truncate' { [IO.File]::WriteAllText($logPath, ('x' * 4096)) }
            'filtered' { $policy = 'LogError' }
            'site override' { $overrides = "directory='$([Security.SecurityElement]::Escape($dir))/custom'" }
            'stopped HTTPS only' { $binding = 'https/*:443:' }
            'append' {
                [IO.File]::WriteAllText($logPath, "#Fields: date time`r`n#Fields: date time cs-uri-stem cs-uri-query sc-status`r`n" +
                    ("2026-01-01 00:00:00 / - 200`r`n" * 40000))
                foreach ($n in 1..21) { [IO.File]::WriteAllText((Join-Path $dir "W3SVC7/other$n.log"), 'other') }
            }
            'rotate' { [IO.File]::WriteAllText($logPath, "#Fields: date time`r`n") }
        }
        $expected = $cases[$case]
        $failed = $false
        $timeout = if ($case -in 'append', 'burst') { 5 } else { 0 }
        try { $message = Invoke-IisLoggingCheck -TimeoutSeconds $timeout }
        catch { $failed = $true; $message = $_.Exception.Message }
        if ($failed -ne ($expected -notin $success, 'Skipping') -or "$message" -notlike "*$expected*") {
            throw "Case '$case' expected '$expected', got '$message'."
        }
        Write-Output "PASS $case"
    } finally { Remove-Item -LiteralPath $dir -Force -Recurse }
}
