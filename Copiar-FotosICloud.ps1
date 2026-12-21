#Requires -Version 5.1
<#
.SYNOPSIS
    Copia las fotos de iCloud Fotos a otra unidad y libera el espacio que ocupan en el disco del sistema.

.NOTES
    Autor: John Alejandro Perez Perez

.DESCRIPTION
    iCloud para Windows no deja mover la carpeta de Fotos fuera del disco del sistema. Este script
    hace esto con cada foto o video:
      1. La descarga desde iCloud (pasa sola al leer el archivo).
      2. La copia a <Destino>\_entrando\ y comprueba que la copia es
         identica (tamano y SHA256).
      3. Lee la fecha real de la foto (EXIF) o del video y la mueve a
         <Destino>\<anio>\<anio-mes>\. Si no tiene fecha propia (capturas,
         fotos de WhatsApp) usa la fecha que trae iCloud.
      4. Marca el original como "solo en linea" (attrib -P +U, lo mismo que
         "Liberar espacio" en el Explorador) para que iCloud libere el espacio.

    NUNCA borra ni mueve nada de la carpeta de iCloud: borrar alli borra la foto del
    iPhone y de iCloud. Y al reves: lo que borres en el iPhone NO se borra del destino.

    Se puede correr cuantas veces se quiera: salta lo que ya esta copiado y, si se
    interrumpe, sigue donde quedo.

.PARAMETER Destino
    Carpeta donde quedan las fotos, por ejemplo E:\Fotos. Obligatorio.

.PARAMETER Simular
    Solo muestra lo que haria (cuantas fotos, cuanto pesan, a donde van). No cambia nada.

.PARAMETER MaxGB
    Tope de GB a descargar en esta corrida (0 = sin tope).

.PARAMETER MinLibreGB
    Espacio minimo que se deja libre en el disco de iCloud. Si se acerca, el script espera y luego se detiene.

.PARAMETER SinHash
    Compara solo el tamano (mas rapido, menos seguro).

.PARAMETER EsperarICloudMin
    Minutos que espera a que iCloud Fotos arranque antes de rendirse (util al iniciar sesion).

.EXAMPLE
    .\Copiar-FotosICloud.ps1 -Destino E:\Fotos -Simular
.EXAMPLE
    .\Copiar-FotosICloud.ps1 -Destino E:\Fotos
.EXAMPLE
    .\Copiar-FotosICloud.ps1 -Destino E:\Fotos -MaxGB 3
#>
[CmdletBinding()]
param(
    [string]$Origen = (Join-Path $env:USERPROFILE 'iCloudPhotos\Photos'),
    [Parameter(Mandatory = $true)][string]$Destino,
    [switch]$Simular,
    [double]$MaxGB = 0,
    [double]$MinLibreGB = 5,
    [switch]$SinHash,
    [int]$EsperarICloudMin = 0
)

$ErrorActionPreference = 'Stop'

# Atributos de los archivos en la nube (Cloud Files API de Windows)
$ATTR_EN_NUBE = 0x00400000   # RECALL_ON_DATA_ACCESS: el contenido no esta en el disco
$ATTR_FIJADO  = 0x00080000   # PINNED: "Mantener siempre en este dispositivo"
$ATTR_SISTEMA = 0x00000004

# Los objetos de .NET no conocen la carpeta actual de PowerShell: se trabaja con la ruta completa.
$Destino = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destino).TrimEnd('\')
if ($Destino.StartsWith('\\')) {
    Write-Host 'El destino debe estar en una unidad con letra, por ejemplo E:\Fotos. No admite rutas de red.' -ForegroundColor Red
    exit 1
}

$dirEntrando = Join-Path $Destino '_entrando'
$dirRegistro = Join-Path $Destino '_registro'

function Get-LibreGB([string]$Ruta) {
    $unidad = New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot($Ruta))
    [math]::Round($unidad.AvailableFreeSpace / 1GB, 2)
}

function Get-GB($Bytes) { [math]::Round([double]$Bytes / 1GB, 2) }

# SHA256 con .NET: no depende de Get-FileHash, que falta en PS 5.1 cuando se abre desde PS 7.
function Get-Sha256([string]$Ruta) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $flujo = [System.IO.File]::OpenRead($Ruta)
    try { [BitConverter]::ToString($sha.ComputeHash($flujo)) }
    finally { $flujo.Dispose(); $sha.Dispose() }
}

