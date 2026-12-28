param(
    [ValidateSet('Token', 'Account', 'Ngate', 'NgateRead', 'NgateWrite', 'Allow', 'Setup', 'Check', 'Run', 'OpenChrome', 'OpenNgate')]
    [string]$Action = 'Run',
    [ValidatePattern('^[a-zA-Z0-9_-]{1,32}$')]
    [string]$Alias,
    [ValidatePattern('^[1-9][0-9]{0,15}$')]
    [string]$TelegramId
)

$ErrorActionPreference = 'Stop'
$configDir = Join-Path $env:LOCALAPPDATA 'InnaTelegram'
if ($env:INNA_CONFIG_DIR) { $configDir = $env:INNA_CONFIG_DIR }
$tokenPath = Join-Path $configDir 'token.dpapi'
$ngatePasswordPath = Join-Path $configDir 'ngate.dpapi'
$ngateCredentialsPath = Join-Path $configDir 'ngate-credentials.dpapi'
$portableNode = Join-Path $PSScriptRoot 'runtime\node.exe'
$nodeExecutable = if (Test-Path -LiteralPath $portableNode -PathType Leaf) { $portableNode } else { 'node' }
New-Item -ItemType Directory -Path $configDir -Force | Out-Null
Add-Type -AssemblyName System.Security

function Read-ProtectedValue([string]$Value) {
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect(
        [Convert]::FromBase64String($Value), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    try { return [Text.Encoding]::UTF8.GetString($bytes) }
    finally { [Array]::Clear($bytes, 0, $bytes.Length) }
}

function Protect-LocalValue([Security.SecureString]$Value) {
    $plain = [pscredential]::new('local', $Value).GetNetworkCredential().Password
    $bytes = [Text.Encoding]::UTF8.GetBytes($plain)
    try {
        $encrypted = [Security.Cryptography.ProtectedData]::Protect(
            $bytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        return [Convert]::ToBase64String($encrypted)
    } finally {
        [Array]::Clear($bytes, 0, $bytes.Length)
    }
}

function Show-SetupDialog([string]$Title, [string[]]$Labels, [int]$SecretIndex, [string]$ButtonText) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = [Windows.Forms.Form]::new()
    $form.Text = $Title
    $buttonTop = 12 + 55 * $Labels.Count
    $form.ClientSize = [Drawing.Size]::new(520, $buttonTop + 43)
    $form.StartPosition = 'CenterScreen'
    $form.TopMost = $true
    $inputs = @(for ($i = 0; $i -lt $Labels.Count; $i++) {
        $top = 12 + 55 * $i
        $label = [Windows.Forms.Label]::new()
        $label.Text = $Labels[$i]
        $label.SetBounds(12, $top, 496, 20)
        $inputBox = [Windows.Forms.TextBox]::new()
        $inputBox.UseSystemPasswordChar = ($i -eq $SecretIndex)
        $inputBox.SetBounds(12, $top + 23, 496, 24)
        $form.Controls.Add($label)
        $form.Controls.Add($inputBox)
        $inputBox
    })
    $button = [Windows.Forms.Button]::new()
    $button.Text = $ButtonText
    $button.DialogResult = 'OK'
    $button.SetBounds(388, $buttonTop, 120, 29)
    $form.Controls.Add($button)
    $form.AcceptButton = $button
    $form.ActiveControl = $inputs[0]
    try {
        if ($form.ShowDialog() -eq 'OK') {
            return ,@($inputs | ForEach-Object { $_.Text })
        }
    } finally {
        foreach ($field in $inputs) { $field.Clear() }
        $form.Dispose()
    }
}

function Protect-SetupSecret([string]$Value) {
    $secure = [Security.SecureString]::new()
    try {
        foreach ($character in $Value.ToCharArray()) { $secure.AppendChar($character) }
        return Protect-LocalValue $secure
    } finally {
        $secure.Dispose()
    }
}

function Read-NgateCredentials {
    if (Test-Path -LiteralPath $ngateCredentialsPath) {
        return (Read-ProtectedValue (Get-Content -Raw -LiteralPath $ngateCredentialsPath).Trim() | ConvertFrom-Json)
    }
    if (Test-Path -LiteralPath $ngatePasswordPath) {
        return @{ login = ''; password = (Read-ProtectedValue (Get-Content -Raw -LiteralPath $ngatePasswordPath).Trim()) }
    }
    return $null
}

function Save-NgateCredentials([string]$Login, [string]$Password) {
    $Login = $Login.Trim()
    if (!$Login -or !$Password.Length -or $Login.Length -gt 256 -or $Password.Length -gt 1024) {
        throw 'Введите корректный логин и пароль NGate.'
    }
    $json = @{ login = $Login; password = $Password } | ConvertTo-Json -Compress
    $encrypted = Protect-SetupSecret $json
    $temporary = $ngateCredentialsPath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    $backup = $temporary + '.bak'
    try {
        [IO.File]::WriteAllText($temporary, $encrypted)
        if ([IO.File]::Exists($ngateCredentialsPath)) {
            [IO.File]::Replace($temporary, $ngateCredentialsPath, $backup)
        } else {
            [IO.File]::Move($temporary, $ngateCredentialsPath)
        }
    } finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
        if ([IO.File]::Exists($backup)) { [IO.File]::Delete($backup) }
    }
}

