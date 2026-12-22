#Requires -Version 7.0
<#
.SYNOPSIS
    Builds the site into a folder: everything that is published except releases.json.

.DESCRIPTION
    pages.yml publishes the folder that this script fills, and the tests (tests/pester/site.Tests.ps1) and a
    local preview run the same script, so what is looked at is what is deployed.

    There is one source for each text, and nothing generated is in git:
      site/pages.json   the pages: path, title and description of each, in English and Russian. The list also gives
                        the hreflang links, the sitemap and the links between the pages of the documentation.
      site/index.html   the landing page in both languages: <span data-l="en">..</span><span data-l="ru">..</span>.
                        index.html gets the first of each pair, ru/index.html the second.
      site/doc.html     the frame of a documentation page; its text is docs/<language>/<topic>.txt, the same file
                        that "wslbin --help <topic>" prints.
    Copied as they are, by name: site/install.ps1, site/404.html, site/og.png and llms.txt. Anything else in site/
    is not published.

    Whatever is wrong stops the script, so that a deployment fails and the site stays as it is: a text without its
    translation, a {{token}} without a value, a file that is missing.

.EXAMPLE
    ./.github/build-site.ps1 -Output out/site
    Builds the site for a look at it (out/ is not in git).
#>
param(
    [Parameter(Mandatory = $true)][string]$Output,
    # releases.json: its "latest" becomes the softwareVersion of the landing pages. Without it there is none.
    [string]$Releases
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$site = 'https://quatrebi.github.io/wslbin/'
$languages = 'en', 'ru'

function Read-Text([string]$Path) { [IO.File]::ReadAllText((Join-Path $repo $Path)).Replace("`r`n", "`n") }
function Write-Page([string]$Path, [string]$Text) {
    $file = Join-Path $outputFolder $Path
    New-Item -ItemType Directory -Path (Split-Path -Parent $file) -Force | Out-Null
    [IO.File]::WriteAllText($file, $Text, [Text.UTF8Encoding]::new($false))
}

# The date of the last commit that changed a file, or nothing when git cannot tell: in a shallow clone every file
# seems to be of the last commit, and a wrong <lastmod> is worse than none (Google stops trusting the sitemap).
function Get-ChangeDate([string]$Path) {
    if ($shallow -ne 'false') { return '' }
    [string](git -C $repo log -1 --format=%cs -- $Path)
}

# The text of a help topic as HTML. Its layout says what is what:
#   the first line                             the title of the page
#   a line at the margin, indented text below  a heading; "1. ..." is a step
#   "  - ..."                                  a list
#   two spaces or more inside a line           a table: kept as it is, like examples of code (six spaces)
#   "  title" with six spaces below it         a cause and its explanation (only in a section that starts that way)
# No text may be lost whatever the layout is: tests/pester/site.Tests.ps1 compares the page with the file.
function ConvertTo-DocHtml([string]$Text) {
    $html = [Collections.Generic.List[string]]::new()
    $encode = { param($s) [Net.WebUtility]::HtmlEncode($s) }
    $example = {   # lines kept as they are, without the indent that all of them have
        param($l)
        $indent = ($l | ForEach-Object { $_.Length - $_.TrimStart(' ').Length } | Measure-Object -Minimum).Minimum
        & $encode (($l | ForEach-Object { $_.Substring($indent) }) -join "`n")
    }
    $blocks = $Text.Trim("`n") -replace '\n(?=\d+\. )', "`n`n" -split "\n{2,}"   # (each step is a block of its own)
    $html.Add("<h1>$(& $encode $blocks[0])</h1>")
    foreach ($block in $blocks | Select-Object -Skip 1) {
        $lines = @($block -split "`n")
        if ($lines[0] -notmatch '^ ') {
            $indented = $lines.Count -gt 1 -and $lines[1] -match '^ '
            if (-not $indented) {
                # a paragraph, and the example below it if there is one
                $text = @($lines | Where-Object { $_ -notmatch '^ ' }); $code = @($lines | Where-Object { $_ -match '^ ' })
                $html.Add("<p>$(& $encode ($text -join "`n"))</p>")
                if ($code) { $html.Add("<pre>$(& $example $code)</pre>") }
                continue
            }
            if ($lines[0] -match '^\d+\. ') {
                $html.Add("<p><strong>$(& $encode $lines[0])</strong><br>`n$(& $encode (($lines | Select-Object -Skip 1) -join "`n"))</p>")
                continue
            }
            $html.Add("<h2>$(& $encode $lines[0])</h2>")
            $lines = @($lines | Select-Object -Skip 1)
        }
        $causes = $lines.Count -gt 1 -and $lines[0] -match '^  [^ -].*[^.:]$' -and $lines[1] -match '^ {6}'
        # runs of lines of one kind
        $runs = [Collections.Generic.List[object]]::new()
        foreach ($line in $lines) {
            $last = if ($runs.Count) { $runs[$runs.Count - 1] } else { $null }
            $kind = if ($line -match '\S {2,}\S') { 'pre' }
                    elseif ($last -and $last.Kind -eq 'pre' -and $line -match '^ {8}') { 'pre' }
                    elseif ($line -match '^  - ') { 'li' }
                    elseif ($last -and $last.Kind -eq 'li' -and $line -match '^ {4}\S') { 'li+' }
                    elseif ($causes -and $line -match '^  \S') { 'h3' }
                    elseif (-not $causes -and $line -match '^ {6}') { 'pre' }
                    else { 'p' }
            if ($kind -eq 'li+') { $last.Lines.Add($line.Trim()) }
            elseif ($last -and $last.Kind -eq $kind -and $kind -in 'pre', 'p') { $last.Lines.Add($(if ($kind -eq 'p') { $line.Trim() } else { $line })) }
            else {
                $run = [pscustomobject]@{ Kind = $kind; Lines = [Collections.Generic.List[string]]::new() }
                $run.Lines.Add($(switch ($kind) { 'pre' { $line } 'li' { $line.Substring(4) } default { $line.Trim() } }))
                $runs.Add($run)
            }
        }
        $inList = $false
        foreach ($run in $runs) {
            if (($run.Kind -eq 'li') -ne $inList) { $inList = -not $inList; $html.Add($(if ($inList) { '<ul>' } else { '</ul>' })) }
            $text = if ($run.Kind -eq 'pre') { & $example $run.Lines } else { & $encode ($run.Lines -join "`n") }
            $html.Add("<$($run.Kind)>$text</$($run.Kind)>")
        }
        if ($inList) { $html.Add('</ul>') }
    }
    $html -join "`n"
}

# --- what is read once
$outputFolder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
$pages = @(Read-Text 'site/pages.json' | ConvertFrom-Json)
$index = Read-Text 'site/index.html'
$frame = Read-Text 'site/doc.html'
$version = $published = ''
if ($Releases) {
    $list = Get-Content -LiteralPath $Releases -Raw | ConvertFrom-Json
    $version = [string]$list.latest
    # (a DateTime in PowerShell 7: the date is written out, not left to the culture)
    if ($version) { $published = ([datetime]$list.releases[0].published).ToUniversalTime().ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }
}
$shallow = [string](git -C $repo rev-parse --is-shallow-repository)
if ($shallow -ne 'false') { Write-Warning 'No whole git history here: the sitemap gets no <lastmod>.' }

# --- the files that are published as they are
New-Item -ItemType Directory -Path $outputFolder -Force | Out-Null
foreach ($file in 'site/install.ps1', 'site/404.html', 'site/og.png', 'llms.txt') {
    Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $outputFolder
}

# --- the pages
$prefix = @{ en = ''; ru = 'ru/' }
$urls = [Collections.Generic.List[string]]::new()
foreach ($page in $pages) {
    # the page of each language: index.html is the folder itself
    $address = @{}
    foreach ($l in $languages) { $address[$l] = $site + $prefix[$l] + ($page.path -replace '(^|/)index\.html$', '$1') }
    $alternates = @(foreach ($l in $languages) { "<link rel=`"alternate`" hreflang=`"$l`" href=`"$($address[$l])`">" }) +
        "<link rel=`"alternate`" hreflang=`"x-default`" href=`"$($address['en'])`">" -join "`n"

    foreach ($l in $languages) {
        $other = if ($l -eq 'en') { 'ru' } else { 'en' }
        $path = $prefix[$l] + $page.path
        $up = '../' * ($path.Split('/').Count - 1)
        foreach ($text in $page.$l.title, $page.$l.description) {
            if (-not $text -or $text -match '["<>&\\]') { throw "site/pages.json, $($page.path) ($l): a title or description is missing or has one of `" < > & \ in it: $text" }
        }
        $values = [ordered]@{
            lang = $l; other = $other
            title = $page.$l.title; description = $page.$l.description
            url = $address[$l]; alternates = $alternates
            locale = @{ en = 'en_US'; ru = 'ru_RU' }[$l]
            root = $up                                                          # the folder of the site
            home = if ($page.path -like '*/*') { '../' } else { './' }                 # the landing page of this language
            other_href = $up + $address[$other].Substring($site.Length)
            other_name = @{ en = 'English'; ru = 'Русский' }[$other]
            other_code = $other.ToUpperInvariant()
        }
        if (-not $values.other_href) { $values.other_href = './' }

        if ($page.path -eq 'index.html') {
            $html = $index
            $source = 'site/index.html'
            # no release yet, no softwareVersion
            if ($version) { $values.version = $version } else { $html = $html -replace '(?m)^.*\{\{version\}\}.*\n', '' }
        }
        else {
            $html = $frame
            $source = "docs/$l/$([IO.Path]::GetFileNameWithoutExtension($page.path)).txt"
            $values.source = $source
            $values.topic = [IO.Path]::GetFileNameWithoutExtension($page.path)
            $values.links = @(foreach ($p in $pages | Where-Object { $_.path -like 'docs/*' }) {
                    $here = if ($p.path -eq $page.path) { ' aria-current="page"' } else { '' }
                    "<li><a href=`"$(Split-Path -Leaf $p.path)`"$here>$($p.$l.title)</a></li>"
                }) -join "`n"
            $body = ConvertTo-DocHtml (Read-Text $source)
            foreach ($p in $pages | Where-Object { $_.path -like 'docs/*' -and $_.path -ne $page.path }) {
                $topic = [IO.Path]::GetFileNameWithoutExtension($p.path)
                $body = $body.Replace("wslbin --help $topic", "<a href=`"$topic.html`">wslbin --help $topic</a>")
            }
            $values.body = $body
        }

        # (the comment at the top of a source is for who edits it)
        $html = $html -replace '(?s)\A(<!doctype html>\n)<!--.*?-->\n', '$1'
        # one of each pair of texts, and the label of an element in the language of the page
        $html = [regex]::Replace($html, '(?s)<span data-l="en">(.*?)</span>\s*<span data-l="ru">(.*?)</span>', { param($m) $m.Groups[$(if ($l -eq 'en') { 1 } else { 2 })].Value })
        $html = [regex]::Replace($html, '<[^>]* data-label-en="([^"]*)" data-label-ru="([^"]*)"[^>]*>', {
                param($m)
                $label = $m.Groups[$(if ($l -eq 'en') { 1 } else { 2 })].Value
                $tag = $m.Value -replace ' data-label-(en|ru)="[^"]*"', ''
                [regex]::Replace($tag, '(?<= (aria-label|title)=")[^"]*', { $label })
            })
        if ($html -match 'data-l(abel)?(-en|-ru|=)') { throw "site/, page $path`: a text without its pair in the other language, near: $($html.Substring([Math]::Max(0, $html.IndexOf($Matches[0]) - 60), 160))" }
        foreach ($name in $values.Keys) { $html = $html.Replace("{{$name}}", $values[$name]) }
        if ($html -match '\{\{\w+\}\}') { throw "site/, page $path`: $($Matches[0]) has no value." }
        Write-Page $path $html

        $date = Get-ChangeDate $source
        if ($date -and $page.path -eq 'index.html' -and $published -gt $date) { $date = $published }   # a release changes softwareVersion
        $urls.Add("  <url>`n    <loc>$($address[$l])</loc>`n$(if ($date) { "    <lastmod>$date</lastmod>`n" })  </url>")
    }
}
Write-Page 'sitemap.xml' ("<?xml version=`"1.0`" encoding=`"UTF-8`"?>`n<urlset xmlns=`"http://www.sitemaps.org/schemas/sitemap/0.9`">`n" + ($urls -join "`n") + "`n</urlset>`n")
