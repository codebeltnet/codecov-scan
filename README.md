# Analyze with Codecov

Upload coverage reports and, optionally, test results to Codecov. Leverages the official [codecov-action](https://github.com/codecov/codecov-action) pre-configured specifically for the majority.

> This action is part of the Codebelt umbrella and ensures a consistent way of: 
> 
> - Defining your CI/CD pipeline 
> - Structuring your repository
> - Keeping your codebase small and feasible
> - Writing clean and maintainable code
> - Deploying your code to different environments
> - Automating as much as possible
>
> A paved path to excel as a DevSecOps Engineer.

## Usage

To use this action in your GitHub repository, you can follow these steps:

```yaml
uses: codebeltnet/codecov-scan@v1
```

### Inputs

```yaml
with:
  # The Codecov upload token. Required unless use-oidc is true.
  token:
  # Authenticate with GitHub OpenID Connect instead of an upload token.
  use-oidc: false
  # The fully qualified name of the repository.
  repository:
  # The path to the Codecov YAML file.
  configuration: '.codecov/codecov.yml'
  # Optional reporting identity. Omit to retain automatic detection.
  branch: ''
  commit: ''
  # Forwarded to the official action's fail_ci_if_error input.
  # Existing callers retain the default false.
  fail-on-error: false
  # Upload test results to Codecov Test Analytics in addition to coverage.
  upload-test-results: false
```

For post-release coverage, check out the exact released commit before calling this action, then set `branch: main` and `commit` to that released SHA. These optional inputs map to the official Codecov action's `override_branch` and `override_commit`. They do not change checkout. Omitting them preserves automatic detection. Both apply to coverage and test results.

### Coverage and Test Analytics

Coverage shows which code your tests execute. [Test Analytics](https://docs.codecov.com/docs/test-analytics) shows how the tests themselves perform: failures, flakiness and duration. They are separate uploads and need separate reports.

| | Coverage | Test Analytics |
|---|---|---|
| Uploaded | Always | When `upload-test-results: true` |
| Reports | [Formats supported by Codecov](https://docs.codecov.com/docs/supported-report-formats), e.g. OpenCover XML | JUnit XML only; TRX is not supported |
| Selected by | The official action's file name patterns | Every `*.xml` file with a JUnit root element and at least one test case |

Both uploads read the same `TestResults*` artifacts, which are downloaded once, and share authentication, reporting identity and `fail-on-error`. OpenCover, TRX and JUnit files can be mixed. Avoid `coverage` in JUnit file names, because the coverage upload matches on that word.

Empty reports, reports without test cases and paths containing a comma are skipped with a warning. When no usable report remains, the action fails if `fail-on-error` is `true`; otherwise it warns and skips the upload. Coverage is uploaded first and is not affected. Verify in your own workflow that each test suite produced its report.

A successful run means that Codecov accepted the upload. Codecov processes it afterwards.

#### Generate JUnit XML with .NET

With the `xunit.v3` 4.x package and Microsoft.Testing.Platform, no extra package is needed:

```shell
dotnet test --results-directory TestResults -- --report-xunit-junit
```

This writes a `*.junit.xml` file for each test project. In `xunit.v3` 3.2 the options are `--report-junit --report-junit-filename <name>.junit.xml`; set the file name, because the default extension there is not `.xml`.

To report failing tests as well, upload the artifacts and run the Codecov job even when tests fail, for example with `if: ${{ !cancelled() }}`.

### Authentication

| `use-oidc` | `token` | Result |
|---|---|---|
| `false` (default) | supplied | The upload token is used. |
| `false` (default) | missing | The action fails before uploading. |
| `true` | supplied or missing | OIDC is used and any token is ignored. |

OIDC is recommended for new consumers because it needs no long-lived secret. The job must grant `id-token: write`. There is no fallback between the two methods.

The official Codecov action does not use OIDC for pull requests from forks, so this action rejects that combination. Skip the job for forks, and for Dependabot unless its run has been granted the permission or secret it needs.

### Prerequisites

The official Codecov action needs `bash`, `git`, `curl` and `gpg` on the runner. Check out the repository and upload the reports as `TestResults*` artifacts in the same workflow run before calling this action.

### Outputs

This action has no outputs.

## Examples

### Push coverage reports to Codecov with OIDC

```yaml
jobs:
  codecov:
    runs-on: ubuntu-26.04
    permissions:
      contents: read
      id-token: write
    steps:
      - name: Checkout
        uses: codebeltnet/git-checkout@v1

      - name: Run CodeCov Analysis
        uses: codebeltnet/codecov-scan@v1
        with:
          use-oidc: true
          repository: codebeltnet/savvyio
          fail-on-error: true
```

### Push coverage and test results to Codecov with OIDC

```yaml
steps:
  - name: Run CodeCov Analysis
    uses: codebeltnet/codecov-scan@v1
    with:
      use-oidc: true
      repository: codebeltnet/savvyio
      upload-test-results: true
      fail-on-error: true
```

### Push coverage reports to Codecov with an upload token

```yaml
steps:
  - name: Run CodeCov Analysis
    uses: codebeltnet/codecov-scan@v1
    with:
      token: ${{ secrets.CODECOV_TOKEN }}
      repository: codebeltnet/savvyio
```

Add `upload-test-results: true` to include test results; the same token is used.

To migrate, grant `id-token: write` on the job, set `use-oidc: true` and remove `token`.

### Sample workflow for .NET Class Library

```yaml
name: Generic CI/CD Pipeline (.NET Library)
on:
  push:
    branches: [main]
    paths-ignore:
      - .codecov
      - .docfx
      - .github
      - .nuget
  pull_request:
    branches: [main]
  workflow_dispatch:
    inputs:
      configuration:
        type: choice
        description: The build configuration to use in the deploy stage.
        required: true
        default: Release
        options:
          - Debug
          - Release

jobs:
  build:
    name: 🛠️ Build
    runs-on: ubuntu-22.04
    outputs:
      version: ${{ steps.minver-calculate.outputs.version }}
    steps:
      - name: Checkout
        uses: codebeltnet/git-checkout@v1

      - name: Install .NET
        uses: codebeltnet/install-dotnet@v1

      - name: Install MinVer
        uses: codebeltnet/dotnet-tool-install-minver@v1

      - id: minver-calculate
        name: Calculate Version
        uses: codebeltnet/minver-calculate@v1

      - name: Download strongname.snk file
        uses: codebeltnet/gcp-download-file@v1
        with: 
          serviceAccountKey: ${{ secrets.GCP_TOKEN }}
          bucketName: ${{ secrets.GCP_BUCKETNAME }}
          objectName: strongname.snk

      - name: Restore Dependencies
        uses: codebeltnet/dotnet-restore@v1

      - name: Build for Preview
        uses: codebeltnet/dotnet-build@v1
        with:
          configuration: Debug

      - name: Build for Production
        uses: codebeltnet/dotnet-build@v1
        with:
          configuration: Release

  pack:
    name: 📦 Pack
    runs-on: ubuntu-22.04
    strategy:
      matrix:
        configuration: [Debug, Release]
    needs: [build]
    steps:     
      - name: Pack for ${{ matrix.configuration }}
        uses: codebeltnet/dotnet-pack@v1
        with:
          configuration: ${{ matrix.configuration }}
          uploadPackedArtifact: true
          version: ${{ needs.build.outputs.version }}

  test:
    name: 🧪 Test
    needs: [build]
    strategy:
      matrix:
        os: [ubuntu-22.04, windows-2022]
    runs-on: ${{ matrix.os }}
    steps:
      - name: Checkout
        uses: codebeltnet/git-checkout@v1

      - name: Install .NET
        uses: codebeltnet/install-dotnet@v1

      - name: Install .NET Tool - Report Generator
        uses: codebeltnet/dotnet-tool-install-reportgenerator@v1

      - name: Test with Debug build
        uses: codebeltnet/dotnet-test@v1
        with:
          configuration: Debug
          buildSwitches: -p:SkipSignAssembly=true

      - name: Test with Release build
        uses: codebeltnet/dotnet-test@v1
        with:
          configuration: Release
          buildSwitches: -p:SkipSignAssembly=true

  sonarcloud:
    name: 🔬 Code Quality Analysis
    needs: [build,test]
    runs-on: ubuntu-22.04
    steps:
      - name: Checkout
        uses: codebeltnet/git-checkout@v1

      - name: Install .NET
        uses: codebeltnet/install-dotnet@v1

      - name: Install .NET Tool - Sonar Scanner
        uses: codebeltnet/dotnet-tool-install-sonarscanner@v1

      - name: Restore Dependencies
        uses: codebeltnet/dotnet-restore@v1

      - name: Run SonarCloud Analysis
        uses: codebeltnet/sonarcloud-scan@v1
        with:
          token: ${{ secrets.SONAR_TOKEN }}
          organization: your-sonarcloud-organization
          projectKey: your-sonarcloud-project-key
          version: ${{ needs.build.outputs.version }}

      - name: Build
        uses: codebeltnet/dotnet-build@v1
        with:
          buildSwitches: -p:SkipSignAssembly=true
          uploadBuildArtifact: false

      - name: Finalize SonarCloud Analysis
        uses: codebeltnet/sonarcloud-scan-finalize@v1
        with:
          token: ${{ secrets.SONAR_TOKEN }}

  codecov:
    name: 📊 Code Coverage Analysis
    needs: [build,test]
    runs-on: ubuntu-22.04
    steps:
      - name: Checkout
        uses: codebeltnet/git-checkout@v1

      - name: Run CodeCov Analysis
        uses: codebeltnet/codecov-scan@v1
        with:
          token: ${{ secrets.CODECOV_TOKEN }}
          repository: your-github-repository
          
  codeql:
    name: 🛡️ Security Analysis
    needs: [build,test]
    runs-on: ubuntu-22.04
    steps:
      - name: Checkout
        uses: codebeltnet/git-checkout@v1

      - name: Install .NET
        uses: codebeltnet/install-dotnet@v1

      - name: Restore Dependencies
        uses: codebeltnet/dotnet-restore@v1

      - name: Prepare CodeQL SAST Analysis
        uses: codebeltnet/codeql-scan@v1

      - name: Build
        uses: codebeltnet/dotnet-build@v1
        with:
          buildSwitches: -p:SkipSignAssembly=true
          uploadBuildArtifact: false

      - name: Finalize CodeQL SAST Analysis
        uses: codebeltnet/codeql-scan-finalize@v1

  deploy:
    name: 🚀 Deploy v${{ needs.build.outputs.version }}
    runs-on: ubuntu-22.04
    needs: [build,pack,test,sonarcloud,codecov,codeql]
    environment: Production
    steps:
      - uses: codebeltnet/nuget-push@v1
        with:
          token: ${{ secrets.NUGET_TOKEN }}
          configuration: ${{ inputs.configuration == '' && 'Release' || inputs.configuration }}

```

## Contributing to Analyze with Codecov

Contributions are welcome! 
Feel free to submit issues, feature requests, or pull requests to help improve this action.

### License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

### Other Actions

:bookmark: [Analyze with Codecov](https://github.com/codebeltnet/codecov-scan)\
:bookmark: [Analyze with CodeQL](https://github.com/codebeltnet/codeql-scan)\
:bookmark: [Finalyze with CodeQL](https://github.com/codebeltnet/codeql-scan-finalize)\
:bookmark: [Docker Compose](https://github.com/codebeltnet/docker-compose)\
:bookmark: [.NET Build](https://github.com/codebeltnet/dotnet-build)\
:bookmark: [.NET Pack](https://github.com/codebeltnet/dotnet-pack)\
:bookmark: [.NET Restore](https://github.com/codebeltnet/dotnet-restore)\
:bookmark: [.NET Test](https://github.com/codebeltnet/dotnet-test)\
:bookmark: [Install .NET SDK](https://github.com/codebeltnet/install-dotnet)\
:bookmark: [Install .NET Tool - MinVer](https://github.com/codebeltnet/dotnet-tool-install-minver)\
:bookmark: [Install .NET Tool - Report Generator](https://github.com/codebeltnet/dotnet-tool-install-reportgenerator)\
:bookmark: [Install .NET Tool - Sonar Scanner](https://github.com/codebeltnet/dotnet-tool-install-sonarscanner)\
:bookmark: [GCP Download File](https://github.com/codebeltnet/gcp-download-file)\
:bookmark: [Git Checkout](https://github.com/codebeltnet/git-checkout)\
:bookmark: [MinVer Calculate](https://github.com/codebeltnet/minver-calculate)\
:bookmark: [NuGet Push](https://github.com/codebeltnet/nuget-push)\
:bookmark: [Analyze with SonarCloud](https://github.com/codebeltnet/sonarcloud-scan)\
:bookmark: [Finalyze with SonarCloud](https://github.com/codebeltnet/sonarcloud-scan-finalize)
