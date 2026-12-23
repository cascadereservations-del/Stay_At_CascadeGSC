# Diag-ReportEmail.ps1  (Dec 21 2026)
# Why did the Dec 19 cleaning report (Samuel Sia's checkout clean) send no e-mail?
# Without -Resend it changes NOTHING: one read-only SQL transaction, one GET of the Apps Script web app (its doGet only
# answers "online"), the Supabase function list and secret list (names and digests only; no value is printed or saved).
# With -Resend (only on Lloyd's word) it also replays that one report through resend-cleaning-report, the existing admin
# tool: Apps Script files the photos and sends ONE e-mail to cascadereservations@gmail.com marked "(resent)", and the
# tool's answer shows Apps Script's own error and stack if it fails. The cron secret is read inside the database (Vault)
# by pg_net and is never printed. The function URL is built from -ProjectRef (the Vault secret cascade_supabase_url is not set).
#
# Run from this repo's clone on the laptop (Windows PowerShell 5.1):
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<clone>\release\report-email-diag\Diag-ReportEmail.ps1"
#   powershell -NoProfile -ExecutionPolicy Bypass -File "<clone>\release\report-email-diag\Diag-ReportEmail.ps1" -Resend
# Output: the console, and DIAG-RESULT.txt in a new folder under %TEMP%\cascade-diag-report-email.

