#Requires -Version 5.1
<#
============================================================
 LWH - FRANKLIN PAPERWORK COPY (Franklin inventory app)

 Reads the 5th Street scan folder and copies Franklin's
 outbound paperwork to private Supabase storage, so it shows
 on the load in the Franklin app.

 It only READS the scan folder. It never moves, renames,
 changes or deletes a file there.

 Only file names with FRANKLIN in them are looked at. Inbound,
 charge (ACC) and cancelled files are never copied.
 Dock photos come first: Supabase says "paused" when total
 storage is near its limit, and this job then copies nothing.

   Sync-Paperwork.ps1            normal run (every 10 minutes)
   Sync-Paperwork.ps1 -Check     show what it would copy, copy nothing
============================================================
#>
param([switch]$Check)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$LogFile = Join-Path $Root 'paperwork.log'
# Supabase refuses secret keys from browser-like clients, so always send our own name
$UserAgent = 'LWHPaperwork/1.0'

function Write-Log([string]$Message) {
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | $Message"
    Write-Host $line
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
}
function Get-ErrorText($e) {
    $t = $e.Exception.Message
    if ($e.ErrorDetails -and $e.ErrorDetails.Message) { $t += " " + $e.ErrorDetails.Message }
    return ($t -replace '\s+', ' ')
}
function Invoke-Rpc([string]$Name, $Body) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Body -Depth 6 -Compress))
    return Invoke-RestMethod -Method Post -Uri "$script:Url/rest/v1/rpc/$Name" -Headers $script:Headers -UserAgent $UserAgent `
        -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 90
}
# Whole file, read without locking it. Returns $null while the scanner is still writing it.
function Read-Scan([string]$Path) {
    $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
    try { $ms = New-Object System.IO.MemoryStream; $fs.CopyTo($ms); $b = $ms.ToArray() } finally { $fs.Dispose() }
    if ($b.Length -lt 100) { return $null }
    $a = [System.Text.Encoding]::ASCII
    if (-not $a.GetString($b, 0, 5).StartsWith('%PDF')) { return $null }
    $n = [Math]::Min(2048, $b.Length)
    if ($a.GetString($b, $b.Length - $n, $n).IndexOf('%%EOF') -lt 0) { return $null }
    return ,$b
}
function Send-Scan([string]$StoragePath, [byte[]]$Bytes) {
    $h = @{} + $script:Headers; $h['x-upsert'] = 'true'
    $null = Invoke-RestMethod -Method Post -Uri "$script:Url/storage/v1/object/cust-bols/$StoragePath" -Headers $h -UserAgent $UserAgent `
        -ContentType 'application/pdf' -Body $Bytes -TimeoutSec 180
}

