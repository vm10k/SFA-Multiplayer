@echo off
setlocal
set "SELF=%~f0"
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "try { $code = [System.IO.File]::ReadAllText($env:SELF) -replace '(?s)^.*?#:PS_START\r?\n',''; Invoke-Expression $code } catch { Write-Host $_ -ForegroundColor Red; Write-Host $_.ScriptStackTrace -ForegroundColor DarkRed }"
echo.
pause
exit /b
#:PS_START

$ErrorActionPreference = "Stop"
$utf8 = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Drawing

$dropDir = (Get-Location).Path
$gameDir = $null
foreach ($cand in @($dropDir, (Join-Path $dropDir "SFA"), (Split-Path $dropDir -Parent))) {
    if ($cand -and (Test-Path (Join-Path $cand "script\init.js"))) {
        $gameDir = $cand
        break
    }
}
if (-not $gameDir) {
    Write-Host "ERROR: Could not find game folder containing script\init.js!" -ForegroundColor Red
    return
}

$scriptDir = Join-Path $gameDir "script"
$initPath  = Join-Path $scriptDir "init.js"
$initRaw   = [System.IO.File]::ReadAllText($initPath)

Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "      SMART FOLDER HERO IMPORTER (WESKER ENGINE)       " -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan

$foundList = @()
Get-ChildItem $dropDir -Directory | Where-Object { $_.FullName -ne $gameDir } | ForEach-Object {
    $sub = $_
    $pjs = Get-ChildItem $sub.FullName -Filter "player-*.js" -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -notlike "*-spritedata.js" -and $_.Name -notlike "*.bak"
    } | Select-Object -First 1

    if ($pjs -and ($pjs.Name -match '^player-([a-z0-9_]+)\.js$')) {
        $cid = $Matches[1].ToLower()
        $installed = ($initRaw -match "CHARACTERS\.$($cid.ToUpper())\b")
        $foundList += [PSCustomObject]@{ Id = $cid; Folder = $sub.FullName; FolderRel = $sub.Name; Installed = $installed }
    }
}

if ($foundList.Count -eq 0) {
    Write-Host "No character folders found in $dropDir." -ForegroundColor Yellow
    return
}

Write-Host "Found character folder(s):" -ForegroundColor Green
for ($i = 0; $i -lt $foundList.Count; $i++) {
    $item = $foundList[$i]
    $tag = if ($item.Installed) { "[In game - will update & repair]" } else { "[NEW]" }
    Write-Host ("  [{0}] {1,-14} (from .\{2}\)  {3}" -f ($i + 1), $item.Id, $item.FolderRel, $tag)
}
Write-Host "  [A] Import/Update ALL folders above" -ForegroundColor Yellow

$choice = (Read-Host "`nChoose number or 'A' (press Enter for 'A')").Trim()
if (-not $choice) { $choice = "A" }

if ($choice -match '^[Aa]$') {
    $targets = $foundList
} elseif ($choice -match '^\d+$' -and [int]$choice -ge 1 -and [int]$choice -le $foundList.Count) {
    $targets = @($foundList[[int]$choice - 1])
} else {
    Write-Host "Invalid selection." -ForegroundColor Red; return
}

function Backup-And-Save($path, $text) {
    if ((Test-Path $path) -and -not (Test-Path "$path.bak")) { Copy-Item $path "$path.bak" }
    [System.IO.File]::WriteAllText($path, $text, $utf8)
}

