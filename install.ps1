# 에이전트 작업 환경 설치 (Windows PowerShell 5.1+ / PowerShell 7)
# 폴더 구조, 공통 규칙(AGENTS.md) 연결, 스킬 연결. install.sh와 같은 결과를 만듦
# 사용: powershell -ExecutionPolicy Bypass -File .\install.ps1 [-DryRun]
# 파일·디렉터리 심볼릭 링크는 개발자 모드(설정 > 시스템 > 개발자용) 또는 관리자 권한이 필요함
# 다시 실행해도 안전함. 기존 파일·폴더는 ~\.agent-skills-backup\<시각>\ 으로 옮긴 뒤 링크함
param([switch]$DryRun)
$ErrorActionPreference = 'Stop'

$Repo = $PSScriptRoot
$H = $HOME
$Backup = Join-Path $H ('.agent-skills-backup\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))

function Get-LinkTarget($path) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item -or -not $item.LinkType) { return $null }
    $t = $item.Target
    if ($t -is [array]) { $t = $t[0] }
    return [string]$t
}

function Same-Path($a, $b) {
    if (-not $a -or -not $b) { return $false }
    $na = [IO.Path]::GetFullPath($a).TrimEnd('\')
    $nb = [IO.Path]::GetFullPath($b).TrimEnd('\')
    return $na -ieq $nb
}

# 네이티브 명령 stderr로 NativeCommandError가 발생하지 않도록 호출 구간만 ErrorActionPreference를 낮춤
function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$Command,
        [string[]]$Arguments = @(),
        [switch]$QuietStderr
    )
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($QuietStderr) {
            & $Command @Arguments 2>$null
        } else {
            & $Command @Arguments
        }
    } finally {
        $ErrorActionPreference = $prev
    }
}

