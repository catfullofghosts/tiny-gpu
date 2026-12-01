# Run tb_image.vhd under Vivado xsim and open a visual report.
#   usage: powershell -File test\vhdl\run_image.ps1 [-Vivado C:\Xilinx\Vivado\2024.2] [-NoOpen]
param(
    [string]$Vivado = "C:\Xilinx\Vivado\2024.2",
    [switch]$NoOpen
)
$ErrorActionPreference = "Stop"
$root  = Resolve-Path "$PSScriptRoot\..\.."
$build = Join-Path $root "build\image_sim"
New-Item -ItemType Directory -Force $build | Out-Null
$bin = Join-Path $Vivado "bin"
$src = Get-ChildItem "$root\src\*.sv" | ForEach-Object FullName

Push-Location $build   # image_dump.txt is written to the simulator's working directory
try {
    Remove-Item image_dump.txt -ErrorAction SilentlyContinue
    & "$bin\xvlog.bat" -sv @src "$root\test\vhdl\gpu_flat.sv";       if ($LASTEXITCODE) { throw "xvlog failed" }
    & "$bin\xvhdl.bat" -2008 "$root\test\vhdl\tb_image.vhd";         if ($LASTEXITCODE) { throw "xvhdl failed" }
    & "$bin\xelab.bat" tb_image -s tb_image_sim -debug typical;      if ($LASTEXITCODE) { throw "xelab failed" }
    & "$bin\xsim.bat" tb_image_sim -runall;                          if ($LASTEXITCODE) { throw "xsim failed" }
} finally { Pop-Location }

$py = @("-I", "$root\test\vhdl\view_image.py", "$build\image_dump.txt")
if ($NoOpen) { $py += "--no-open" }
python @py
exit $LASTEXITCODE
