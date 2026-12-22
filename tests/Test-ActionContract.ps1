$ErrorActionPreference = 'Stop'

$text = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '..' 'action.yml') -Raw) -replace "`r", ''

function Assert([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }

# Public contract: token authentication stays the default and neither input is mandatory metadata.
Assert ($text -match "(?m)^  token:\n    description: .+\n    required: false\n    default: ''$") 'token must be optional.'
Assert ($text -match "(?m)^  use-oidc:\n    description: .+\n    required: false\n    default: 'false'$") 'use-oidc must default to false.'

Assert ($text -match "(?m)^  upload-test-results:\n    description: .+\n    required: false\n    default: 'false'$") 'upload-test-results must default to false.'

# Wiring: both uploads share one download, one action version, one identity and one failure policy.
Assert ([regex]::Matches($text, 'uses: actions/download-artifact@').Count -eq 1) 'Artifacts must be downloaded exactly once.'
$uploads = @([regex]::Matches($text, '(?m)^      uses: (?<uses>codecov/codecov-action@\S+)\n      with:\n(?<with>(?:        .*\n)+)'))
Assert ($uploads.Count -eq 2) 'Coverage and test results must be two separate uploads.'
Assert ($uploads[0].Groups['uses'].Value -eq $uploads[1].Groups['uses'].Value) 'Both uploads must use the same official action version.'
$coverage, $testResults = $uploads | ForEach-Object { , ($_.Groups['with'].Value.TrimEnd().Split("`n").Trim()) }
Assert ($coverage -contains 'report_type: coverage') 'The first upload must be coverage.'
Assert ($testResults -contains 'report_type: test_results') 'The second upload must be test results.'
$onlyTestResults = 'report_type: test_results', 'files: ${{ steps.test-results.outputs.files }}', 'disable_search: true'
$difference = Compare-Object ($coverage -ne 'report_type: coverage') ($testResults | Where-Object { $_ -notin $onlyTestResults })
Assert (-not $difference) "Both uploads must share authentication, identity and failure policy: $($difference | Out-String)"
foreach ($entry in $onlyTestResults) { Assert ($testResults -contains $entry) "The test results upload must set $entry." }
Assert ($text.Contains("if: `${{ inputs.upload-test-results == 'true' }}`n")) 'Test results must be opt-in.'
Assert ($text.Contains("if: `${{ steps.test-results.outputs.files != '' }}`n")) 'Test results must only be uploaded when reports were found.'

# Wiring: a long-lived token never reaches the official action when OIDC is selected.
Assert ($coverage -contains 'use_oidc: ${{ inputs.use-oidc }}') 'use-oidc must be forwarded.'
Assert ($coverage -contains "token: `${{ inputs.use-oidc != 'true' && inputs.token || '' }}") 'token must be withheld when OIDC is selected.'
Assert ($text.IndexOf('- name: Validate authentication') -lt $text.IndexOf('- name: Download all artifacts')) 'Validation must run first.'

# Behavior: run the action's actual validation script.
function Get-StepBlock([string] $Name, [string] $Key) {
  $indent = if ($Key -eq 'run') { 'run: \|' } else { "${Key}:" }
  $block = [regex]::Match($text, "(?m)^    - name: $Name\n(?:      .*\n)*?      $indent\n(?<block>(?:(?:        .*)?\n)+)").Groups['block'].Value
  Assert ($block.Length -gt 0) "Missing '$Key' in action step: $Name"
  return $block
}
$run = Get-StepBlock 'Validate authentication and configuration' 'run'

# The cases below set these variables themselves, so assert that the action binds them to the right values.
$bindings = Get-StepBlock 'Validate authentication and configuration' 'env'
foreach ($binding in @(
  'INPUT_USE_OIDC: ${{ inputs.use-oidc }}'
  'INPUT_TOKEN: ${{ inputs.token }}'
  'INPUT_UPLOAD_TEST_RESULTS: ${{ inputs.upload-test-results }}'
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
  @{ Name = 'test results with token'; Env = @{ INPUT_USE_OIDC = 'false'; INPUT_TOKEN = $secret; INPUT_UPLOAD_TEST_RESULTS = 'true' }; Expect = 'using an upload token' }
  @{ Name = 'test results with oidc'; Env = @{ INPUT_USE_OIDC = 'true'; INPUT_TOKEN = $secret; INPUT_UPLOAD_TEST_RESULTS = 'true' } + $oidc; Expect = 'using GitHub OIDC' }
  @{ Name = 'mistyped upload-test-results'; Env = @{ INPUT_USE_OIDC = 'false'; INPUT_TOKEN = $secret; INPUT_UPLOAD_TEST_RESULTS = 'yes' }; Error = "upload-test-results must be 'true' or 'false'" }
)

$names = 'INPUT_USE_OIDC', 'INPUT_TOKEN', 'INPUT_UPLOAD_TEST_RESULTS', 'CODECOV_TOKEN', 'HEAD_REPOSITORY', 'GITHUB_REPOSITORY', 'ACTIONS_ID_TOKEN_REQUEST_URL', 'ACTIONS_ID_TOKEN_REQUEST_TOKEN'
$previous = @{}
foreach ($name in $names) { $previous[$name] = [Environment]::GetEnvironmentVariable($name) }
$script = Join-Path ([IO.Path]::GetTempPath()) "codecov-scan-$([guid]::NewGuid().ToString('N')).sh"
try {
  [IO.File]::WriteAllText($script, ($run -replace '(?m)^        ', ''))
  foreach ($case in $cases) {
    foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $case.Env[$name]) }
    $env:GITHUB_REPOSITORY = 'codebeltnet/example'
    if (-not $env:INPUT_UPLOAD_TEST_RESULTS) { $env:INPUT_UPLOAD_TEST_RESULTS = 'false' }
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

# Behavior: run the action's actual test results discovery against mixed artifacts.
$discovery = (Get-StepBlock 'Find test results' 'run') -replace '(?m)^        ', ''
Assert ((Get-StepBlock 'Find test results' 'env').Contains("        INPUT_FAIL_ON_ERROR: `${{ inputs.fail-on-error }}`n")) 'Discovery must follow fail-on-error.'

$junit = '<?xml version="1.0" encoding="utf-8"?><testsuites><testsuite name="a" tests="1"><testcase name="b" classname="c" /></testsuite></testsuites>'
$openCover = '<?xml version="1.0" encoding="utf-8"?><CoverageSession><Modules /></CoverageSession>'
$trx = '<?xml version="1.0" encoding="utf-8"?><TestRun><Results /></TestRun>'
$other = @{
  'TestResults-a/coverage.opencover.xml' = $openCover
  'TestResults-a/mytests.opencover.xml' = $openCover # Matches the CLI's own test results pattern.
  'TestResults-a/run.trx' = $trx
  'TestResults-a/xunit-test.xml' = '<assemblies><assembly><collection><test name="x" /></collection></assembly></assemblies>'
}
$discoveryCases = @(
  @{ Name = 'mixed reports'; Files = $other + @{ 'TestResults-a/a.junit.xml' = $junit; 'TestResults-b/nested dir/Results.xml' = $junit }
     Found = 'artifacts/TestResults-a/a.junit.xml', 'artifacts/TestResults-b/nested dir/Results.xml' }
  @{ Name = 'single suite with prolog'; Files = @{ 'TestResults/TEST-a.xml' = "<?xml version=`"1.0`"?>`r`n<!-- generated -->`r`n<testsuite`r`n name=`"a`">`r`n<testcase`r`n name=`"b`" />`r`n</testsuite>" }
     Found = @('artifacts/TestResults/TEST-a.xml') }
  @{ Name = 'usable next to unusable reports'; Files = @{ 'TestResults/a.junit.xml' = $junit; 'TestResults/b.junit.xml' = ''; 'TestResults/c.junit.xml' = '<testsuites><testsuite tests="0" /></testsuites>'; 'TestResults/d,e.junit.xml' = $junit }
     Found = @('artifacts/TestResults/a.junit.xml'); Warnings = "b.junit.xml' because it is empty", "c.junit.xml' because it contains no test cases", 'does not support commas' }
  @{ Name = 'markup in comments and CDATA'; Files = @{
      'TestResults/a.xml' = "<!-- <environment> -->`n<!DOCTYPE testsuites>`n<testsuites><testsuite><system-out><![CDATA[<b>]]></system-out><testcase name=`"b`" /></testsuite></testsuites>"
      'TestResults/b.xml' = '<testsuite><!-- <testcase name="example"/> --></testsuite>'
      'TestResults/c.xml' = '<testsuite><system-out><![CDATA[<i><testcase name="example"/>]]></system-out></testsuite>'
      'TestResults/d.xml' = '<!-- <testsuite><testcase /> --><CoverageSession />' }
     Found = @('artifacts/TestResults/a.xml'); Warnings = "b.xml' because it contains no test cases", "c.xml' because it contains no test cases" }
  @{ Name = 'commented test case only'; Files = @{ 'TestResults/a.junit.xml' = '<testsuite><!-- <testcase name="example"/> --></testsuite>' }; Found = @(); Warnings = 'no test cases' }
  @{ Name = 'coverage and TRX only'; Files = $other; Found = @() }
  @{ Name = 'empty reports only'; Files = $other + @{ 'TestResults/a.junit.xml' = ''; 'TestResults/b.xml' = '<testsuites />' }; Found = @(); Warnings = 'is empty', 'no test cases' }
  @{ Name = 'no artifacts'; Files = @{}; Found = @() }
)
$root = Join-Path ([IO.Path]::GetTempPath()) "codecov-scan-$([guid]::NewGuid().ToString('N'))"
$previousFail = $env:INPUT_FAIL_ON_ERROR
$previousOutput = $env:GITHUB_OUTPUT
try {
  foreach ($case in $discoveryCases) {
    foreach ($strict in 'true', 'false') {
      $label = "Discovery case '$($case.Name)' with fail-on-error $strict"
      $workspace = Join-Path $root ([guid]::NewGuid().ToString('N'))
      $null = New-Item -ItemType Directory -Path $workspace
      foreach ($file in $case.Files.GetEnumerator()) {
        $path = Join-Path $workspace 'artifacts' $file.Key
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $path)
        [IO.File]::WriteAllText($path, $file.Value, [Text.UTF8Encoding]::new($true))
        if ($file.Value -eq '') { [IO.File]::WriteAllBytes($path, @()) }
      }
      [IO.File]::WriteAllText((Join-Path $workspace 'step.sh'), $discovery)
      $env:INPUT_FAIL_ON_ERROR = $strict
      $env:GITHUB_OUTPUT = 'output.txt'
      Push-Location $workspace
      try { $output = (& $bash --noprofile --norc -eo pipefail step.sh 2>&1 | Out-String); $code = $LASTEXITCODE } finally { Pop-Location }
      $outputPath = Join-Path $workspace 'output.txt'
      $files = if (Test-Path $outputPath) { (Get-Content $outputPath -Raw).Trim() -replace '^files=', '' } else { '' }
      $actual = @($files.Split(',', [StringSplitOptions]::RemoveEmptyEntries) | Sort-Object)
      Assert (($actual -join '|') -ceq ((@($case.Found) | Sort-Object) -join '|')) "$label selected '$files': $output"
      foreach ($warning in $case.Warnings) { Assert ($output -match "::warning .*$([regex]::Escape($warning))") "$label must warn '$warning': $output" }
      if ($case.Found.Count -gt 0) {
        Assert ($code -eq 0 -and -not $output.Contains('::error')) "$label must pass: $output"
      } else {
        $level = if ($strict -eq 'true') { 'error' } else { 'warning' }
        Assert ($code -eq [int] ($strict -eq 'true') -and $output -match "::$level .*no JUnit XML report") "$label must report an ${level}: $output"
      }
    }
  }
} finally {
  $env:INPUT_FAIL_ON_ERROR = $previousFail
  $env:GITHUB_OUTPUT = $previousOutput
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "Codecov action contract passed ($($cases.Count) authentication cases, $($discoveryCases.Count * 2) discovery cases)."
# The last case exits 1 by design; do not leak its exit code to the runner.
exit 0