# 심볼릭 링크 생성(PowerShell 5.1의 New-Item SymbolicLink 실패 우회)
function Invoke-Mklink {
    param(
        [Parameter(Mandatory = $true)][string]$dest,
        [Parameter(Mandatory = $true)][string]$src,
        [switch]$Dir
    )
    if ($dest -match '"' -or $src -match '"') {
        return @{ ExitCode = 1; Output = '경로에 따옴표를 포함할 수 없음' }
    }
    $flag = if ($Dir) { '/D ' } else { '' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'cmd.exe'
    $psi.Arguments = "/c mklink $flag`"$dest`" `"$src`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $stdout = $p.StandardOutput.ReadToEnd()
    $stderr = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return @{ ExitCode = $p.ExitCode; Output = ($stdout + $stderr).Trim() }
}

# 링크 생성. 디렉터리·파일 모두 심볼릭 링크로 만들고, 디렉터리만 실패 시 정션으로 대체함
function New-Link($src, $dest) {
    if (Same-Path (Get-LinkTarget $dest) $src) { Write-Host "ok      $dest"; return }
    $parent = Split-Path -Parent $dest
    if (-not (Test-Path -LiteralPath $parent)) {
        if ($DryRun) { Write-Host "[dry-run] mkdir $parent" } else { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }
    if (Test-Path -LiteralPath $dest) {
        $rel = $dest.Substring($H.Length).TrimStart('\', '/')
        $bdest = Join-Path $Backup $rel
        if ($DryRun) { Write-Host "[dry-run] backup $dest -> $bdest" }
        else {
            New-Item -ItemType Directory -Path (Split-Path -Parent $bdest) -Force | Out-Null
            $item = Get-Item -LiteralPath $dest -Force
            if ($item.LinkType) {
                # 다른 대상을 가리키는 링크는 원본이 따로 있으므로 링크만 제거함
                $item.Delete(); Write-Host "unlink  $dest"
            } else {
                Move-Item -LiteralPath $dest -Destination $bdest; Write-Host "backup  $dest -> $bdest"
            }
        }
    }
    $isDir = (Get-Item -LiteralPath $src -Force).PSIsContainer
    if ($DryRun) { Write-Host "[dry-run] link $dest -> $src"; return }
    if ($isDir) {
        $res = Invoke-Mklink $dest $src -Dir
        if ($res.ExitCode -ne 0) {
            Write-Host "경고: 디렉터리 심볼릭 링크 실패, 정션으로 대체함(agy 인식 안 될 수 있음): $dest ($($res.Output))" -ForegroundColor Yellow
            New-Item -ItemType Junction -Path $dest -Target $src | Out-Null
        }
    } else {
        $res = Invoke-Mklink $dest $src
        if ($res.ExitCode -ne 0) {
            Write-Host "오류: 파일 심볼릭 링크 생성 실패 ($dest -> $src): $($res.Output)" -ForegroundColor Red
            exit 1
        }
    }
    Write-Host "linked  $dest -> $src"
}

# 심볼릭 링크 생성 가능 여부를 변경 전에 확인함
function Test-SymlinkPrivilege {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('agent-link-test-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $f = Join-Path $tmp 'a.txt'; Set-Content -Path $f -Value 'x'
        $res = Invoke-Mklink (Join-Path $tmp 'b.txt') $f
        return ($res.ExitCode -eq 0)
    } catch { return $false }
    finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}

if (-not (Test-SymlinkPrivilege)) {
    Write-Host '심볼릭 링크를 만들 수 없음. 아래 중 하나 후 다시 실행:' -ForegroundColor Yellow
    Write-Host '  1) 설정 > 시스템 > 개발자용 > 개발자 모드 켜기'
    Write-Host '  2) PowerShell을 관리자 권한으로 실행'
    exit 1
}

Write-Host '## 1. 폴더 구조'
foreach ($d in @("$H\dev", "$H\agent\system", "$H\agent\storage", "$H\agent\notes\handoff")) {
    if (Test-Path -LiteralPath $d) { Write-Host "ok      $d" }
    elseif ($DryRun) { Write-Host "[dry-run] mkdir $d" }
    else { New-Item -ItemType Directory -Path $d -Force | Out-Null; Write-Host "created $d" }
}

Write-Host '## 2. 공통 규칙'
New-Link (Join-Path $Repo 'global\AGENTS.md') "$H\agent\AGENTS.md"
New-Link (Join-Path $Repo 'global\delegation.md') "$H\agent\delegation.md"
if ($DryRun -and -not (Test-Path "$H\agent\AGENTS.md")) {
    Write-Host "[dry-run] link $H\.claude\CLAUDE.md -> $H\agent\AGENTS.md"
    Write-Host "[dry-run] link $H\.gemini\GEMINI.md -> $H\agent\AGENTS.md"
} else {
    New-Link "$H\agent\AGENTS.md" "$H\.claude\CLAUDE.md"
    New-Link "$H\agent\AGENTS.md" "$H\.gemini\GEMINI.md"
}

Write-Host '## 2-1. Grok (설치된 PC만)'
$hasGrok = (Test-Path -LiteralPath "$H\.grok") -or [bool](Get-Command grok -ErrorAction SilentlyContinue)
if ($hasGrok) {
    if ($DryRun -and -not (Test-Path -LiteralPath "$H\agent\AGENTS.md")) {
        Write-Host "[dry-run] link $H\.grok\AGENTS.md -> $H\agent\AGENTS.md"
    } else {
        New-Link "$H\agent\AGENTS.md" "$H\.grok\AGENTS.md"
    }
    $grokCfg = "$H\.grok\config.toml"
    $hasSkillsSec = $false
    $cfgLines = @()
    if (Test-Path -LiteralPath $grokCfg -PathType Leaf) {
        $cfgLines = @(Get-Content -LiteralPath $grokCfg -Encoding UTF8)
        $hasSkillsSec = [bool]($cfgLines | Where-Object { $_ -match '^\[skills\]\s*(#.*)?$' })
    }
    if ($hasSkillsSec) {
        $inSec = $false
        $ignoreLines = @()
        foreach ($line in $cfgLines) {
            if ($line -match '^\[skills\]\s*(#.*)?$') { $inSec = $true; continue }
            if ($inSec -and $line -match '^\[') { break }
            if ($inSec -and $line -match '^\s*ignore\s*=') { $ignoreLines += $line }
        }
        $joined = $ignoreLines -join "`n"
        if ($joined -match 'delegate' -and $joined -match 'offload' -and $joined -match 'image-edit') {
            Write-Host 'ok      Grok 스킬 제외 설정'
        } else {
            Write-Host '확인 필요: ~\.grok\config.toml [skills] ignore에 ~/.claude/skills/delegate, offload, image-edit 추가'
        }
    } else {
        if (Test-Path -LiteralPath $grokCfg -PathType Leaf) {
            $bcfg = Join-Path $Backup '.grok\config.toml'
            if ($DryRun) { Write-Host "[dry-run] backup $grokCfg -> $bcfg" }
            else {
                New-Item -ItemType Directory -Path (Split-Path -Parent $bcfg) -Force | Out-Null
                Copy-Item -LiteralPath $grokCfg -Destination $bcfg -Force
                Write-Host "backup  $grokCfg -> $bcfg"
            }
        } else {
            if ($DryRun) { Write-Host "[dry-run] mkdir $H\.grok" }
            else { New-Item -ItemType Directory -Path "$H\.grok" -Force | Out-Null }
        }
        if ($DryRun) {
            Write-Host "[dry-run] $grokCfg 에 [skills] ignore 추가"
        } else {
            $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
            $existing = if (Test-Path -LiteralPath $grokCfg -PathType Leaf) { [IO.File]::ReadAllText($grokCfg, $utf8NoBom) } else { '' }
            $sep = ''
            if ($existing.Length -gt 0) {
                $sep = if ($existing.EndsWith("`n")) { "`n" } else { "`n`n" }
            }
            $block = "[skills]`n# Claude Code 전용 스킬(agy 위임)은 Grok에서 제외`nignore = [`"~/.claude/skills/delegate`", `"~/.claude/skills/offload`", `"~/.claude/skills/image-edit`"]`n"
            [IO.File]::WriteAllText($grokCfg, $existing + $sep + $block, $utf8NoBom)
            Write-Host "wrote   $grokCfg"
        }
    }
} else {
    Write-Host 'skip    Grok 없음'
}

Write-Host '## 3. 스킬 (skills\<분류>\<이름> → 도구별 skills\<이름>)'
# 저장소에서 사라진 스킬을 가리키는 링크 정리(폴더 구조 변경·이름 변경 대비)
foreach ($dir in @("$H\.claude\skills", "$H\.gemini\config\skills")) {
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    Get-ChildItem -LiteralPath $dir -Force | Where-Object { $_.LinkType } | ForEach-Object {
        $t = Get-LinkTarget $_.FullName
        if ($t -and $t.StartsWith($Repo, [StringComparison]::OrdinalIgnoreCase) -and -not (Test-Path -LiteralPath $t)) {
            if ($DryRun) { Write-Host "[dry-run] remove $($_.FullName)" } else { $_.Delete(); Write-Host "removed $($_.FullName) (대상 없음)" }
        }
    }
}
$seen = @{}
Get-ChildItem -LiteralPath (Join-Path $Repo 'skills') -Directory | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory } | ForEach-Object {
    if (-not (Test-Path (Join-Path $_.FullName 'SKILL.md'))) { return }
    if ($seen.ContainsKey($_.Name)) { Write-Host "중복 스킬 이름: $($_.Name) ($($_.FullName)) 건너뜀" -ForegroundColor Yellow; return }
    $seen[$_.Name] = $true
    New-Link $_.FullName "$H\.claude\skills\$($_.Name)"
    # .claude-only 표시가 있는 스킬은 Claude Code에만 연결함
    if (-not (Test-Path (Join-Path $_.FullName '.claude-only'))) {
        New-Link $_.FullName "$H\.gemini\config\skills\$($_.Name)"
    }
}

Write-Host '## 3-1. 공용 스크립트'
New-Link (Join-Path $Repo 'lib') "$H\agent\lib"
New-Link (Join-Path $Repo 'extras\statusline.sh') "$H\.claude\statusline.sh"   # 상태줄(구독·맥락·agy 할당량 사용률)
New-Link (Join-Path $Repo 'extras\terminal-status.sh') "$H\.claude\hooks\terminal-status.sh"   # 터미널별 효과음·알림 훅

Write-Host '## 4. 서브에이전트 (Claude Code 전용)'
$agentsDir = Join-Path $Repo 'agents'
if (Test-Path -LiteralPath $agentsDir) {
    Get-ChildItem -LiteralPath $agentsDir -Filter '*.md' -File | ForEach-Object {
        New-Link $_.FullName "$H\.claude\agents\$($_.Name)"
    }
}

Write-Host '## 5. 설정 병합 (저장소 settings\ → 기기 설정, 기존 값 유지)'
$py = Get-Command python -ErrorAction SilentlyContinue
if (-not $py) { $py = Get-Command python3 -ErrorAction SilentlyContinue }
if (-not $py) { Write-Host 'python 없음: 설정 병합 건너뜀' }
else {
    $merge = Join-Path $Repo 'lib\merge-settings.py'
    $pairs = @(
        @((Join-Path $Repo 'settings\claude.json'), "$H\.claude\settings.json"),
        @((Join-Path $Repo 'settings\agy.json'), "$H\.gemini\antigravity-cli\settings.json")
    )
    foreach ($p in $pairs) {
        $a = @('-I', $merge, $p[0], $p[1])
        if ($DryRun) { $a += '--dry-run' }
        Invoke-Native $py.Source $a
    }
}

Write-Host '## 5-1. 작업자 안전 제한 (run-agy.sh·Grok 공통: lib\safety-deny.txt)'
if (-not $py) {
    Write-Host 'python 없음: 안전 제한 건너뜀'
} else {
    $apply = Join-Path $Repo 'lib\apply-safety-deny.py'
    $merge = Join-Path $Repo 'lib\merge-settings.py'
    $dryArg = @()
    if ($DryRun) { $dryArg = @('--dry-run') }

    $safetyTmp = [IO.Path]::GetTempFileName()
    try {
        $jsonOut = (Invoke-Native $py.Source @('-I', $apply, 'agy-json')) -join "`n"
        [IO.File]::WriteAllText($safetyTmp, $jsonOut, (New-Object System.Text.UTF8Encoding($false)))
        Invoke-Native $py.Source (@('-I', $merge, $safetyTmp, "$H\.gemini\antigravity-cli\settings.json") + $dryArg)
    } finally {
        Remove-Item -LiteralPath $safetyTmp -Force -ErrorAction SilentlyContinue
    }

    if (Test-Path -LiteralPath "$H\.gemini" -PathType Container) {
        Invoke-Native $py.Source (@('-I', $apply, 'agy-shared', "$H\.gemini\config\config.json") + $dryArg)
    } else {
        Write-Host 'skip    ~\.gemini 없음'
    }

    if ($hasGrok) {
        Invoke-Native $py.Source (@('-I', $apply, 'grok', "$H\.grok\config.toml") + $dryArg)
    } else {
        Write-Host 'skip    Grok 없음'
    }
}

Write-Host '## 6. 도구 확인'
$hints = [ordered]@{
    'claude' = 'https://docs.claude.com/claude-code 설치 안내 참고'
    'agy'    = 'Antigravity CLI 설치 안내 참고'
    'git'    = 'winget install Git.Git   # Claude Code가 Git Bash로 명령을 실행함'
    'node'   = 'winget install OpenJS.NodeJS.LTS'
    'jq'     = 'winget install jqlang.jq   # 상태줄(statusline.sh)에 필요'
    'python' = 'winget install Python.Python.3.12   # lib\run-agy.sh(delegate·image-edit·offload)에 필요'
    'rg'     = 'winget install BurntSushi.ripgrep.MSVC'
    'fd'     = 'winget install sharkdp.fd'
    'bat'    = 'winget install sharkdp.bat'
    'delta'  = 'winget install dandavison.delta'
}
$missing = @($hints.Keys | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
if ($missing.Count -gt 0) {
    Write-Host "없음: $($missing -join ', ')"
    foreach ($m in $missing) { Write-Host "  $m : $($hints[$m])" }
} else {
    Write-Host 'ok      필요한 도구 모두 있음'
}

Write-Host '## 7. 점검'
$broken = @()
$checks = @("$H\agent\AGENTS.md", "$H\agent\delegation.md", "$H\agent\lib", "$H\.claude\CLAUDE.md", "$H\.gemini\GEMINI.md", "$H\.grok\AGENTS.md")
foreach ($dir in @("$H\.claude\skills", "$H\.gemini\config\skills", "$H\.claude\agents")) {
    if (Test-Path -LiteralPath $dir) { $checks += @(Get-ChildItem -LiteralPath $dir -Force | ForEach-Object { $_.FullName }) }
}
foreach ($c in $checks) {
    $t = Get-LinkTarget $c
    if ($t -and -not (Test-Path -LiteralPath $t)) { $broken += $c }
}
if ($broken.Count -gt 0) { $broken | ForEach-Object { Write-Host "깨진 링크: $_" } } else { Write-Host 'ok      링크 정상' }
if (Get-Command agy -ErrorAction SilentlyContinue) {
    $m = (Invoke-Native 'agy' @('models') -QuietStderr) -join "`n"
    if ($m -match 'gemini') { Write-Host 'ok      agy 모델 목록 조회됨(로그인 상태)' }
    else { Write-Host '확인 필요: agy models 실패. agy를 한 번 실행해 로그인' }
    $mc = (Invoke-Native 'agy' @('mcp', 'list') -QuietStderr) -join "`n"
    if ($mc -match '(?m)^chrome-devtools') { Write-Host 'ok      agy chrome-devtools MCP 등록됨(브라우저 확인)' }
    else { Write-Host '선택: 브라우저 확인을 맡기려면 agy mcp add chrome-devtools npx -y chrome-devtools-mcp@1.10.1' }
} else { Write-Host '확인 필요: agy 없음. delegate·offload·image-edit는 agy가 있어야 위임함' }
if ($py) {
    Invoke-Native $py.Source @('-c', 'import PIL') -QuietStderr | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Host 'ok      python·PIL' } else { Write-Host '참고: PIL 없음(image-edit만 필요): pip install pillow' }
} else { Write-Host '확인 필요: python 없음(run-agy.sh·설정 병합에 필요)' }
$plug = Join-Path $H '.claude\plugins'
if ((Test-Path -LiteralPath $plug) -and (Get-ChildItem -LiteralPath $plug -Recurse -Depth 3 -Directory -Filter 'context-mode*' -ErrorAction SilentlyContinue)) {
    Write-Host 'ok      context-mode 플러그인'
} else { Write-Host '확인 필요: Claude Code에서 /plugin install context-mode@context-mode 실행' }
