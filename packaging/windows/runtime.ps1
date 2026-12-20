# Only for fresh Windows CI runners without the Evergreen Runtime.
$ErrorActionPreference = 'Stop'
$key = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
foreach ($root in 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE') {
    $version = (Get-ItemProperty "$root\$key" -ErrorAction SilentlyContinue).pv
    if ($version -and $version -ne '0.0.0.0') {
        Write-Host "Using Evergreen $version"
        return
    }
}
$setup = "$env:RUNNER_TEMP\MicrosoftEdgeWebview2Setup.exe"
Invoke-WebRequest 'https://msedge.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/4bc20d94-f9f6-4fe1-bc75-0d3a6987e74e/MicrosoftEdgeWebview2Setup.exe' -OutFile $setup
if ((Get-FileHash $setup).Hash -ne '8d44f412d5e751fa5b8c894c4454897f575a9be2872d6a50a50df41bf9639309') {
    throw "WebView2 bootstrapper SHA-256 mismatch"
}
$installer = Start-Process $setup -ArgumentList '/silent','/install' -Wait -PassThru
if ($installer.ExitCode) { throw "WebView2 install failed ($($installer.ExitCode))" }
