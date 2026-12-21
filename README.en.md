# iCloud photos to another drive, on Windows

[Español](README.md)

iCloud for Windows keeps photos on the system drive and does not let you move that folder. This PowerShell script copies them to another drive, verifies every copy and frees the space.

```powershell
.\Copiar-FotosICloud.ps1 -Destino E:\Photos -Simular   # dry run
.\Copiar-FotosICloud.ps1 -Destino E:\Photos
```

For each file it downloads the original, checks size and SHA256, sorts the copy by capture date into `<year>\<year-month>`, and marks the original as online only. It never deletes or moves anything in the iCloud folder, since that would delete the photo from the iPhone. An interrupted run picks up where it stopped.

If two photos in different folders share a name, it lists them for you to check and leaves them alone.

If Windows blocks scripts, run `Set-ExecutionPolicy -Scope Process RemoteSigned` and `Unblock-File .\*.ps1` in that window first. The destination needs a drive letter; network paths are not supported.

Needs Windows 10 or 11, iCloud for Windows running with Photos turned on, and PowerShell 5.1 or 7. Automated checks cover syntax only, because a real copy needs an iCloud account.

Author: John Alejandro Pérez Pérez. MIT License.
