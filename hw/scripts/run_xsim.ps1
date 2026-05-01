param(
    [switch]$Gui,
    [switch]$Clean,
    [string]$Top = "tb_order_book",
    [string]$Snapshot = "tb_order_book_sim",
    [string]$BuildDir = "..\\build\\xsim",
    [string]$FileList = ".\\filelist_order_book.f",
    [string]$VivadoBin = ""
)

$ErrorActionPreference = "Stop"

function Resolve-Tool {
    param(
        [string]$ToolName,
        [string]$VivadoBinDir
    )

    if ($VivadoBinDir) {
        $candidate = Join-Path $VivadoBinDir $ToolName
        if (Test-Path $candidate) {
            return $candidate
        }

        $candidateBat = "$candidate.bat"
        if (Test-Path $candidateBat) {
            return $candidateBat
        }

        $candidateExe = "$candidate.exe"
        if (Test-Path $candidateExe) {
            return $candidateExe
        }
    }

    $cmd = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }

    throw "Unable to find $ToolName. Add Vivado to PATH or pass -VivadoBin <Vivado bin directory>."
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$buildPath = [System.IO.Path]::GetFullPath((Join-Path $scriptDir $BuildDir))
$fileListPath = [System.IO.Path]::GetFullPath((Join-Path $scriptDir $FileList))
$waveTclPath = [System.IO.Path]::GetFullPath((Join-Path $scriptDir "xsim_view_all.tcl")).Replace('\', '/')
$resolvedFileListPath = Join-Path $buildPath "resolved_filelist.f"

if (-not (Test-Path $fileListPath)) {
    throw "File list not found: $fileListPath"
}

if ($Clean -and (Test-Path $buildPath)) {
    Remove-Item -Recurse -Force $buildPath
}

New-Item -ItemType Directory -Force -Path $buildPath | Out-Null

$resolvedSources = Get-Content $fileListPath | ForEach-Object {
    $line = $_.Trim()
    if ([string]::IsNullOrWhiteSpace($line)) {
        return
    }

    if ($line.StartsWith("#")) {
        return
    }

    [System.IO.Path]::GetFullPath((Join-Path $scriptDir $line))
}

Set-Content -Path $resolvedFileListPath -Value $resolvedSources

$xvlog = Resolve-Tool -ToolName "xvlog" -VivadoBinDir $VivadoBin
$xelab = Resolve-Tool -ToolName "xelab" -VivadoBinDir $VivadoBin
$xsim = Resolve-Tool -ToolName "xsim" -VivadoBinDir $VivadoBin

Push-Location $buildPath
try {
    cmd /c "`"$xvlog`" -sv -f `"$resolvedFileListPath`""
    if ($LASTEXITCODE -ne 0) {
        throw "xvlog failed"
    }

    cmd /c "`"$xelab`" $Top -s $Snapshot --debug typical"
    if ($LASTEXITCODE -ne 0) {
        throw "xelab failed"
    }

    if ($Gui) {
        cmd /c "`"$xsim`" $Snapshot --gui"
    } else {
        cmd /c "`"$xsim`" $Snapshot -tclbatch `"$waveTclPath`""
    }

    if ($LASTEXITCODE -ne 0) {
        throw "xsim failed"
    }
}
finally {
    Pop-Location
}
