param([string] $TestRoot = (Join-Path $env:TEMP 'jnl-real'))
$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User'); foreach ($n in 'HTTP_PROXY','HTTPS_PROXY','NO_PROXY') { Set-Item "env:$n" ([Environment]::GetEnvironmentVariable($n,'User')) }
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
$env:JNL_TEST_ROOT = (New-Item -ItemType Directory -Force $TestRoot).FullName
$env:JNL_LATENCY = '1'
$env:NO_COLOR = '1'
cmd.exe /d /c "node.exe node_modules\@playwright\test\cli.js test -c e2e-real/playwright.config.ts > $env:JNL_TEST_ROOT\browser.log 2>&1"
$rc = $LASTEXITCODE
Get-Content "$env:JNL_TEST_ROOT\browser.log" -Tail 24
exit $rc
