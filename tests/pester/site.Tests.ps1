#Requires -Modules @{ ModuleName = 'Pester'; RequiredVersion = '6.2.0' }
<#
  Checks of the site as it is deployed: .github/build-site.ps1 fills a temporary folder, as pages.yml does, and the
  tests look at what is in it. This also runs before every release, which deploys the site after it has made the tag.
  Nothing here builds the program.
#>

BeforeAll {
    $script:Repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $script:Site = Join-Path ([IO.Path]::GetTempPath()) ('wslbin-site-tests-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:Site | Out-Null
    $releases = Join-Path $script:Site 'releases.json'
    '{ "schema": 1, "latest": "9.8.7", "releases": [ { "version": "9.8.7", "published": "2099-01-02T03:04:05Z" } ] }' | Set-Content -LiteralPath $releases
    & (Join-Path $script:Repo '.github/build-site.ps1') -Output $script:Site -Releases $releases
    $script:Address = 'https://quatrebi.github.io/wslbin/'
    $script:Pages = @{}   # path in the site -> text
    foreach ($f in Get-ChildItem -LiteralPath $script:Site -Recurse -File -Filter *.html | Where-Object Name -ne '404.html') {
        $script:Pages[[IO.Path]::GetRelativePath($script:Site, $f.FullName).Replace('\', '/')] = [IO.File]::ReadAllText($f.FullName)
    }
    function Get-SiteFile([string]$Url) { $Url.Substring($script:Address.Length) -replace '(^|/)$', '$1index.html' }
}

AfterAll {
    if ($script:Site -and (Test-Path -LiteralPath $script:Site)) { Remove-Item -LiteralPath $script:Site -Recurse -Force }
}

Describe 'site' {
    It 'has these files and no others (a deployment replaces the whole site: what is not here is gone)' {
        $files = Get-ChildItem -LiteralPath $script:Site -Recurse -File | ForEach-Object { [IO.Path]::GetRelativePath($script:Site, $_.FullName).Replace('\', '/') } | Sort-Object
        $files | Should -Be (@('404.html', 'docs/modes.html', 'docs/paths.html', 'docs/troubleshooting.html', 'index.html', 'install.ps1', 'llms.txt', 'og.png',
                'releases.json', 'ru/docs/modes.html', 'ru/docs/paths.html', 'ru/docs/troubleshooting.html', 'ru/index.html', 'sitemap.xml') | Sort-Object)
        (Get-FileHash -LiteralPath (Join-Path $script:Site 'install.ps1')).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $script:Repo 'site/install.ps1')).Hash
    }
    It 'every page has one title, description and h1, its own canonical address, and names both languages' {
        foreach ($path in $script:Pages.Keys) {
            $html = $script:Pages[$path]
            foreach ($once in '<title>[^<]', '<meta name="description" content="[^"]', '<h1[ >]', '<link rel="canonical" ') { [regex]::Matches($html, $once).Count | Should -Be 1 -Because "$path, $once" }
            Get-SiteFile ([regex]::Match($html, '<link rel="canonical" href="([^"]+)"').Groups[1].Value) | Should -Be $path
            $en = $path -replace '^ru/', ''
            [regex]::Matches($html, 'hreflang="(en|ru|x-default)" href="(https:[^"]+)"') | ForEach-Object { $_.Groups[1].Value + ' ' + (Get-SiteFile $_.Groups[2].Value) } |
                Should -Be @("en $en", "ru ru/$en", "x-default $en") -Because $path
        }
    }
    It 'every link inside the site leads to a file of it' {
        foreach ($path in $script:Pages.Keys) {
            foreach ($m in [regex]::Matches($script:Pages[$path], '(?:href="|fetch\('')(?!https?:|data:|#)([^"''#]+)')) {
                $target = Join-Path $script:Site (Split-Path -Parent $path) $m.Groups[1].Value
                if ($target -match '[\\/]$') { $target = Join-Path $target 'index.html' }
                Test-Path -LiteralPath $target -PathType Leaf | Should -BeTrue -Because "$path links to $($m.Groups[1].Value)"
            }
        }
    }
    It 'a documentation page has the whole text of its help topic' {
        foreach ($path in $script:Pages.Keys -like '*docs/*') {
            $lang = if ($path -like 'ru/*') { 'ru' } else { 'en' }
            $main = [regex]::Match($script:Pages[$path], '(?s)<main>(.*)</main>').Groups[1].Value
            $shown = [Net.WebUtility]::HtmlDecode(($main -replace '<[^>]+>', ' ')) -replace '\s+', ''
            $shown | Should -BeExactly ([IO.File]::ReadAllText((Join-Path $script:Repo "docs/$lang/$([IO.Path]::GetFileNameWithoutExtension($path)).txt")) -replace '(?m)^  - ' -replace '\s+', '') -Because $path   # (a list has bullets for the dashes)
        }
    }
    It 'the landing pages describe the program and its latest release in JSON-LD' {
        foreach ($path in 'index.html', 'ru/index.html') {
            $json = [regex]::Match($script:Pages[$path], '(?s)<script type="application/ld\+json">(.*?)</script>').Groups[1].Value | ConvertFrom-Json
            $json.'@type' | Should -Be 'SoftwareApplication'
            $json.softwareVersion | Should -Be '9.8.7'
        }
    }
    It 'sitemap.xml lists every page and nothing else' {
        $xml = [xml][IO.File]::ReadAllText((Join-Path $script:Site 'sitemap.xml'))
        $xml.urlset.url.loc | ForEach-Object { Get-SiteFile $_ } | Sort-Object | Should -Be ($script:Pages.Keys | Sort-Object)
    }
    It '404.html is a noindex page with a way back to the landing page' {
        $page = [IO.File]::ReadAllText((Join-Path $script:Site '404.html'))
        $page | Should -Match '<meta name="robots" content="noindex"'
        $page | Should -Match 'href="https://quatrebi\.github\.io/wslbin/"'
    }
    It 'og.png is a PNG of 1200x630, the size that the pages say' {
        $b = [IO.File]::ReadAllBytes((Join-Path $script:Site 'og.png'))
        [Convert]::ToHexString($b[0..7]) | Should -Be '89504E470D0A1A0A'
        [Convert]::ToHexString($b[16..23]) | Should -Be '000004B000000276'
    }
}
