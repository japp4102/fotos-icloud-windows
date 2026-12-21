#Requires -Version 5.1
<#
.SYNOPSIS
    Corre Copiar-FotosICloud.ps1 desde una tarea programada y guarda la salida en un registro.

.NOTES
    Autor: John Alejandro Perez Perez

.EXAMPLE
    .\Copia-Diaria.ps1 -Destino E:\Fotos
#>
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$Destino)

$registro = Join-Path $Destino '_registro\copia-diaria.log'
New-Item -ItemType Directory -Force -Path (Split-Path $registro) | Out-Null
('===== {0:yyyy-MM-dd HH:mm:ss} =====' -f (Get-Date)) | Out-File -LiteralPath $registro -Append -Encoding utf8
$global:LASTEXITCODE = 0
try {
    & (Join-Path $PSScriptRoot 'Copiar-FotosICloud.ps1') -Destino $Destino -EsperarICloudMin 15 *>&1 |
        Out-File -LiteralPath $registro -Append -Encoding utf8
    $salida = $LASTEXITCODE
}
catch {
    ('ERROR: ' + $_.Exception.Message) | Out-File -LiteralPath $registro -Append -Encoding utf8
    $salida = 1
}
exit $salida   # el Programador de tareas muestra si fallo
