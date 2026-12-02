# Regression: run every VHDL testbench under Vivado xsim and print a PASS/FAIL summary
# with the simulated time of each test.
#   usage: powershell -File test\vhdl\run_tests.ps1 [-Vivado C:\Xilinx\Vivado\2024.2]
param([string]$Vivado = "C:\Xilinx\Vivado\2024.2")
$ErrorActionPreference = "Stop"
$root  = Resolve-Path "$PSScriptRoot\..\.."
$build = Join-Path $root "build\regress"
Remove-Item -Recurse -Force $build -ErrorAction SilentlyContinue   # never reuse stale snapshots
New-Item -ItemType Directory -Force $build | Out-Null
$bin = Join-Path $Vivado "bin"
$src = Get-ChildItem "$root\src\*.sv" | ForEach-Object FullName

# name, top entity, generics
$tests = @(
    @{n="gpu matadd";   top="tb_gpu";   g=@("TEST=0")},
    @{n="gpu matmul";   top="tb_gpu";   g=@("TEST=1")},
    @{n="gpu alu2";     top="tb_gpu";   g=@("TEST=2")},
    @{n="gpu shifts";   top="tb_gpu";   g=@("TEST=3")},
    @{n="gpu sel";      top="tb_gpu";   g=@("TEST=4")},
    @{n="image";        top="tb_image"; g=@()},
    @{n="image lat10";  top="tb_image"; g=@("MEM_LAT=10","PROG_LAT=10")},
    @{n="image lat30";  top="tb_image"; g=@("MEM_LAT=30","PROG_LAT=30")},
    @{n="vec3";         top="tb_vec3";  g=@()},
    @{n="vec3 lat10";   top="tb_vec3";  g=@("MEM_LAT=10","PROG_LAT=10")},
    @{n="div 32-bit";   top="tb_div";   g=@("DW=32")},
    @{n="div 16-bit";   top="tb_div";   g=@("DW=16")},
    @{n="div lat10";    top="tb_div";   g=@("DW=32","MEM_LAT=10","PROG_LAT=10")},
    @{n="wide";         top="tb_wide";  g=@()}
)

function Test-ToolOutput($name, $out) {
    if ($LASTEXITCODE -or $out -match "ERROR") { $out; throw "$name failed" }
}

Push-Location $build
$fail = 0
try {
    $o = & "$bin\xvlog.bat" -sv @src "$root\test\vhdl\gpu_flat.sv" | Out-String;  Test-ToolOutput xvlog $o
    $o = & "$bin\xvhdl.bat" -2008 "$root\test\vhdl\tb_gpu.vhd" "$root\test\vhdl\tb_image.vhd" "$root\test\vhdl\tb_wide.vhd" "$root\test\vhdl\tb_vec3.vhd" "$root\test\vhdl\tb_div.vhd" | Out-String; Test-ToolOutput xvhdl $o
    foreach ($t in $tests) {
        $snap = "sim_" + ($t.n -replace '\W','_')
        $gargs = @(); foreach ($g in $t.g) { $gargs += @("-generic_top", ("`"" + $g + "`"")) }
        $eo = & "$bin\xelab.bat" $t.top -s $snap -debug typical @gargs | Out-String
        if ($LASTEXITCODE -or $eo -match "ERROR") {
            $fail++; "FAIL   $($t.n) (elaboration)"
            $eo -split "`n" | Select-String "ERROR" | Select-Object -First 5 | ForEach-Object { "       " + $_.Line.Trim() }
            continue
        }
        $out = & "$bin\xsim.bat" $snap -runall 2>&1 | Out-String
        $ok = ($out -match "TEST PASSED") -and ($out -notmatch "TEST FAILED|Error:|Failure:")
        if (-not $ok) { $fail++ }
        $time = if ($out -match 'finish called at time : (\d+) ns') { "{0,8} ns" -f $Matches[1] } else { "" }
        "{0,-6} {1,-12} {2}" -f $(if ($ok) {"PASS"} else {"FAIL"}), $t.n, $time
        if (-not $ok) { $out -split "`n" | Select-String "Error|Failure|FAILED|mismatch" | Select-Object -First 8 | ForEach-Object { "       " + $_.Line.Trim() } }
    }
} finally { Pop-Location }
exit $fail
