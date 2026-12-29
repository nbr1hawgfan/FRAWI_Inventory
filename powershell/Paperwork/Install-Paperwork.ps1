#Requires -Version 5.1
# Sets up Franklin's load paperwork on APP02. Started by Install-on-APP02.cmd. Safe to run again.
$ErrorActionPreference = 'Stop'
$Target = 'C:\LWHCompanion\FranklinPaperwork'; $Common = 'C:\LWHCompanion\Common\LWHCommon.ps1'; $Start = '2026-01-01'
$Name5 = '~~~ 5th Street Paperwork'; $TaskName = 'LWH - Franklin Paperwork Copy'; $TaskPath = '\LWH\'
try {
    Write-Host "`nFranklin paperwork - setup on $env:COMPUTERNAME as $env:USERDOMAIN\$env:USERNAME`n"
    if ($env:COMPUTERNAME -ne 'APP02') { throw 'Run this on APP02, not on your PC.' }
    if (-not (Test-Path -LiteralPath $Common)) { throw "$Common was not found. The other LWH jobs use it, so it should be here." }
    . $Common; $null = Get-LWHSupabaseKey
    Write-Host 'Supabase key: OK'

    New-Item -ItemType Directory -Path $Target -Force | Out-Null
    $here = Split-Path -Parent $MyInvocation.MyCommand.Path
    if ($here.TrimEnd('\') -ine $Target) {
        foreach ($f in 'Sync-Paperwork.ps1', 'Load-FranklinHistory.ps1') { Copy-Item -LiteralPath (Join-Path $here $f) -Destination $Target -Force }
    }

    # The CFMOTO signed BOL job already knows the real path behind S:, so use the folder next to its own
    $settings = Join-Path $Target 'settings.json'; $folder = $null
    if (Test-Path -LiteralPath $settings) { $folder = [string](Get-Content -LiteralPath $settings -Raw | ConvertFrom-Json).scanFolder }
    if (-not $folder) {
        $bol = 'C:\LWHCompanion\SignedBols\settings.json'
        if (Test-Path -LiteralPath $bol) {
            $cf = [string]@((Get-Content -LiteralPath $bol -Raw | ConvertFrom-Json).scanFolders)[0]
            if ($cf) { $folder = $cf.TrimEnd('\').Substring(0, $cf.TrimEnd('\').LastIndexOf('\') + 1) + $Name5 }
        }
    }
    while (-not $folder -or -not (Test-Path -LiteralPath $folder)) {
        if ($folder) { Write-Host "Can't open: $folder" -ForegroundColor Yellow }
        $share = (Read-Host 'Type the network path behind S:  (example \\FS01\Scans)').Trim().Trim('"')
        if ($share -notmatch '^\\\\[^\\]+\\[^\\]+') { Write-Host 'It has to start with \\' -ForegroundColor Yellow; $folder = $null; continue }
        $folder = $share.TrimEnd('\') + "\billing\~~Warehouse Scan Folders\$Name5"
    }
    Write-Host "Scan folder: $folder"
    @{ supabaseUrl = 'https://tjivcqxnkftujceumdtx.supabase.co'; customer = 'FRAWI'; common = $Common; days = 45; start = $Start; scanFolder = $folder } |
        ConvertTo-Json | Set-Content -LiteralPath $settings -Encoding UTF8

    Write-Host "`nStep 1 of 3: Franklin loads back to January 1 (reads BirdsEye, a few minutes)..."
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Target 'Load-FranklinHistory.ps1') -From $Start
    $loadsOk = $LASTEXITCODE -eq 0
    if (-not $loadsOk) { Write-Host 'The older loads did not come over. The paperwork copy still gets set up; send Claude a picture of the ERROR line.' -ForegroundColor Yellow }

    Write-Host "`nStep 2 of 3: checking the scan folder (nothing is copied yet)..."
    $sync = Join-Path $Target 'Sync-Paperwork.ps1'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sync -Check
    if ($LASTEXITCODE -ne 0) { throw 'The check did not work. Send Claude a picture of this window.' }

    Write-Host "`nStep 3 of 3: scheduling the copy..."
    $me = "$env:USERDOMAIN\$env:USERNAME"
    $cred = Get-Credential -UserName $me -Message "Windows password for $me (so the job runs while you're signed out)"
    if (-not $cred) { throw 'No password was given, so the job was not scheduled.' }
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$sync`""
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddMinutes(3) -RepetitionInterval (New-TimeSpan -Minutes 10) -RepetitionDuration (New-TimeSpan -Days 3650)
    $set = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
    Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Action $action -Trigger $trigger -Settings $set `
        -User $cred.UserName -Password $cred.GetNetworkCredential().Password -RunLevel Limited -Force -ErrorAction Stop | Out-Null
    $t = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
    Write-Host "`nScheduled: every 10 minutes, signed in or not. State: $($t.State)" -ForegroundColor Green
    Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath
    Write-Host 'The first copy (since January 1, about 1.5 GB) is running now. You can close this window.'
    Write-Host "Progress: $Target\paperwork.log"
    if (-not $loadsOk) { Write-Host "`nReminder: step 1 had an ERROR. Send Claude a picture of it." -ForegroundColor Yellow }
} catch { Write-Host "`nSTOPPED: $($_.Exception.Message)" -ForegroundColor Red }
