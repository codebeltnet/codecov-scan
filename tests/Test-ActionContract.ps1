$ErrorActionPreference = 'Stop'

$text = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'action.yml') -Raw) -replace "`r", ''

function Assert([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }

# Public contract: token authentication stays the default and neither input is mandatory metadata.
Assert ($text -match "(?m)^  token:\n    description: .+\n    required: false\n    default: ''$") 'token must be optional.'
Assert ($text -match "(?m)^  use-oidc:\n    description: .+\n    required: false\n    default: 'false'$") 'use-oidc must default to false.'

# Wiring: a long-lived token never reaches the official action when OIDC is selected.
Assert ($text.Contains("use_oidc: `${{ inputs.use-oidc }}`n")) 'use-oidc must be forwarded.'
Assert ($text.Contains("token: `${{ inputs.use-oidc != 'true' && inputs.token || '' }}`n")) 'token must be withheld when OIDC is selected.'
Assert ($text -match '(?m)uses: codecov/codecov-action@[0-9a-f]{40} # v\d+\.\d+\.\d+$') 'codecov-action must be pinned to a SHA with a version comment.'
Assert ($text.IndexOf('- name: Validate authentication') -lt $text.IndexOf('- name: Download all artifacts')) 'Validation must run first.'

# Behavior: run the action's actual validation script.
$run = [regex]::Match($text, '(?m)^    - name: Validate authentication\n(?:      .*\n)*?      run: \|\n(?<run>(?:(?:        .*)?\n)+)').Groups['run'].Value
Assert ($run.Length -gt 0) 'Missing action step: Validate authentication'

# The cases below set these variables themselves, so assert that the action binds them to the right values.
$bindings = [regex]::Match($text, '(?m)^    - name: Validate authentication\n(?:      .*\n)*?      env:\n(?<env>(?:        .*\n)+)').Groups['env'].Value
foreach ($binding in @(
  'INPUT_USE_OIDC: ${{ inputs.use-oidc }}'
  'INPUT_TOKEN: ${{ inputs.token }}'
  'HEAD_REPOSITORY: ${{ github.event.pull_request.head.repo.full_name }}'
)) { Assert ($bindings.Contains("        $binding`n")) "The validation step must bind $binding." }

# On Windows a bare bash can resolve to WSL; the runner uses the one that ships with Git.
$bash = 'bash'
if ($IsWindows) {
  $directory = Get-Item (Split-Path (Get-Command git -CommandType Application | Select-Object -First 1).Source)
  while ($directory -and -not (Test-Path (Join-Path $directory.FullName 'bin/bash.exe'))) { $directory = $directory.Parent }
  Assert ($null -ne $directory) 'Git Bash was not found next to git.'
  $bash = Join-Path $directory.FullName 'bin/bash.exe'
}

$secret = 'long-lived-secret'
$oidc = @{ ACTIONS_ID_TOKEN_REQUEST_URL = 'https://example.invalid'; ACTIONS_ID_TOKEN_REQUEST_TOKEN = 'request-token' }
$cases = @(
  @{ Name = 'token'; Env = @{ INPUT_USE_OIDC = 'false'; INPUT_TOKEN = $secret }; Expect = 'using an upload token' }
  @{ Name = 'token from environment'; Env = @{ INPUT_USE_OIDC = 'false'; CODECOV_TOKEN = $secret }; Expect = 'using an upload token' }
  @{ Name = 'token on fork'; Env = @{ INPUT_USE_OIDC = 'false'; INPUT_TOKEN = $secret; HEAD_REPOSITORY = 'someone/example' }; Expect = 'using an upload token' }
  @{ Name = 'missing token'; Env = @{ INPUT_USE_OIDC = 'false' }; Error = 'No Codecov upload token' }
  @{ Name = 'blank token'; Env = @{ INPUT_USE_OIDC = 'false'; INPUT_TOKEN = " `t " }; Error = 'No Codecov upload token' }
  @{ Name = 'missing token with id-token permission'; Env = @{ INPUT_USE_OIDC = 'false' } + $oidc; Error = 'No Codecov upload token' }
  @{ Name = 'oidc'; Env = @{ INPUT_USE_OIDC = 'true' } + $oidc; Expect = 'using GitHub OIDC' }
  @{ Name = 'oidc with token'; Env = @{ INPUT_USE_OIDC = 'true'; INPUT_TOKEN = $secret } + $oidc; Expect = 'using GitHub OIDC' }
  @{ Name = 'oidc on trusted pull request'; Env = @{ INPUT_USE_OIDC = 'true'; HEAD_REPOSITORY = 'codebeltnet/example' } + $oidc; Expect = 'using GitHub OIDC' }
  @{ Name = 'oidc without permission'; Env = @{ INPUT_USE_OIDC = 'true' }; Error = 'id-token: write' }
  @{ Name = 'oidc without permission never uses token'; Env = @{ INPUT_USE_OIDC = 'true'; INPUT_TOKEN = $secret; CODECOV_TOKEN = $secret }; Error = 'id-token: write' }
  @{ Name = 'oidc on fork'; Env = @{ INPUT_USE_OIDC = 'true'; INPUT_TOKEN = $secret; HEAD_REPOSITORY = 'someone/example' } + $oidc; Error = 'forks' }
  @{ Name = 'casing the official action would ignore'; Env = @{ INPUT_USE_OIDC = 'True'; INPUT_TOKEN = $secret } + $oidc; Error = "must be 'true' or 'false'" }
  @{ Name = 'empty use-oidc'; Env = @{ INPUT_USE_OIDC = ''; INPUT_TOKEN = $secret }; Error = "must be 'true' or 'false'" }
)

$names = 'INPUT_USE_OIDC', 'INPUT_TOKEN', 'CODECOV_TOKEN', 'HEAD_REPOSITORY', 'GITHUB_REPOSITORY', 'ACTIONS_ID_TOKEN_REQUEST_URL', 'ACTIONS_ID_TOKEN_REQUEST_TOKEN'
$previous = @{}
foreach ($name in $names) { $previous[$name] = [Environment]::GetEnvironmentVariable($name) }
$script = Join-Path ([IO.Path]::GetTempPath()) "codecov-scan-$([guid]::NewGuid().ToString('N')).sh"
try {
  [IO.File]::WriteAllText($script, ($run -replace '(?m)^        ', ''))
  foreach ($case in $cases) {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $case.Env[$name]) }
    $env:GITHUB_REPOSITORY = 'codebeltnet/example'
    # Same options as the runner's 'shell: bash'.
    $output = (& $bash --noprofile --norc -eo pipefail $script 2>&1 | Out-String)
    Assert (-not $output.Contains($secret)) "Case '$($case.Name)' exposed the token."
    if ($case.Error) {
      Assert ($LASTEXITCODE -eq 1 -and $output.Contains('::error') -and $output.Contains($case.Error)) "Case '$($case.Name)' must fail with '$($case.Error)': $output"
    } else {
      Assert ($LASTEXITCODE -eq 0 -and $output.Contains($case.Expect)) "Case '$($case.Name)' must pass: $output"
    }
  }
} finally {
  foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $previous[$name]) }
  Remove-Item -LiteralPath $script -ErrorAction SilentlyContinue
}

Write-Host "Codecov action contract passed ($($cases.Count) authentication cases)."
# The last case exits 1 by design; do not leak its exit code to the runner.
exit 0
