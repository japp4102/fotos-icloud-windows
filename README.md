# Fotos de iCloud a otra unidad, en Windows

[English](README.en.md)

iCloud para Windows guarda las fotos en el disco del sistema y no deja cambiar esa carpeta. Este script de PowerShell las copia a otra unidad, comprueba cada copia y le devuelve el espacio al disco.

## Uso

Primero mira qué haría, sin cambiar nada:

```powershell
.\Copiar-FotosICloud.ps1 -Destino E:\Fotos -Simular
```

Después, la copia:

```powershell
.\Copiar-FotosICloud.ps1 -Destino E:\Fotos
```

`Copia-Diaria.ps1` sirve para una tarea programada: copia lo nuevo y guarda la salida en un registro.

## Qué hace con cada archivo

1. Lo descarga de iCloud y lo copia a una carpeta temporal del destino.
2. Compara el tamaño y el SHA256 con el original.
3. Lee la fecha de captura y lo mueve a `<año>\<año-mes>`.
4. Marca el original como "solo en línea" para que iCloud libere el espacio.

Si dos fotos de carpetas distintas tienen el mismo nombre, no las copia ni las libera: las lista para que las revises.

Nunca borra ni mueve nada en la carpeta de iCloud, porque eso borraría la foto del iPhone. Si se interrumpe, la siguiente corrida sigue donde quedó.

## Opciones

| Parámetro | Para qué |
|---|---|
| `-Simular` | Muestra el plan sin copiar |
| `-MaxGB 3` | Pone un tope de descarga por corrida |
| `-MinLibreGB 5` | Se detiene si el disco de iCloud baja de ese espacio |
| `-SinHash` | Compara solo el tamaño; es más rápido y menos seguro |

## Requisitos y límites

Si Windows no deja correr scripts, abre PowerShell y usa esto en esa ventana:

```powershell
Set-ExecutionPolicy -Scope Process RemoteSigned
Unblock-File .\*.ps1
```

Windows 10 u 11, iCloud para Windows abierto con Fotos activado, y PowerShell 5.1 o 7. El destino debe tener letra de unidad; no admite rutas de red. El destino es una sola copia: ten otra antes de borrar algo del iPhone. Las pruebas automáticas revisan solo la sintaxis, porque la copia real necesita una cuenta de iCloud.

Autor: John Alejandro Pérez Pérez. Licencia MIT.
