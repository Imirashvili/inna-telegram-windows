param(
    [Parameter(Mandatory)][string]$Profile,
    [Parameter(Mandatory)][int]$Port
)

$ErrorActionPreference = 'Stop'
$profileArgument = '(?:^|\s)"?--user-data-dir="?' + [regex]::Escape($Profile) + '"?(?=\s|$)'
$portArgument = '(?:^|\s)"?--remote-debugging-port=' + $Port + '"?(?=\s|$)'
$owned = @(Get-CimInstance Win32_Process -Filter "Name = 'chrome.exe'" | Where-Object {
    $_.CommandLine -match $profileArgument -and $_.CommandLine -match $portArgument -and
    $_.CommandLine -notmatch '(?:^|\s)--type='
})

foreach ($process in $owned) {
    Stop-Process -Id $process.ProcessId -ErrorAction SilentlyContinue
    Wait-Process -Id $process.ProcessId -Timeout 5 -ErrorAction SilentlyContinue
}
@{ restarted = ($owned.Count -gt 0) } | ConvertTo-Json -Compress