function Strip-BackgroundIfOpaque($pngPath) {
    if (-not (Test-Path $pngPath)) { return }
    $src = [System.Drawing.Bitmap]::FromFile($pngPath)
    try {
        $corner = $src.GetPixel(0, 0)
        if ($corner.A -lt 200) {
            Write-Host "  [OK] Transparent background verified" -ForegroundColor DarkGray
            return
        }
        $w = $src.Width; $h = $src.Height
        $bmp = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.DrawImage($src, 0, 0, $w, $h)
        $g.Dispose(); $src.Dispose(); $src = $null

        $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
        $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadWrite, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
        $bytes = New-Object byte[] ($data.Stride * $h)
        [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)

        $cR = [int]$corner.R; $cG = [int]$corner.G; $cB = [int]$corner.B
        $tolSq = 900
        for ($i = 0; $i -lt $bytes.Length; $i += 4) {
            $db = [int]$bytes[$i] - $cB; $dg = [int]$bytes[$i+1] - $cG; $dr = [int]$bytes[$i+2] - $cR
            if (($dr*$dr + $dg*$dg + $db*$db) -le $tolSq) { $bytes[$i+3] = 0 }
        }
        [System.Runtime.InteropServices.Marshal]::Copy($bytes, 0, $data.Scan0, $bytes.Length)
        $bmp.UnlockBits($data)
        $bmp.Save($pngPath, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        Write-Host "  [OK] Auto-stripped solid background -> transparent PNG" -ForegroundColor Green
    } finally {
        if ($src) { $src.Dispose() }
    }
}

function Crop-PortraitFromSheet($sheetPath, $spriteDataText, $outPath) {
    if (-not (Test-Path $sheetPath)) { return }
    $weskerPortrait = Join-Path $gameDir "images\misc\misc\nc_albertwesker.png"
    $isPlaceholder = (Test-Path $outPath) -and (Test-Path $weskerPortrait) -and ((Get-Item $outPath).Length -eq (Get-Item $weskerPortrait).Length)
    if ((Test-Path $outPath) -and -not $isPlaceholder) { return }

    if ($spriteDataText -match 'stance-0\.png["'']\s*,\s*["''][^"'']+["'']\s*,\s*["'']-?(\d+)px["'']\s*,\s*["'']-?(\d+)px["'']\s*,\s*["''](\d+)px["'']\s*,\s*["''](\d+)px["'']') {
        $sx = [int]$Matches[1]; $sy = [int]$Matches[2]; $sw = [int]$Matches[3]; $sh = [int]$Matches[4]
        $src = [System.Drawing.Bitmap]::FromFile($sheetPath)
        try {
            $cropSize = [Math]::Min($src.Width - $sx, [Math]::Max($sw, [int]($sh * 0.65)))
            $cropH = [Math]::Min($src.Height - $sy, $cropSize)
            if ($cropSize -gt 10 -and $cropH -gt 10) {
                $outBmp = New-Object System.Drawing.Bitmap(128, 128, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
                $g = [System.Drawing.Graphics]::FromImage($outBmp)
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
                $g.DrawImage($src, (New-Object System.Drawing.Rectangle(0, 0, 128, 128)), $sx, $sy, $cropSize, $cropH, [System.Drawing.GraphicsUnit]::Pixel)
                $g.Dispose()
                $outBmp.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
                $outBmp.Dispose()
                Write-Host "  [OK] Auto-cropped real portrait -> $([System.IO.Path]::GetFileName($outPath))" -ForegroundColor Green
                return
            }
        } finally { $src.Dispose() }
    }
}

foreach ($t in $targets) {
    $CharLower   = $t.Id
    $CharUpper   = $CharLower.ToUpper()
    $CharCap     = $CharLower.Substring(0,1).ToUpper() + $CharLower.Substring(1)
    $DisplayName = $CharCap
    $srcFolder   = $t.Folder

    Write-Host "`n>>> Importing/Repairing '$DisplayName' from .\$($t.FolderRel)\ ..." -ForegroundColor Cyan

    $logicJs  = Join-Path $scriptDir "player-$CharLower.js"
    $spriteJs = Join-Path $scriptDir "player-$CharLower-spritedata.js"
    $imgDir1  = Join-Path $gameDir "images\misc\$CharLower"
    $imgDir2  = Join-Path $gameDir "images\misc\${CharLower}2"
    New-Item -ItemType Directory -Force -Path $imgDir1, $imgDir2 | Out-Null

    $srcLogic = Join-Path $srcFolder "player-$CharLower.js"
    $srcSd    = Join-Path $srcFolder "player-$CharLower-spritedata.js"
    if (Test-Path $srcLogic) { Copy-Item $srcLogic $logicJs -Force; Write-Host "  [OK] Copied player-$CharLower.js" -ForegroundColor Green }
    if (Test-Path $srcSd)    { Copy-Item $srcSd $spriteJs -Force; Write-Host "  [OK] Copied player-$CharLower-spritedata.js" -ForegroundColor Green }

    $pngCand = @(
        (Join-Path $srcFolder "sprites.png"),
        (Join-Path $srcFolder "$CharLower.png"),
        (Get-ChildItem $srcFolder -Filter *.png -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "nc_*" } | Select-Object -First 1 | ForEach-Object { $_.FullName })
    ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

    if ($pngCand) {
        Copy-Item $pngCand (Join-Path $imgDir1 "sprites.png") -Force
        Write-Host "  [OK] Copied $([System.IO.Path]::GetFileName($pngCand)) -> images\misc\$CharLower\sprites.png" -ForegroundColor Green
    }
    if (Test-Path (Join-Path $imgDir1 "sprites.png")) {
        Strip-BackgroundIfOpaque (Join-Path $imgDir1 "sprites.png")
        Copy-Item (Join-Path $imgDir1 "sprites.png") (Join-Path $imgDir2 "sprites.png") -Force
    }

    $customPortrait = Join-Path $srcFolder "nc_$CharLower.png"
    $destPortrait   = Join-Path $gameDir "images\misc\misc\nc_$CharLower.png"
    if (Test-Path $customPortrait) { Copy-Item $customPortrait $destPortrait -Force }

    foreach ($d in @($imgDir1, $imgDir2)) {
        foreach ($req in @("misc-sprites.png", "trail-sprites.png", "projectiles.png")) {
            if (-not (Test-Path (Join-Path $d $req))) {
                $ref = @((Join-Path $gameDir "images\misc\albertwesker\$req"), (Join-Path $gameDir "images\misc\ryu\$req")) | Where-Object { Test-Path $_ } | Select-Object -First 1
                if ($ref) { Copy-Item $ref (Join-Path $d $req) }
            }
        }
    }
    $audioDir = Join-Path $scriptDir "audio"
    if (Test-Path $audioDir) {
        Get-ChildItem $audioDir -Filter "albertwesker*" | ForEach-Object {
            $dest = Join-Path $audioDir ($_.Name -replace '^albertwesker', $CharLower)
            if (-not (Test-Path $dest)) { Copy-Item $_.FullName $dest }
        }
    }

    $sdText = ""
    if (Test-Path $spriteJs) {
        $sdText = [System.IO.File]::ReadAllText($spriteJs)
        $sdText = $sdText -replace '(?m)^window\.Create[A-Za-z0-9_]*SpriteData\s*=.*$', ''
        if ($sdText -match '(?:var\s+)?(Create[A-Za-z0-9_]+SpriteData)\s*=\s*function') {
            $sdText = $sdText.Replace($Matches[1], "Create${CharCap}SpriteData")
        }
        $sdText = $sdText -replace 'images/misc/[^/"'']+/(?:x-|r-)?', "images/misc/$CharLower/"
        $sdText = $sdText.TrimEnd() + "`r`nwindow.Create${CharCap}SpriteData = Create${CharCap}SpriteData;`r`nwindow.Create${CharLower}SpriteData = Create${CharCap}SpriteData;`r`nwindow.Create${CharLower}2SpriteData = Create${CharCap}SpriteData;`r`n"
        Backup-And-Save $spriteJs $sdText
        Write-Host "  [OK] Fixed paths & exports in player-$CharLower-spritedata.js" -ForegroundColor Green
    }

    if (Test-Path $logicJs) {
        $pj = [System.IO.File]::ReadAllText($logicJs)
        $pj = $pj -replace '(?m)^window\.create[A-Za-z0-9_]+\s*=.*$', ''
        if ($pj -match '(?:var\s+)?(create[A-Za-z0-9_]+)\s*=\s*function\s*\(\s*user\s*\)') {
            $pj = $pj.Replace($Matches[1], "create$CharCap")
        }
        $pj = $pj -replace 'new\s+Player\s*\(\s*["''][^"'']+["'']', "new Player(""$CharLower"""
        $pj = $pj -replace 'player\.Folder\s*=\s*["''][^"'']+["'']', "player.Folder = ""$CharLower"""
        $pj = $pj -replace 'var\s+folder\s*=\s*["'']images/misc/[^"'']+["'']', "var folder = ""images/misc/$CharLower"""
        $pj = $pj.TrimEnd() + "`r`nwindow.create$CharCap = create$CharCap;`r`nwindow.create$CharLower = create$CharCap;`r`nwindow.create${CharCap}2 = create$CharCap;`r`nwindow.create${CharLower}2 = create$CharCap;`r`n"
        Backup-And-Save $logicJs $pj
        Write-Host "  [OK] Fixed folder/player name in player-$CharLower.js" -ForegroundColor Green
    }

    Crop-PortraitFromSheet (Join-Path $imgDir1 "sprites.png") $sdText $destPortrait

    $constFile = Get-ChildItem (Join-Path $scriptDir "*.js") | Where-Object { ([System.IO.File]::ReadAllText($_.FullName)) -match 'var\s+CHARACTERS\s*=' } | Select-Object -First 1
    if ($constFile) {
        $c = [System.IO.File]::ReadAllText($constFile.FullName)
        if ($c -notmatch "\b${CharUpper}\b") {
            $nums = [regex]::Match($c, 'var\s+CHARACTERS\s*=\s*\{([\s\S]*?)\};').Groups[1].Value
            $maxId = 15
            [regex]::Matches($nums, ':\s*(\d+)') | ForEach-Object { $v = [int]$_.Groups[1].Value; if ($v -gt $maxId) { $maxId = $v } }
            $nextId = $maxId + 1
            $c = [regex]::Replace($c, '(var\s+CHARACTERS\s*=\s*\{[\s\S]*?)(\r?\n\s*\};)', "`$1`r`n    ,${CharUpper}:$nextId`$2")
            Backup-And-Save $constFile.FullName $c
        }
    }

    $userFile = Get-ChildItem (Join-Path $scriptDir "*.js") | Where-Object { ([System.IO.File]::ReadAllText($_.FullName)) -match 'User\.prototype\.setChar' } | Select-Object -First 1
    if ($userFile) {
        $u = [System.IO.File]::ReadAllText($userFile.FullName)
        if ($u -notmatch "CHARACTERS\.${CharUpper}\b") {
            $u = $u -replace '(case\s+CHARACTERS\.ALBERTWESKER\s*:\s*\{\s*name\s*=\s*"albertwesker";\s*break;\s*\})', "`$1`r`n        case CHARACTERS.${CharUpper}: { name = ""$CharLower""; break; }"
            $u = $u -replace '(case\s+"homelander_selected"\s*:\s*this\.Selected\s*=\s*CHARACTERS\.HOMELANDER;\s*break;)', "`$1`r`n            case ""${CharLower}_selected"": this.Selected = CHARACTERS.${CharUpper}; break;"
            $u = $u -replace '(case\s+"albertwesker"\s*:\s*\{\s*this\.setPositionValues\([^\)]+\);\s*break;\s*\})', "`$1`r`n        case ""${CharLower}"": { this.setPositionValues(""7px"", ""17px"", ""10px"", ""0px"", -36, 17); break; }"
            $u = $u -replace '(case\s+CHARACTERS\.ALBERTWESKER\s*:\s*\{\s*this\.CurrentStance\s*=\s*"albertwesker";\s*break;\s*\})', "`$1`r`n        case CHARACTERS.${CharUpper}: { this.CurrentStance = ""$CharLower""; break; }"
            $u = $u -replace '(case\s+CHARACTERS\.ALBERTWESKER\s*:\s*\{\s*retVal\s*=\s*\([^\)]+\)\(this\);\s*break;\s*\})', "`$1`r`n        case CHARACTERS.${CharUpper}: { retVal = (window.create${CharCap} || window.create${CharLower})(this); break; }"
            Backup-And-Save $userFile.FullName $u
        }
    }

    $init = [System.IO.File]::ReadAllText($initPath)
    if ($init -notmatch "CHARACTERS\.${CharUpper}\b") {
        $init = $init -replace '(case\s+"albertwesker":\s*return\s+CHARACTERS\.ALBERTWESKER;)', "`$1`r`n        case ""$CharLower"": return CHARACTERS.${CharUpper};"
        $init = $init -replace '("albertwesker":\s*"images/misc/misc/nc_albertwesker\.png",)', "`$1`r`n    ""$CharLower"": ""images/misc/misc/nc_$CharLower.png"","
        $init = $init -replace '(if\s*\(name\.toLowerCase\(\)\s*===\s*"albertwesker"\)\s*return\s*"WESKER";)', "`$1`r`n    if (name.toLowerCase() === ""$CharLower"") return ""$CharUpper"";"
        $leftCount  = ([regex]::Match($init, 'var\s+leftColChars\s*=\s*\[([^\]]+)\]').Groups[1].Value -split ',').Count
        $rightCount = ([regex]::Match($init, 'var\s+rightColChars\s*=\s*\[([^\]]+)\]').Groups[1].Value -split ',').Count
        if ($leftCount -lt $rightCount) { $init = [regex]::Replace($init, '(var\s+leftColChars\s*=\s*\[[^\]]+?)(\];)', "`$1, ""$CharLower""`$2") }
        else { $init = [regex]::Replace($init, '(var\s+rightColChars\s*=\s*\[[^\]]+?)(\];)', "`$1, ""$CharLower""`$2") }
        $init = $init -replace '(Player\.prototype\.loadAssets\("albertwesker",\s*"albertwesker2",\s*true\);)', "`$1`r`n        Player.prototype.loadAssets(""$CharLower"", ""$CharLower"", true);`r`n        Player.prototype.loadAssets(""$CharLower"", ""${CharLower}2"", true);"
        $init = $init -replace '("albertwesker":\s*\{\s*name:\s*"Wesker",\s*img:\s*"images/misc/misc/nc_albertwesker\.png"\s*\},)', "`$1`r`n    ""$CharLower"": { name: ""$DisplayName"", img: ""images/misc/misc/nc_$CharLower.png"" },"
        $init = [regex]::Replace($init, '(if\s*\(window\.vsComActiveSlot\s*===\s*"p1"\)\s*\{\s*rosterKeys\s*=\s*\[[^\]]+?)(,\s*"random"\];)', "`$1, ""$CharLower""`$2")
        $init = [regex]::Replace($init, '(window\.showMyProfileModal[\s\S]*?var\s+rosterKeys\s*=\s*\[[^\]]+?)(\];)', "`$1, ""$CharLower""`$2")
        Backup-And-Save $initPath $init
    }
    $init = [System.IO.File]::ReadAllText($initPath)
    if ($init -match 'var\s+allowedChars\s*=\s*\[[^\]]+\];' -and $init -notmatch "allowedChars[^\]]*""$CharLower""") {
        $init = [regex]::Replace($init, '(var\s+allowedChars\s*=\s*\[[^\]]+?)(\];)', "`$1, ""$CharLower""`$2")
        Backup-And-Save $initPath $init
    }

    $indexPath = Join-Path $gameDir "index.html"
    if (Test-Path $indexPath) {
        $html = [System.IO.File]::ReadAllText($indexPath)
        if ($html -notmatch "player-$CharLower\.js") {
            $tags = "`$1`r`n    <script src=""script/player-$CharLower.js""></script>`r`n    <script src=""script/player-$CharLower-spritedata.js""></script>"
            if ($html -match 'player-albertwesker\.js') { $html = $html -replace '(<script[^>]*player-albertwesker\.js[^>]*>\s*</script>)', $tags }
            Backup-And-Save $indexPath $html
        }
    }
}

Write-Host "`nALL DONE! Hard-refresh (Ctrl+Shift+R) in your browser." -ForegroundColor Cyan
