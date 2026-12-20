# Diag-ReportEmail.ps1  (read-only, Dec 21 2026)
# Why did the Dec 19 cleaning report (Samuel Sia's checkout clean) send no e-mail?
# Changes NOTHING: one read-only SQL transaction, one GET of the Apps Script web app (its doGet only answers "online"),
# and the Supabase secret list (names and digests only; no value is printed or saved).
#
# Run from this repo's clone on the laptop (Windows PowerShell 5.1):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<clone>\release\report-email-diag\Diag-ReportEmail.ps1"
# Output: the console, and DIAG-RESULT.txt in a new folder under %TEMP%\cascade-diag-report-email.

param(
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$SupabaseCli = 'supabase@3.6.0',
  # The web app deployment the report release pointed at version 20 (Dec 19 09:52), the same /exec as the checklist SCRIPT_URL.
  [string]$GasExec = 'https://script.google.com/macros/s/AKfycbxNPXXbihH0kO0_dRETzcNeqXTH0xV1B_PxnCln6D7p5CK53W-smpVmoI59ZcqTt3L8/exec'
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$repo = ([string](& git.exe -c safe.directory=* -C $PSScriptRoot rev-parse --show-toplevel | Select-Object -First 1)).Trim()
$global:LASTEXITCODE = 0
if (-not $repo -or -not (Test-Path -LiteralPath (Join-Path $repo 'scripts\migrations\run-sql-on-host.sh'))) { throw 'Run this from a clone of Stay_At_CascadeGSC (scripts\migrations\run-sql-on-host.sh not found).' }
$run = Join-Path $env:TEMP ('cascade-diag-report-email\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $run -Force | Out-Null
$out = New-Object System.Collections.ArrayList
function Say([string]$t) { Write-Host $t; [void]$out.Add($t) }
function BashPath([string]$p) { $f = [IO.Path]::GetFullPath($p) -replace '\\', '/'; if ($f -match '^([A-Za-z]):/(.*)$') { return ('/' + $Matches[1].ToLower() + '/' + $Matches[2]) }; return $f }
$utf8 = New-Object System.Text.UTF8Encoding($false)

# ---- 1. Database (read only) -----------------------------------------------------------------------------------------
Say '== 1. Cleaning reports saved since Dec 16 (read only)'
$sql = @'
\pset format unaligned
\pset fieldsep ' | '
begin transaction read only;
select 'SESSION', to_char(cleaned_at at time zone 'Asia/Manila', 'YYYY-MM-DD HH24:MI') as manila, cleaning_type, cleaner_name,
       coalesce(last_guest_name, '-') as last_guest, coalesce(checkout_date::text, '-') as checkout,
       total_photo_count as photos, is_complete,
       (session_folder_id is not null) as apps_script_answered,
       case when drive_files is null then 0 when jsonb_typeof(drive_files::jsonb) = 'array' then jsonb_array_length(drive_files::jsonb) else -1 end as drive_files,
       left(coalesce(submission_id::text, '-'), 8) as sub
  from public.cleaning_sessions
 where cleaned_at >= timestamptz '2026-12-16 00:00+08'
 order by cleaned_at;
select 'COUNT_DEC19', count(*) from public.cleaning_sessions
 where cleaned_at >= timestamptz '2026-12-19 00:00+08' and cleaned_at < timestamptz '2026-12-20 00:00+08';
rollback;
'@
$sqlFile = Join-Path $run 'diag.sql'
[IO.File]::WriteAllText($sqlFile, $sql, $utf8)
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_SUPABASE_URL_FILE = (BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
$dbOut = @(& $GitBash --noprofile --norc (BashPath (Join-Path $repo 'scripts\migrations\run-sql-on-host.sh')) (BashPath $sqlFile) | ForEach-Object { [string]$_ })
$code = $LASTEXITCODE; $global:LASTEXITCODE = 0
foreach ($l in $dbOut) { if ($l -match '^(SESSION|COUNT_DEC19)') { Say ('   ' + $l) } }
if ($code -ne 0) { Say ('   SQL read failed (exit ' + $code + '):'); foreach ($l in ($dbOut | Select-Object -Last 8)) { Say ('   | ' + $l) } }

# ---- 2. Apps Script web app answers? (doGet: "online", changes nothing) ------------------------------------------------
Say ''
Say '== 2. Apps Script web app (GET, read only)'
try {
  $r = Invoke-WebRequest -Uri $GasExec -UseBasicParsing -MaximumRedirection 5 -TimeoutSec 60
  $body = [string]$r.Content
  if ($body.Length -gt 300) { $body = $body.Substring(0, 300) }
  Say ('   HTTP ' + $r.StatusCode + ' ' + [string]$r.Headers['Content-Type'])
  Say ('   ' + ($body -replace '\s+', ' '))
} catch { Say ('   GET failed: ' + $_.Exception.Message) }

# ---- 3. Is submit-cleaning's GAS_SCRIPT_URL that same web app? (digest compare; no value shown) -------------------------
Say ''
Say '== 3. GAS_SCRIPT_URL secret points at the deployment above?'
try {
  $sha = [Security.Cryptography.SHA256]::Create()
  $want = (($sha.ComputeHash($utf8.GetBytes($GasExec)) | ForEach-Object { $_.ToString('x2') }) -join '')
  $json = (& npx.cmd --yes $SupabaseCli secrets list --project-ref $ProjectRef -o json) -join "`n"
  $global:LASTEXITCODE = 0
  $item = @(($json | ConvertFrom-Json) | Where-Object { $_.name -eq 'GAS_SCRIPT_URL' })
  if ($item.Count -eq 0) { Say '   GAS_SCRIPT_URL is NOT set' }
  elseif ([string]$item[0].value -eq $want) { Say '   yes: GAS_SCRIPT_URL is exactly this /exec URL' }
  else { Say '   NO: GAS_SCRIPT_URL is a different URL than the deployment the release updated' }
} catch { Say ('   secret check failed: ' + $_.Exception.Message) }

[IO.File]::WriteAllText((Join-Path $run 'DIAG-RESULT.txt'), (($out | ForEach-Object { [string]$_ }) -join "`r`n"), $utf8)
Say ''
Say ('Saved: ' + (Join-Path $run 'DIAG-RESULT.txt') + '   Nothing was changed.')
