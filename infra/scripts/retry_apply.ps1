<#
.SYNOPSIS
  OCI 오사카 ARM Out of Capacity 대응 재시도 스크립트 (Windows PowerShell 5.1+ 호환)

.DESCRIPTION
  규칙 (AGENTS.md 2.4, docs/knowledge/oci-gotchas.md 3장):
  - 이 스크립트의 실행 자체가 terraform apply 로 간주되므로,
    실행 전 반드시 `make plan` 결과를 확인하고 사용자 명시적 승인을 받은 뒤 실행한다.
  - 시작 시 `make verify`를 실행하고, 매 시도 전 plan + verify(한도/파괴 0건)를 통과해야 apply 한다.
  - `Out of host capacity` / `Out of capacity` 오류일 때만 60~120초 지터 후 재시도한다.
  - 인증·문법·할당량 초과(LimitExceeded) 등 그 외 오류는 즉시 중단한다.
  - 기본 상한: 최대 60회, 총 6시간(21600초). 로그는 infra/scripts/retry_apply.log 에 기록한다.
#>
[CmdletBinding()]
param(
    [int]$MaxAttempts = 60,
    [int]$MaxDurationSec = 21600,
    [int]$MinSleepSec = 60,
    [int]$MaxSleepSec = 120
)
chcp 65001 | Out-Null
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8


Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Set-Location $Root

$LogFile  = Join-Path $Root 'infra\scripts\retry_apply.log'
$Tfvars   = Join-Path $Root 'infra\terraform.tfvars'
$PlanBin  = 'tfplan.binary'
$PlanJson = Join-Path $Root 'infra\tfplan.json'

function Write-Log {
    param([string]$Message)
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$ts] $Message"
    Write-Host $line
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
}

function Invoke-LoggedCommand {
    param(
        [string]$FilePath,
        [string[]]$Arguments
    )
    # PowerShell 5.1 에서 외부 명령의 stderr 가 NativeCommandError 로 중단되지 않도록 캡처한다.
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $output = & $FilePath @Arguments 2>&1 | ForEach-Object { $_.ToString() }
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = $prevPref

    $text = ($output -join [Environment]::NewLine)
    if ($text.Length -gt 0) {
        Write-Host $text
        Add-Content -Path $LogFile -Value $text -Encoding UTF8
    }
    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output   = $text
    }
}

if (-not (Test-Path $Tfvars)) {
    Write-Error "infra/terraform.tfvars 가 없습니다. terraform.tfvars.example 을 복사해 값을 채운 뒤 실행하세요."
    exit 1
}

Write-Log "=== retry_apply.ps1 시작 (MaxAttempts=$MaxAttempts, MaxDurationSec=${MaxDurationSec}s, Jitter=${MinSleepSec}-${MaxSleepSec}s) ==="

# 1. 시작 시 정적 가드레일 검사 필수
Write-Log "사전 검사 실행: make verify"
$verifyRes = Invoke-LoggedCommand -FilePath 'make' -Arguments @('verify')
if ($verifyRes.ExitCode -ne 0) {
    Write-Log "FATAL: make verify 실패 (exit=$($verifyRes.ExitCode)) — 중단합니다."
    exit $verifyRes.ExitCode
}

$startTime = Get-Date
$attempt = 0

while ($attempt -lt $MaxAttempts) {
    $elapsed = [int]((Get-Date) - $startTime).TotalSeconds
    if ($elapsed -ge $MaxDurationSec) {
        Write-Log "STOP: 총 실행 시간 상한(${MaxDurationSec}초)에 도달해 중단합니다."
        exit 1
    }

    $attempt++
    Write-Log "--- 시도 $attempt/$MaxAttempts (경과 ${elapsed}s / ${MaxDurationSec}s) ---"

    # 2. Plan 생성 및 Plan 기반 한도/파괴(destroy/replace) 게이트 검사
    $planRes = Invoke-LoggedCommand -FilePath 'terraform' -Arguments @('-chdir=infra', 'plan', '-no-color', "-out=$PlanBin")
    if ($planRes.ExitCode -ne 0) {
        Write-Log "FATAL: terraform plan 실패 (exit=$($planRes.ExitCode)) — 재시도하지 않고 중단합니다."
        exit $planRes.ExitCode
    }

    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $jsonOut = & terraform -chdir=infra show -json $PlanBin 2>&1
    $showRc = $LASTEXITCODE
    $ErrorActionPreference = $prevPref
    if ($showRc -ne 0) {
        Write-Log "FATAL: terraform show -json 실패 (exit=$showRc) — 중단합니다."
        exit $showRc
    }
    # UTF-8(BOM 없음)으로 저장해야 jq 파싱이 Windows PowerShell 5.1 에서 깨지지 않는다.
    [System.IO.File]::WriteAllText($PlanJson, ($jsonOut -join "`n"), (New-Object System.Text.UTF8Encoding($false)))

    $planVerify = Invoke-LoggedCommand -FilePath 'bash' -Arguments @('scripts/verify.sh', '--strict', '--no-docker', '--plan', 'infra/tfplan.json')
    if ($planVerify.ExitCode -ne 0) {
        Write-Log "FATAL: Plan 가드레일(한도 또는 destroy/replace) 검사 실패 — 즉시 중단합니다."
        exit 1
    }

    # 3. 검증 통과한 Plan 적용
    $applyRes = Invoke-LoggedCommand -FilePath 'terraform' -Arguments @('-chdir=infra', 'apply', '-no-color', $PlanBin)
    if ($applyRes.ExitCode -eq 0) {
        Write-Log "SUCCESS: terraform apply 가 시도 ${attempt}회 만에 완료되었습니다."
        exit 0
    }

    # 4. 오류 분류: 할당량/인증/문법 오류는 즉시 중단, Capacity 부족만 재시도
    if ($applyRes.Output -match '(?i)LimitExceeded|ServiceLimitExceeded|NotAuthorizedOrNotFound|NotAuthenticated|InvalidParameter|Quota') {
        Write-Log "FATAL: 할당량 초과/권한/파라미터 오류 감지 (exit=$($applyRes.ExitCode)) — 즉시 중단합니다."
        exit $applyRes.ExitCode
    }

    if ($applyRes.Output -match '(?i)Out of host capacity|Out of capacity') {
        if ($attempt -ge $MaxAttempts) {
            Write-Log "STOP: 최대 시도 횟수(${MaxAttempts}회)에 도달해 중단합니다."
            exit 1
        }

        $sleepSec = Get-Random -Minimum $MinSleepSec -Maximum ($MaxSleepSec + 1)
        $remaining = $MaxDurationSec - [int]((Get-Date) - $startTime).TotalSeconds
        if ($remaining -le 0) {
            Write-Log "STOP: 총 실행 시간 상한(${MaxDurationSec}초)에 도달해 중단합니다."
            exit 1
        }
        if ($sleepSec -gt $remaining) {
            $sleepSec = $remaining
        }

        Write-Log "CAPACITY: OCI 가용 용량 부족 감지 — ${sleepSec}초 후 재시도합니다."
        Start-Sleep -Seconds $sleepSec
        continue
    }

    Write-Log "FATAL: Capacity 부족 외의 오류 발생 (exit=$($applyRes.ExitCode)) — 재시도하지 않고 중단합니다."
    exit $applyRes.ExitCode
}

Write-Log "STOP: 최대 시도 횟수(${MaxAttempts}회)를 초과해 중단합니다."
exit 1