$mutex = New-Object System.Threading.Mutex($false, 'Global\LWHPaperwork'); $haveLock = $false; $code = 0
try {
    try { $haveLock = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $haveLock = $true }
    if (-not $haveLock) { Write-Log 'Previous run still going; skipped.'; exit 0 }
    if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 5MB) { Move-Item -LiteralPath $LogFile -Destination "$LogFile.1" -Force }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

    $cfg = Get-Content -LiteralPath (Join-Path $Root 'settings.json') -Raw | ConvertFrom-Json
    $script:Url = ([string]$cfg.supabaseUrl).TrimEnd('/')
    . ([string]$cfg.common)
    $key = Get-LWHSupabaseKey
    $script:Headers = @{ apikey = $key }
    if ($key -like 'eyJ*') { $script:Headers['Authorization'] = "Bearer $key" }

    # Once a day look at everything since the start date; the other runs look at the last N days.
    # Year folders from before the start date (2020, 2021...) are never opened.
    $start = [datetime]::ParseExact([string]$cfg.start, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $marker = Join-Path $Root 'last_full.txt'; $today = Get-Date -Format 'yyyy-MM-dd'
    $full = $Check -or -not (Test-Path -LiteralPath $marker) -or ((Get-Content -LiteralPath $marker -TotalCount 1) -ne $today)
    if ($full) { $since = $start.AddDays(-7) } else { $since = (Get-Date).AddDays(-[int]$cfg.days) }
    $until = (Get-Date).AddMinutes(-1)
    $folder = [string]$cfg.scanFolder
    if (-not (Test-Path -LiteralPath $folder)) { throw "Can't open the scan folder: $folder" }
    $base = (Get-Item -LiteralPath $folder).FullName.TrimEnd('\', '/')
    $found = @(Get-ChildItem -LiteralPath $folder -File -ErrorAction Stop)
    foreach ($d in @(Get-ChildItem -LiteralPath $folder -Directory -ErrorAction Stop)) {
        if ($d.Name -match '^20\d\d$' -and [int]$d.Name -lt $start.Year) { continue }
        # a day folder can be moved while we look; the next run finds it
        $found += @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -ErrorAction SilentlyContinue)
    }
    $files = @($found | Where-Object { $_.Extension -ieq '.pdf' -and $_.Name -match 'FRAN[A-Z]' -and $_.LastWriteTime -gt $since -and $_.LastWriteTime -lt $until } |
        ForEach-Object { [pscustomobject]@{ Full = $_.FullName; Name = $_.Name; Folder = $_.DirectoryName.Substring($base.Length).TrimStart('\', '/')
                                            Modified = $_.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ'); Size = $_.Length } })
    $list = @($files | ForEach-Object { @{ name = $_.Name; folder = $_.Folder; modified = $_.Modified; size = $_.Size } })
    $plan = Invoke-Rpc 'cust_paper_plan' @{ p_customer = [string]$cfg.customer; p_files = $list }
    $want = @($plan.upload | Where-Object { $_ })

    if ($Check) {
        Write-Log "CHECK ONLY: $($files.Count) Franklin scans since $($cfg.start), $($want.Count) ready to copy. Nothing was copied."
        exit 0
    }
    if ($plan.paused) { Write-Log "PAUSED: storage is at $($plan.storage_gb) GB. Paperwork copies stop so dock photos keep their room. $($plan.waiting) waiting."; exit 0 }

    $byKey = @{}; foreach ($f in $files) { $byKey["$($f.Folder)|$($f.Name)"] = $f }
    $ok = 0; $bad = 0; $later = 0
    foreach ($w in $want) {
        $f = $byKey["$($w.folder)|$($w.name)"]
        if (-not $f) { continue }
        try {
            $bytes = Read-Scan $f.Full
            if ($null -eq $bytes) { $later++; Write-Log "Not a finished PDF yet, will try again: $($w.name)"; continue }
            Send-Scan $w.path $bytes
            $pages = [regex]::Matches([System.Text.Encoding]::ASCII.GetString($bytes), '/Type\s*/Page(?![a-zA-Z])').Count
            $null = Invoke-Rpc 'cust_paper_done' @{ p_customer = [string]$cfg.customer; p_name = $w.name; p_path = $w.path; p_modified = $f.Modified; p_pages = $pages }
            $ok++
            if ($ok % 25 -eq 0) { Write-Log "Copied $ok of $($want.Count)" }
        } catch {
            # moved to the month folder between listing and reading: the next run finds it there
            if (-not (Test-Path -LiteralPath $f.Full)) { $later++; continue }
            $bad++; Write-Log "FAILED $($w.name): $(Get-ErrorText $_)"
            if ($bad -ge 5) { throw 'Stopped after 5 failed files. The next run tries again.' }
        }
    }
    if ($want.Count -or $bad) { Write-Log "Done: $ok copied, $bad failed, $later for the next run. Storage $($plan.storage_gb) GB." }
    if ($bad) { $code = 1 } elseif ($full -and -not $later) { Set-Content -LiteralPath $marker -Value $today -Encoding ASCII }
}
catch { Write-Log "ERROR: $(Get-ErrorText $_)"; $code = 1 }
finally { if ($haveLock) { $mutex.ReleaseMutex() }; $mutex.Dispose() }
exit $code
