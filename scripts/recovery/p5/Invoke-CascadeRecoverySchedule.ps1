[CmdletBinding()]
param(
  [ValidateSet('Backup', 'Restore', 'Photos', 'PhotosDrill')]
  [string]$Mode = 'Backup',
  [switch]$MonthlyGate,
  # For tests and a dry run. The scheduled tasks pass none of these.
  [switch]$DryRun,
  [string]$BackupRoot = 'C:\Cascade-Backups',
  [string]$SecretRoot = 'C:\Users\Lloyd\Cascade-Secrets',
  [string]$GitBash = 'C:\Program Files\Git\bin\bash.exe'
)

$ErrorActionPreference = 'Stop'

$logRoot = Join-Path $BackupRoot 'logs'

# A drill is due when none has PASSED in 28 days, so a missed or failed one is taken up by the next run of the task.
if ($MonthlyGate) {
  # The photo drill has two parts, the ID photos and the other buckets: both lines must be in the same log.
  $passText = if ($Mode -eq 'PhotosDrill') { @('^drill PASS', '^files drill PASS') } else { @('Disposable Supabase restore passed') }
  $lastPass = Get-ChildItem -Path (Join-Path $logRoot "$($Mode.ToLowerInvariant())-*.log") -ErrorAction SilentlyContinue |
    Where-Object {
      $log = $_
      $log.Name -notlike '*.err.log' -and
        -not ($passText | Where-Object { -not (Select-String -LiteralPath $log.FullName -Pattern $_ -Quiet) })
    } |
    Sort-Object Name -Descending | Select-Object -First 1
  if ($lastPass -and $lastPass.Name -match '-(\d{8}T\d{6})Z\.log$') {
    $utc = [datetime]::ParseExact($Matches[1], "yyyyMMdd'T'HHmmss", [Globalization.CultureInfo]::InvariantCulture,
      [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal')
    $age = ((Get-Date).ToUniversalTime().Date - $utc.Date).Days
    if ($age -lt 28) {
      Write-Output "Monthly drill gate skipped: last pass $age day(s) ago."
      exit 0
    }
  }
}
if ($DryRun) {
  Write-Output "DryRun: $Mode is due and would run now."
  exit 0
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path

if (-not (Test-Path -LiteralPath $gitBash -PathType Leaf)) { throw 'Git Bash is required.' }
if (-not (Test-Path -LiteralPath $backupRoot -PathType Container)) { throw 'Backup root is missing.' }
New-Item -ItemType Directory -Force -Path $logRoot | Out-Null

$env:CASCADE_SSH_BIN = '/c/Windows/System32/OpenSSH/ssh.exe'
function ConvertTo-PosixPath([string]$p) { '/' + $p.Substring(0, 1).ToLowerInvariant() + $p.Substring(2).Replace('\', '/') }
$env:CASCADE_BACKUP_DIR = ConvertTo-PosixPath $BackupRoot
$env:CASCADE_SUPABASE_URL_FILE = ConvertTo-PosixPath (Join-Path $SecretRoot 'supabase-production-db-url.txt')
$env:CASCADE_SUPABASE_PASSPHRASE_FILE = ConvertTo-PosixPath (Join-Path $SecretRoot 'supabase-backup-passphrase.txt')

# The database jobs report like the photo backup does. A heartbeat that cannot be sent never fails the job itself.
$job = @{ Backup = 'database-backup'; Restore = 'database-restore-drill' }[$Mode]
function Send-Beat([string]$phase, [string]$code) {
  if (-not $job) { return }
  try {
    $beatArgs = @((Join-Path $PSScriptRoot 'guest-id-photos.mjs'), 'beat', $job, $phase)
    if ($code) { $beatArgs += $code }
    # From the repo folder, as the photo run does: the script gets the key through the supabase CLI.
    Push-Location $repoRoot
    try { & node @beatArgs } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { Write-Warning "Heartbeat $job $phase was not recorded." }
  } catch { Write-Warning "Heartbeat $job $phase was not recorded." }
}

try {
  # The photo modes only need the passphrase file: the service-role key is read into memory by the script, never stored.
  $required = if ($Mode -in @('Photos', 'PhotosDrill')) { @('supabase-backup-passphrase.txt') } else { @('supabase-production-db-url.txt', 'supabase-backup-passphrase.txt') }
  foreach ($name in $required) {
    $path = Join-Path $secretRoot $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required owner-only file is missing: $name" }
  }

  $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ')
  $stdout = Join-Path $logRoot "$($Mode.ToLowerInvariant())-$stamp.log"
  $stderr = Join-Path $logRoot "$($Mode.ToLowerInvariant())-$stamp.err.log"
  $arguments = @('--noprofile', '--norc')

  if ($Mode -in @('Photos', 'PhotosDrill')) {
    # Login shell so openssl, tar and sha256sum from Git's /usr/bin are on PATH (SPEC-40).
    $verb = if ($Mode -eq 'Photos') { 'backup' } else { 'drill' }
    $repoPosix = '/' + $repoRoot.Substring(0, 1).ToLowerInvariant() + $repoRoot.Substring(2).Replace('\', '/')
    $arguments = @('-lc', ('"cd {0} && node scripts/recovery/p5/guest-id-photos.mjs {1}"' -f $repoPosix, $verb))
  } elseif ($Mode -eq 'Backup') {
    $script = Join-Path $repoRoot 'scripts\recovery\p5\supabase-backup-over-alfred.sh'
    $arguments += $script.Replace('\', '/')
  } else {
    $set = Get-ChildItem -LiteralPath $backupRoot -Directory -Filter 'cascade-supabase-*' |
      Where-Object {
        (Test-Path -LiteralPath (Join-Path $_.FullName 'COMPLETE') -PathType Leaf) -and
        -not (Test-Path -LiteralPath (Join-Path $_.FullName 'INCOMPLETE')) -and
        (Test-Path -LiteralPath (Join-Path $_.FullName 'EXPECTED_LEDGER_ROWS') -PathType Leaf)
      } |
      Sort-Object Name -Descending |
      Select-Object -First 1
    if ($null -eq $set) { throw 'No COMPLETE backup set with EXPECTED_LEDGER_ROWS is available.' }
    $script = Join-Path $repoRoot 'scripts\recovery\p5\supabase-restore-check-on-alfred.sh'
    $arguments += $script.Replace('\', '/')
    $arguments += $set.FullName.Replace('\', '/')
  }

  $process = Start-Process -FilePath $gitBash -ArgumentList $arguments -Wait -PassThru -NoNewWindow `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr
  if ($process.ExitCode -ne 0) {
    throw "$Mode job failed with exit code $($process.ExitCode). Review the owner-only log files under $logRoot."
  }
} catch {
  # 'started' goes with 'failed' so the monitor alerts at once; nothing is sent before the job, so nothing delays it.
  Send-Beat 'started'
  Send-Beat 'failed' 'JOB_FAILED'
  throw
}
Send-Beat 'succeeded'

Write-Output "$Mode job completed. Log: $stdout"