param(
  [string]$ProjectRef = 'qkgfhsdppslwunarczeq',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe',
  [string]$SshBin = '/c/Windows/System32/OpenSSH/ssh.exe',
  [string]$SshHost = 'alfred',
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$SupabaseCli = 'supabase@3.6.0',
  # The web app deployment the report release pointed at version 20 (Dec 19 09:52), the same /exec as the checklist SCRIPT_URL.
  [string]$GasExec = 'https://script.google.com/macros/s/AKfycbxNPXXbihH0kO0_dRETzcNeqXTH0xV1B_PxnCln6D7p5CK53W-smpVmoI59ZcqTt3L8/exec',
  [switch]$Resend,
  # The day (Manila) whose turnover -Resend replays. Dec 19 was resent on Dec 21; Dec 21 is the open one.
  [string]$Day = '2026-12-21'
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
       case when session_folder_id is not null then 'APPS_SCRIPT_ANSWERED' else 'NO_APPS_SCRIPT_ANSWER' end as apps_script,
       case when drive_files is null then 0 when jsonb_typeof(drive_files::jsonb) = 'array' then jsonb_array_length(drive_files::jsonb) else -1 end as drive_files,
       left(coalesce(submission_id::text, '-'), 8) as sub, id
  from public.cleaning_sessions
 where cleaned_at >= timestamptz '2026-12-16 00:00+08'
 order by cleaned_at;
select 'COUNT_DEC19', count(*) from public.cleaning_sessions
 where cleaned_at >= timestamptz '2026-12-19 00:00+08' and cleaned_at < timestamptz '2026-12-20 00:00+08';
rollback;
'@
$env:CASCADE_SSH_BIN = $SshBin
$env:CASCADE_SSH_HOST = $SshHost
$env:CASCADE_SUPABASE_URL_FILE = (BashPath (Join-Path $SecretRoot 'supabase-production-db-url.txt'))
function Run-Sql([string]$name, [string]$text) {
  $f = Join-Path $run ($name + '.sql')
  [IO.File]::WriteAllText($f, $text, $utf8)
  $o = @(& $GitBash --noprofile --norc (BashPath (Join-Path $repo 'scripts\migrations\run-sql-on-host.sh')) (BashPath $f) | ForEach-Object { [string]$_ })
  $c = $LASTEXITCODE; $global:LASTEXITCODE = 0
  return @{ Out = $o; Code = $c }
}
$r1 = Run-Sql 'diag' $sql
$dbOut = $r1.Out; $code = $r1.Code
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

# ---- 2b. Live functions (version, verify_jwt) -----------------------------------------------------------------------
Say ''
Say '== 2b. Live functions'
try {
  $fl = ((& npx.cmd --yes $SupabaseCli functions list --project-ref $ProjectRef -o json) -join "`n") | ConvertFrom-Json
  $global:LASTEXITCODE = 0
  foreach ($f in @($fl | Where-Object { @('submit-cleaning', 'resend-cleaning-report') -contains $_.slug })) {
    Say ('   ' + $f.slug + ': v' + $f.version + ', status ' + $f.status + ', verify_jwt ' + $f.verify_jwt + ', updated ' + $f.updated_at)
  }
} catch { Say ('   function list failed: ' + $_.Exception.Message) }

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

# ---- 4. -Resend only: replay the Dec 19 report through resend-cleaning-report and show Apps Script's answer -------------
if ($Resend) {
  Say ''
  Say ('== 4. Resend the ' + $Day + ' report (one e-mail to cascadereservations@gmail.com, marked resent)')
  $ids = @()
  foreach ($l in $dbOut) {
    if ($l -match ('^SESSION \| ' + [regex]::Escape($Day) + ' ') -and $l -match 'NO_APPS_SCRIPT_ANSWER' -and $l -notmatch 'mid_stay' -and $l -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\s*$') { $ids += $Matches[1] }
  }
  if ($ids.Count -ne 1) { Say ('   STOPPED: expected exactly one ' + $Day + ' turnover with no Apps Script answer, found ' + $ids.Count + '. Nothing was sent.') }
  else {
    $sid = $ids[0]
    Say ('   session ' + $sid)
    $post = @"
\pset format unaligned
\pset tuples_only on
begin;
-- Stop (no call) when the Vault cron secret is missing: the function would refuse the call anyway.
do `$`$ begin
  if not exists (select 1 from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' and coalesce(decrypted_secret, '') <> '') then
    raise exception 'Vault secret cascade_cron_shared_secret is missing or empty; nothing was sent';
  end if;
end `$`$;
select 'REQ=' || net.http_post(
  url := 'https://$ProjectRef.supabase.co/functions/v1/resend-cleaning-report',
  body := jsonb_build_object('session_id', '$sid'),
  headers := jsonb_build_object('Content-Type', 'application/json',
             'X-Cascade-Cron-Secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret')),
  timeout_milliseconds := 150000);
commit;
"@
    $p = Run-Sql 'resend-post' $post
    $req = ''
    foreach ($l in $p.Out) { if ($l -match '^REQ=(\d+)') { $req = $Matches[1] } }
    if ($req -eq '') { Say '   could not queue the call:'; foreach ($l in ($p.Out | Select-Object -Last 8)) { Say ('   | ' + $l) } }
    else {
      Say ('   queued request ' + $req + '; waiting for the answer (up to 3 minutes)')
      $poll = @"
\pset format unaligned
\pset tuples_only on
begin transaction read only;
select 'RESP=' || coalesce(status_code::text, '-') || ' | timed_out=' || coalesce(timed_out::text, '-') || ' | ' || coalesce(error_msg, '') || ' | ' || left(coalesce(content, ''), 2000)
  from net._http_response where id = $req;
rollback;
"@
      $answer = ''
      for ($i = 0; $i -lt 12 -and $answer -eq ''; $i++) {
        Start-Sleep -Seconds 15
        $q = Run-Sql 'resend-poll' $poll
        foreach ($l in $q.Out) { if ($l -match '^RESP=') { $answer = $l } }
      }
      if ($answer -eq '') { Say '   no answer after 3 minutes (check cascadereservations@gmail.com and net._http_response)' } else { Say ('   ' + $answer) }
    }
  }
}

[IO.File]::WriteAllText((Join-Path $run 'DIAG-RESULT.txt'), (($out | ForEach-Object { [string]$_ }) -join "`r`n"), $utf8)
Say ''
if ($Resend) { Say ('Saved: ' + (Join-Path $run 'DIAG-RESULT.txt') + '   Only the resend above (if it ran) changed anything.') }
else { Say ('Saved: ' + (Join-Path $run 'DIAG-RESULT.txt') + '   Nothing was changed.') }
