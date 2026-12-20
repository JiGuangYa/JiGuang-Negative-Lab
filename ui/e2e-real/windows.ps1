param([string] $TestRoot = (Join-Path $env:TEMP 'jnl-real'),
      [ValidateSet('100','125','150')] [string] $Scale,
      [ValidateSet('dark','light','contrast')] [string] $Theme = 'dark',
      [ValidateSet('library','tools','services','scans','dialogs','banners','matrix')] [string] $Review = 'library',
      [ValidateSet('zh','en')] [string] $Language = 'zh')
$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User'); foreach ($n in 'HTTP_PROXY','HTTPS_PROXY','NO_PROXY') { Set-Item "env:$n" ([Environment]::GetEnvironmentVariable($n,'User')) }
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
$env:JNL_TEST_ROOT = (New-Item -ItemType Directory -Force $TestRoot).FullName
$filter = ''
if ($Scale) {
    $env:JNL_REVIEW_SCALE = $Scale
    $env:JNL_REVIEW_THEME = $Theme
    $env:JNL_REVIEW_LANGUAGE = $Language
    if ($Review -eq 'matrix') {
        $env:JNL_FEATURE_COVERAGE = '1'
    } else {
        $filter = "review.spec.ts --grep $Review"
    }
}
$env:JNL_LATENCY = '1'
$env:NO_COLOR = '1'
cmd.exe /d /c "node.exe node_modules\@playwright\test\cli.js test -c e2e-real/playwright.config.ts $filter > $env:JNL_TEST_ROOT\browser.log 2>&1"
$rc = $LASTEXITCODE
Get-Content "$env:JNL_TEST_ROOT\browser.log" -Tail 24
exit $rc