switch ($Action) {
    'OpenChrome' {
        & $nodeExecutable (Join-Path $PSScriptRoot 'desktop.mjs')
        if ($LASTEXITCODE) { exit $LASTEXITCODE }
        return
    }
    'OpenNgate' {
        $client = Join-Path $env:ProgramFiles 'Crypto Pro\NGate\ngateclient.exe'
        if (!(Test-Path -LiteralPath $client -PathType Leaf)) {
            throw 'Клиент КриптоПро NGate не установлен в стандартной папке.'
        }
        Start-Process -FilePath $client
        return
    }
    'Token' {
        while ($true) {
            $fields = Show-SetupDialog 'Настройка Telegram' @('Вставь токен бота из BotFather.') 0 'Сохранить'
            if ($null -eq $fields) { return }
            $plain = $fields[0].Trim()
            if ($plain -notmatch '^[0-9]+:[a-zA-Z0-9_-]+$') {
                [void][Windows.Forms.MessageBox]::Show('Paste the token string from BotFather, including the colon.', 'Invalid token')
                continue
            }
            try {
                $reply = Invoke-RestMethod -Method Post -Uri "https://api.telegram.org/bot$plain/getMe" -TimeoutSec 15
                if (!$reply.ok -or !$reply.result.is_bot) { throw 'Bot token rejected.' }
            } catch {
                [void][Windows.Forms.MessageBox]::Show('Telegram could not validate the token. Check the token and network connection.', 'Token verification failed')
                continue
            }
            Set-Content -LiteralPath $tokenPath -Value (Protect-SetupSecret $plain)
            [void][Windows.Forms.MessageBox]::Show(('Saved token for @{0}' -f $reply.result.username), 'Token saved')
            return
        }
    }
    'Account' {
        if (!$Alias) { throw 'Specify -Alias.' }
        $fields = Show-SetupDialog "Учётная запись админки — $Alias" @('Логин админки', 'Пароль админки') 1 'Сохранить'
        if ($null -eq $fields) { return }
        $login = $fields[0].Trim()
        if (!$login -or !$fields[1].Length) {
            [void][Windows.Forms.MessageBox]::Show('Enter both the login and password.', 'Account was not saved')
            return
        }
        @{ alias = $Alias; login = $login; password = (Protect-SetupSecret $fields[1]) } |
            ConvertTo-Json -Compress | Set-Content -Encoding UTF8 -LiteralPath (Join-Path $configDir "account-$Alias.json")
        [void][Windows.Forms.MessageBox]::Show(('Saved account {0}' -f $Alias), 'Account saved')
        return
    }
    'Ngate' {
        $fields = Show-SetupDialog 'КриптоПро NGate' @('Логин КриптоПро NGate', 'Пароль КриптоПро NGate') 1 'Сохранить'
        if ($null -eq $fields) { return }
        Save-NgateCredentials $fields[0] $fields[1]
        [void][Windows.Forms.MessageBox]::Show('Данные NGate сохранены.','Настройки NGate')
        return
    }
    'NgateRead' {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $credentials = Read-NgateCredentials
        if ($null -eq $credentials) { 'null' }
        else { ConvertTo-Json -InputObject $credentials -Compress }
        return
    }
    'NgateWrite' {
        [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
        $credentials = [Console]::In.ReadToEnd() | ConvertFrom-Json
        Save-NgateCredentials $credentials.login $credentials.password
        'NGate credentials saved'
        return
    }
    'Allow' {
        if (!$TelegramId -or !$Alias) { throw 'Specify -TelegramId and -Alias.' }
        $accessPath = Join-Path $configDir "access-$TelegramId.json"
        $aliases = @($Alias.ToLowerInvariant())
        if (Test-Path -LiteralPath $accessPath) {
            $aliases = @($aliases + @(Get-Content -Raw -LiteralPath $accessPath | ConvertFrom-Json) | Sort-Object -Unique)
        }
        ConvertTo-Json -InputObject $aliases -Compress | Set-Content -Encoding UTF8 -LiteralPath $accessPath
        Write-Host 'Telegram access saved.'
        return
    }
}

$bundledConnectScript = Join-Path $PSScriptRoot 'Connect-NGate.ps1'
if ($Action -eq 'Setup' -or ($Action -eq 'Run' -and (Test-Path -LiteralPath $bundledConnectScript -PathType Leaf))) {
    $force = $Action -eq 'Setup'
    if ($force -or !(Test-Path -LiteralPath $tokenPath)) { & $PSCommandPath -Action Token }
    if (!(Test-Path -LiteralPath $tokenPath)) { return }
    $mainAccount = Join-Path $configDir 'account-main.json'
    if ($force -or !(Test-Path -LiteralPath $mainAccount)) { & $PSCommandPath -Action Account -Alias main }
    if (!(Test-Path -LiteralPath $mainAccount)) { return }
    if ($force -or (!(Test-Path -LiteralPath $ngateCredentialsPath) -and !(Test-Path -LiteralPath $ngatePasswordPath))) {
        & $PSCommandPath -Action Ngate
    }
    if (!(Test-Path -LiteralPath $ngateCredentialsPath) -and !(Test-Path -LiteralPath $ngatePasswordPath)) { return }
    $access = @(Get-ChildItem -LiteralPath $configDir -Filter 'access-*.json' -File | Where-Object {
        (Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json) -contains 'main'
    })
    if ($force -or !$access.Count) {
        $ids = Show-SetupDialog 'Доступ к Telegram-боту' @('Числовые Telegram ID разрешённых пользователей через запятую') -1 'Разрешить'
        if ($null -eq $ids) { return }
        $users = @($ids[0].Split(',') | ForEach-Object { $_.Trim() })
        if (!$users.Count -or @($users | Where-Object { $_ -notmatch '^[1-9][0-9]{0,15}$' }).Count) {
            throw 'Введи хотя бы один числовой Telegram ID.'
        }
        foreach ($id in $users) { & $PSCommandPath -Action Allow -TelegramId $id -Alias main }
    }
    if ($Action -eq 'Setup') { return }
}

if (!(Test-Path -LiteralPath $tokenPath)) { throw 'Set the bot token with -Action Token first.' }
$tokenValue = Read-ProtectedValue (Get-Content -Raw -LiteralPath $tokenPath).Trim()
$accounts = @()
if ($Action -eq 'Run') {
    $accounts = @(Get-ChildItem -LiteralPath $configDir -Filter 'account-*.json' -File | ForEach-Object {
        $saved = Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json
        @{ alias = $saved.alias; login = $saved.login; password = (Read-ProtectedValue $saved.password) }
    })
}

$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
if ($env:INNA_CONFIG_DIR -and !$env:INNA_CHROME_PROFILE) { $env:INNA_CHROME_PROFILE = Join-Path $configDir 'Chrome' }
$lock = $null
$acquired = $false
try {
    if ($Action -eq 'Run') {
        $lock = [Threading.Mutex]::new($false, 'Local\InnaTelegramBot')
        try { $acquired = $lock.WaitOne(0) } catch [Threading.AbandonedMutexException] { $acquired = $true }
        if (!$acquired) { throw 'Telegram-бот уже запущен в этом сеансе Windows.' }
    }
    @{ token = $tokenValue; accounts = $accounts; configDir = $configDir; check = ($Action -eq 'Check') } |
        ConvertTo-Json -Depth 5 -Compress | & $nodeExecutable (Join-Path $PSScriptRoot 'bot.mjs')
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
} finally {
    if ($acquired) { $lock.ReleaseMutex() }
    if ($lock) { $lock.Dispose() }
}
