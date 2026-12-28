$ErrorActionPreference = 'Stop'

$adapters = @(Get-NetAdapter -IncludeHidden | Where-Object InterfaceDescription -Like 'CP-TAP-Windows Adapter*')
if (!$adapters.Count) {
    '{"state":"adapter-missing"}'
    return
}

$active = @($adapters | Where-Object Status -EQ 'Up')
if (!$active.Count) {
    '{"state":"disconnected"}'
    return
}

'{"state":"connected"}'
