"""Refresh just the Win32 headers, x64 static loader and their licence."""
from hashlib import sha256
from io import BytesIO
from pathlib import Path
from urllib.request import urlopen
from zipfile import ZipFile

version = "1.0.3650.58"
digest = "911a472128c82ac8baa0c486c23342cc9dd6e7dc50d754e676726642ca065c60"
destination = Path(__file__).resolve().parents[1] / "Vendor" / "WebView2"
url = (f"https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/{version}/"
       f"microsoft.web.webview2.{version}.nupkg")
with urlopen(url, timeout=60) as response:
    package = response.read()
if sha256(package).hexdigest() != digest:
    raise SystemExit("WebView2 NuGet SHA-256 mismatch")
with ZipFile(BytesIO(package)) as archive:
    for path in ["LICENSE.txt", "build/native/include/WebView2.h",
                 "build/native/include/WebView2EnvironmentOptions.h",
                 "build/native/x64/WebView2LoaderStatic.lib"]:
        file = destination / path.removeprefix("build/native/")
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(archive.read(path))