# Carpetas propias del script: sus archivos no cuentan como fotos copiadas.
function Test-Interna($Archivo) {
    $Archivo.FullName.StartsWith($dirEntrando + '\', [StringComparison]::OrdinalIgnoreCase) -or
    $Archivo.FullName.StartsWith($dirRegistro + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Test-EnNube($Archivo) { ([int]$Archivo.Attributes -band $ATTR_EN_NUBE) -ne 0 }
function Test-Fijado($Archivo) { ([int]$Archivo.Attributes -band $ATTR_FIJADO) -ne 0 }

# Fecha que trae iCloud en el archivo (suele ser cuando la foto llego a iCloud).
function Get-FechaICloud($Archivo) {
    $fecha = $Archivo.CreationTime
    if ($Archivo.LastWriteTime -lt $fecha) { $fecha = $Archivo.LastWriteTime }
    $fecha
}

# Fecha real de captura: EXIF en fotos, fecha de grabacion en videos.
# Windows la entrega en UTC, por eso se pasa a la hora local.
$script:shell = $null
function Get-FechaCaptura([string]$Ruta, [datetime]$Respaldo) {
    try {
        if (-not $script:shell) { $script:shell = New-Object -ComObject Shell.Application }
        $carpeta = $script:shell.Namespace([IO.Path]::GetDirectoryName($Ruta))
        $item = $carpeta.ParseName([IO.Path]::GetFileName($Ruta))
        foreach ($prop in 'System.Photo.DateTaken', 'System.Media.DateEncoded') {
            $v = $item.ExtendedProperty($prop)
            if ($v -is [datetime] -and $v.Year -gt 1990) {
                return [datetime]::SpecifyKind($v, [DateTimeKind]::Utc).ToLocalTime()
            }
        }
    } catch { }
    return $Respaldo
}

# Devuelve el original a la nube y espera hasta 15 s a que iCloud libere el espacio.
function Clear-CopiaLocal([string]$Ruta) {
    try {
        & attrib.exe -P +U $Ruta | Out-Null
        for ($i = 0; $i -lt 60; $i++) {
            if (Test-EnNube (Get-Item -LiteralPath $Ruta -Force)) { return $true }
            Start-Sleep -Milliseconds 250
        }
    } catch { }
    return $false
}

# Move-Item con reintentos (el Explorador puede tener el archivo abierto un instante tras leer la fecha).
function Move-ConReintento([string]$De, [string]$A) {
    for ($i = 1; $i -le 10; $i++) {
        try { Move-Item -LiteralPath $De -Destination $A; return }
        catch { if ($i -eq 10) { throw }; Start-Sleep -Milliseconds 300 }
    }
}

# ---------------------------------------------------------------- inventario
if (-not (Test-Path -LiteralPath $Origen)) {
    Write-Host "No existe la carpeta de origen: $Origen" -ForegroundColor Red
    exit 1
}

Write-Host 'Leyendo la carpeta de iCloud Fotos...'
$archivos = @(Get-ChildItem -LiteralPath $Origen -File -Recurse -Force |
    Where-Object { $_.Name -ne 'desktop.ini' -and (([int]$_.Attributes -band $ATTR_SISTEMA) -eq 0) })

# Los originales con nombre repetido en varias carpetas no se pueden reconocer por nombre: se dejan para revisar.
$repetidos = @{}
$archivos | Group-Object Name | Where-Object { $_.Count -gt 1 } | ForEach-Object { $repetidos[$_.Name] = $true }

# Lo que ya esta en el destino, por nombre
$yaEnDestino = @{}
if (Test-Path -LiteralPath $Destino) {
    Get-ChildItem -LiteralPath $Destino -Recurse -File -Force |
        Where-Object { -not (Test-Interna $_) } |
        ForEach-Object {
            if (-not $yaEnDestino.ContainsKey($_.Name)) { $yaEnDestino[$_.Name] = @() }
            $yaEnDestino[$_.Name] += $_
        }
}

$plan = @(foreach ($a in $archivos) {
    $estado = 'nuevo'; $copia = $null
    if ($repetidos.ContainsKey($a.Name)) { $estado = 'nombre repetido' }
    elseif ($yaEnDestino.ContainsKey($a.Name)) {
        $copia = $yaEnDestino[$a.Name] | Where-Object { $_.Length -eq $a.Length } | Select-Object -First 1
        if ($copia) { $estado = 'ya copiado' } else { $estado = 'cambio en iCloud' }
    }
    [pscustomobject]@{
        Archivo = $a
        MesICloud = ('{0:yyyy-MM}' -f (Get-FechaICloud $a))
        Estado = $estado
        Copia = $(if ($copia) { $copia.FullName } else { $null })
    }
})

$sinTocar   = @($plan | Where-Object { $_.Estado -eq 'nombre repetido' })
$pendientes = @($plan | Where-Object { $_.Estado -notin 'ya copiado', 'nombre repetido' })
$copiados   = @($plan | Where-Object { $_.Estado -eq 'ya copiado' })
$porLiberar = @($copiados | Where-Object { -not (Test-EnNube $_.Archivo) -and -not (Test-Fijado $_.Archivo) })
$bytesTotal = [double](($plan | ForEach-Object { $_.Archivo.Length } | Measure-Object -Sum).Sum)
$bytesPend  = [double](($pendientes | ForEach-Object { $_.Archivo.Length } | Measure-Object -Sum).Sum)

Write-Host ''
Write-Host "Origen  : $Origen"
Write-Host "Destino : $Destino"
Write-Host ('Fotos y videos en iCloud : {0}  ({1} GB)' -f $plan.Count, (Get-GB $bytesTotal))
Write-Host ('Ya copiados en destino   : {0}' -f $copiados.Count)
Write-Host ('Por copiar               : {0}  ({1} GB)' -f $pendientes.Count, (Get-GB $bytesPend))
if ($sinTocar.Count -gt 0) {
    Write-Host ('Con nombre repetido      : {0} (no se copian ni se liberan; revisalos a mano)' -f $sinTocar.Count) -ForegroundColor Yellow
    $sinTocar | ForEach-Object { Write-Host ('  ' + $_.Archivo.FullName) }
}
if ($porLiberar.Count -gt 0) {
    Write-Host ('Copiados y aun ocupando  : {0} (se liberan al arrancar)' -f $porLiberar.Count)
}
Write-Host ('Libre en origen: {0} GB  |  Libre en destino: {1} GB' -f (Get-LibreGB $Origen), (Get-LibreGB $Destino))

if ($pendientes.Count -gt 0) {
    Write-Host ''
    Write-Host 'Por copiar, segun la fecha de iCloud (la carpeta final usa la fecha real de cada foto):'
    $pendientes | Group-Object MesICloud | Sort-Object Name | ForEach-Object {
        $gb = Get-GB (($_.Group | ForEach-Object { $_.Archivo.Length } | Measure-Object -Sum).Sum)
        Write-Host ('  {0}   {1,5} archivos   {2,7} GB' -f $_.Name, $_.Count, $gb)
    }
    Write-Host ''
    Write-Host 'Ejemplos (origen -> destino):'
    $pendientes | Select-Object -First 5 | ForEach-Object {
        Write-Host ('  {0}  ->  {1}\<anio>\<anio-mes>\{0}' -f $_.Archivo.Name, $Destino)
    }
}

if ((Get-LibreGB $Destino) -lt ((Get-GB $bytesPend) + 1)) {
    Write-Host 'No hay espacio suficiente en el destino.' -ForegroundColor Red
    exit 1
}

if ($Simular) {
    Write-Host ''
    Write-Host 'SIMULACION: no se cambio nada. Corre el script sin -Simular para copiar.' -ForegroundColor Cyan
    exit 0
}

if ($pendientes.Count -eq 0 -and $porLiberar.Count -eq 0) {
    Write-Host ''
    Write-Host 'Todo esta copiado. No hay nada que hacer.' -ForegroundColor Green
    exit 0
}

# Una sola copia a la vez (la tarea de cada manana y una corrida a mano no se pisan).
$candado = New-Object System.Threading.Mutex($false, 'Local\CopiarFotosICloud')
try { $tengoCandado = $candado.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $tengoCandado = $true }
if (-not $tengoCandado) {
    Write-Host 'Ya hay otra copia de fotos corriendo. Salgo sin hacer nada.' -ForegroundColor Yellow
    exit 0
}

$limiteICloud = (Get-Date).AddMinutes($EsperarICloudMin)
while (-not (Get-Process -Name 'iCloudPhotos' -ErrorAction SilentlyContinue)) {
    if ((Get-Date) -ge $limiteICloud) {
        Write-Host 'iCloud Fotos no esta corriendo. Abre iCloud para Windows y vuelve a intentar.' -ForegroundColor Red
        exit 1
    }
    Write-Host 'Esperando a que arranque iCloud Fotos...'
    Start-Sleep -Seconds 30
}

# ---------------------------------------------------------------- copia
New-Item -ItemType Directory -Force -Path $dirRegistro | Out-Null
$registro = Join-Path $dirRegistro ('copia-{0:yyyyMMdd-HHmmss}.csv' -f (Get-Date))

function Write-Registro($RutaOriginal, $RutaCopia, $Bytes, $Estado, $Liberado) {
    [pscustomobject]@{
        Hora        = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        Archivo     = $RutaOriginal
        Copia       = $RutaCopia
        MB          = [math]::Round($Bytes / 1MB, 2)
        Estado      = $Estado
        Liberado = $Liberado
    } | Export-Csv -LiteralPath $registro -Append -NoTypeInformation -Encoding UTF8
}

# Restos de una corrida interrumpida: solo copias a medias del propio script.
if (Test-Path -LiteralPath $dirEntrando) {
    Get-ChildItem -LiteralPath $dirEntrando -File -Force | Remove-Item -Force
}
New-Item -ItemType Directory -Force -Path $dirEntrando | Out-Null

foreach ($p in $porLiberar) {
    # El original esta en el disco: se compara antes de liberarlo.
    if (-not $SinHash -and (Get-Sha256 $p.Archivo.FullName) -ne (Get-Sha256 $p.Copia)) {
        Write-Host ('NO se libera {0}: la copia es distinta del original.' -f $p.Archivo.FullName) -ForegroundColor Red
        Write-Registro $p.Archivo.FullName $p.Copia $p.Archivo.Length 'ERROR: copia distinta' 'no'
        continue
    }
    $ok = Clear-CopiaLocal $p.Archivo.FullName
    Write-Registro $p.Archivo.FullName $p.Copia $p.Archivo.Length 'ya copiado' $(if ($ok) { 'si' } else { 'pendiente' })
}

$i = 0; $bytesHechos = 0.0; $nOk = 0; $nErr = 0; $errSeguidos = 0; $nSinLiberar = 0
$inicio = Get-Date

foreach ($p in $pendientes) {
    $i++
    $a = $p.Archivo

    if ($MaxGB -gt 0 -and (($bytesHechos + $a.Length) / 1GB) -gt $MaxGB) {
        Write-Host "Tope de $MaxGB GB alcanzado. Vuelve a correr el script para seguir." -ForegroundColor Yellow
        break
    }

    $necesario = $MinLibreGB + ($a.Length / 1GB)
    if ((Get-LibreGB $Origen) -lt $necesario) {
        Write-Host 'Poco espacio en el disco de iCloud, espero 30 s a que iCloud libere...' -ForegroundColor Yellow
        Start-Sleep -Seconds 30
        $libre = Get-LibreGB $Origen
        if ($libre -lt $MinLibreGB) {
            Write-Host "El disco de iCloud tiene menos de $MinLibreGB GB libres. Me detengo para no llenarlo." -ForegroundColor Red
            break
        }
        if ($libre -lt $necesario) {
            # Este archivo solo no cabe; se salta y se sigue con los demas.
            Write-Host ('[{0}/{1}] OMITIDO {2}: no cabe en el disco de iCloud ({3} MB)' -f $i, $pendientes.Count, $a.Name, [math]::Round($a.Length / 1MB)) -ForegroundColor Yellow
            Write-Registro $a.FullName '' $a.Length 'omitido: no cabe' 'no'
            $nErr++
            continue
        }
    }

    $pct = [int](100 * $bytesHechos / [math]::Max($bytesPend, 1))
    Write-Progress -Activity 'Copiando fotos de iCloud' -PercentComplete $pct -CurrentOperation $a.Name `
        -Status ('{0} de {1}  ({2} de {3} GB)' -f $i, $pendientes.Count, (Get-GB $bytesHechos), (Get-GB $bytesPend))

    $temporal = Join-Path $dirEntrando $a.Name
    $fijado   = Test-Fijado $a
    try {
        Copy-Item -LiteralPath $a.FullName -Destination $temporal -Force

        $copia = Get-Item -LiteralPath $temporal -Force
        if ($copia.Length -ne $a.Length) { throw "tamano distinto ($($copia.Length) vs $($a.Length))" }
        if (-not $SinHash) {
            $h1 = Get-Sha256 $a.FullName
            $h2 = Get-Sha256 $temporal
            if ($h1 -ne $h2) { throw 'la copia no coincide con el original (SHA256)' }
        }
        $copia.CreationTime  = $a.CreationTime
        $copia.LastWriteTime = $a.LastWriteTime

        $fecha   = Get-FechaCaptura $temporal (Get-FechaICloud $a)
        $carpeta = Join-Path $Destino ('{0:yyyy}\{0:yyyy-MM}' -f $fecha)
        $final   = Join-Path $carpeta $a.Name
        New-Item -ItemType Directory -Force -Path $carpeta | Out-Null

        # Si ya hay un archivo con ese nombre (la foto cambio en iCloud, p. ej. la editaste),
        # la version anterior se conserva con otro nombre.
        if (Test-Path -LiteralPath $final) {
            $anterior = '{0}-anterior-{1:yyyyMMddHHmmss}{2}' -f [IO.Path]::GetFileNameWithoutExtension($final), (Get-Date), [IO.Path]::GetExtension($final)
            Rename-Item -LiteralPath $final -NewName $anterior
        }
        Move-ConReintento $temporal $final

        $liberado = 'no (fijado en este equipo)'
        if (-not $fijado) {
            if (Clear-CopiaLocal $a.FullName) { $liberado = 'si' } else { $liberado = 'pendiente'; $nSinLiberar++ }
        }
        Write-Registro $a.FullName $final $a.Length $p.Estado $liberado
        $bytesHechos += $a.Length; $nOk++; $errSeguidos = 0
        Write-Host ('[{0}/{1}] {2:yyyy-MM}  {3}  {4} MB  ok' -f $i, $pendientes.Count, $fecha, $a.Name, [math]::Round($a.Length / 1MB, 1))
    }
    catch {
        $nErr++; $errSeguidos++
        Write-Host ('[{0}/{1}] ERROR con {2}: {3}' -f $i, $pendientes.Count, $a.Name, $_.Exception.Message) -ForegroundColor Red
        if (Test-Path -LiteralPath $temporal) { Remove-Item -LiteralPath $temporal -Force -ErrorAction SilentlyContinue }
        if (-not $fijado) { [void](Clear-CopiaLocal $a.FullName) }
        Write-Registro $a.FullName '' $a.Length ('ERROR: ' + $_.Exception.Message) 'no'
        if ($errSeguidos -ge 5) {
            Write-Host '5 errores seguidos: puede que iCloud este desconectado. Me detengo.' -ForegroundColor Red
            break
        }
    }
}
Write-Progress -Activity 'Copiando fotos de iCloud' -Completed
if (Test-Path -LiteralPath $dirEntrando) {
    if (-not (Get-ChildItem -LiteralPath $dirEntrando -Force)) { Remove-Item -LiteralPath $dirEntrando -Force }
}

# ---------------------------------------------------------------- resumen
$min = [math]::Round(((Get-Date) - $inicio).TotalMinutes, 1)
Write-Host ''
Write-Host ('Copiados en esta corrida : {0}  ({1} GB en {2} min)' -f $nOk, (Get-GB $bytesHechos), $min) -ForegroundColor Green
if ($nErr -gt 0)        { Write-Host ('Errores                  : {0}  (ver registro; vuelve a correr el script para reintentar)' -f $nErr) -ForegroundColor Red }
if ($nSinLiberar -gt 0) { Write-Host ('Sin liberar aun          : {0}  (iCloud las libera solo; la proxima corrida lo revisa)' -f $nSinLiberar) -ForegroundColor Yellow }
Write-Host ('Libre en origen: {0} GB' -f (Get-LibreGB $Origen))
Write-Host ''
Write-Host "Contenido de ${Destino}:"
$enDestino = @(Get-ChildItem -LiteralPath $Destino -Recurse -File -Force |
    Where-Object { -not (Test-Interna $_) })
$enDestino | Group-Object { $_.DirectoryName.Substring($Destino.Length).TrimStart('\') } | Sort-Object Name | ForEach-Object {
    $gb = Get-GB (($_.Group | Measure-Object Length -Sum).Sum)
    Write-Host ('  {0,-12} {1,5} archivos   {2,7} GB' -f $_.Name, $_.Count, $gb)
}
Write-Host ('  Total: {0} archivos, {1} GB' -f $enDestino.Count, (Get-GB (($enDestino | Measure-Object Length -Sum).Sum)))
Write-Host "Registro: $registro"
