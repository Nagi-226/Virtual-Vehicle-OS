param(
    [string]$BuildDir = "build/verify",
    [string]$CCompiler = "",
    [string]$CXXCompiler = "",
    [switch]$MutationCheck
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$gate = Join-Path $root "tools/run_quality_gate.ps1"
$mutation = Join-Path $root ($BuildDir + "-mutation")

if ([IO.Path]::IsPathRooted($BuildDir) -or $BuildDir -match "\.\.") {
    throw "BuildDir must be a relative path inside the repository"
}

Push-Location $root
try {
    $configure = @("-S", ".", "-B", $BuildDir, "-G", "Ninja")
    if ($CCompiler) { $configure += "-DCMAKE_C_COMPILER=$CCompiler" }
    if ($CXXCompiler) { $configure += "-DCMAKE_CXX_COMPILER=$CXXCompiler" }

    & cmake @configure
    if ($LASTEXITCODE -ne 0) { throw "CMake configure failed: $LASTEXITCODE" }
    & cmake --build $BuildDir
    if ($LASTEXITCODE -ne 0) { throw "CMake build failed: $LASTEXITCODE" }

    if ($MutationCheck) {
        if (Test-Path -LiteralPath $mutation) {
            Remove-Item -LiteralPath $mutation -Recurse -Force
        }
        New-Item -ItemType Directory -Path $mutation | Out-Null
        Copy-Item -LiteralPath (Join-Path $BuildDir "CTestTestfile.cmake") -Destination $mutation
        Copy-Item -LiteralPath (Join-Path $BuildDir "vvos_declared_tests.txt") -Destination $mutation
        Add-Content -LiteralPath (Join-Path $mutation "CTestTestfile.cmake") -Value "add_test(registered_but_not_executed registered_but_not_executed)" -Encoding Ascii
        Add-Content -LiteralPath (Join-Path $mutation "vvos_declared_tests.txt") -Value "registered_but_not_executed" -Encoding Ascii

        Write-Host "[verify] mutation: one declared/registered test has no executable"
        & $gate -BuildDir $mutation -RegistrationOnly -SourceRoot $root
        $mutationExit = $LASTEXITCODE
        Write-Host "[verify] mutation_exit=$mutationExit"
        if ($mutationExit -eq 0) {
            throw "Mutation was not detected by the quality gate"
        }
        Remove-Item -LiteralPath $mutation -Recurse -Force
    }

    & $gate -BuildDir $BuildDir -RegistrationOnly -SourceRoot $root
    $gateExit = $LASTEXITCODE
    Write-Host "[verify] registration_gate_exit=$gateExit"
    if ($gateExit -ne 0) { throw "Registration quality gate failed: $gateExit" }
} finally {
    if ($MutationCheck -and (Test-Path -LiteralPath $mutation)) {
        Remove-Item -LiteralPath $mutation -Recurse -Force
    }
    Pop-Location
}
