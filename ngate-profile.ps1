function Get-NgateCorporateProfile {
    param([string]$Root = 'HKCU:\Software\Crypto Pro\NGateClient\connections')

    if (!(Test-Path -LiteralPath $Root)) { return }
    Get-ChildItem -LiteralPath $Root | Where-Object {
        $uri = $null
        [uri]::TryCreate([string]$_.GetValue('url', ''), [UriKind]::Absolute, [ref]$uri) -and
            $uri.Scheme -eq 'https' -and $uri.Host -eq 'vpn-k.mos.ru'
    }
}

function Set-NgateUsername {
    param([Parameter(Mandatory)][string]$Login, [Parameter(Mandatory)][string]$Executable)

    $profiles = @(Get-NgateCorporateProfile)
    if ($profiles.Count -ne 1) { return 'profile-missing' }
    if ([string]$profiles[0].GetValue('username', '') -ceq $Login) { return 'ready' }

    $active = @(Get-NetAdapter -IncludeHidden | Where-Object {
        $_.InterfaceDescription -like 'CP-TAP-Windows Adapter*' -and $_.Status -eq 'Up'
    })
    if ($active.Count) { return 'disconnect-required' }

    # NGate keeps the remembered username in memory while its GUI is running.
    # Restart only this user's disconnected NGate client before updating the profile.
    $sessionId = (Get-Process -Id $PID).SessionId
    $clients = @(Get-Process -Name ngateclient -ErrorAction SilentlyContinue | Where-Object {
        $_.SessionId -eq $sessionId -and $_.Path -eq $Executable
    })
    foreach ($client in $clients) {
        Stop-Process -Id $client.Id -ErrorAction Stop
        Wait-Process -Id $client.Id -Timeout 5 -ErrorAction SilentlyContinue
        if (Get-Process -Id $client.Id -ErrorAction SilentlyContinue) { throw 'NGate client did not stop.' }
    }

    $profiles = @(Get-NgateCorporateProfile)
    if ($profiles.Count -ne 1) { return 'profile-missing' }
    $profilePath = $profiles[0].PSPath
    Set-ItemProperty -LiteralPath $profilePath -Name username -Value $Login -ErrorAction Stop
    if ((Get-ItemProperty -LiteralPath $profilePath -Name username).username -cne $Login) {
        throw 'NGate username could not be saved.'
    }
    return 'ready'
}
