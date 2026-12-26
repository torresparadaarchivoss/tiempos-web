# Aviso de Windows del worker de Tiempos, solo cuando cambia el estado (OK / FALLO).
param([string]$Estado)
$f = Join-Path $PSScriptRoot "estado_aviso.txt"
$previo = if (Test-Path $f) { (Get-Content $f -Raw).Trim() } else { "" }
Set-Content -Path $f -Value $Estado -Encoding utf8
if ($previo -eq $Estado -or ($previo -eq "" -and $Estado -eq "OK")) { exit 0 }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$n = New-Object System.Windows.Forms.NotifyIcon
$n.Icon = [System.Drawing.SystemIcons]::Information
$n.Visible = $true
$titulo = @{ OK = "Tiempos: carga al día"; FALLO = "Tiempos: la carga falló" }[$Estado]
$texto = @{ OK = "La carga de Tiempos volvió a terminar bien."; FALLO = "Revisá worker\actualizar_tiempos.log. Los países con problema quedan con su última carga buena." }[$Estado]
$tipo = if ($Estado -eq "OK") { "Info" } else { "Warning" }
$n.ShowBalloonTip(15000, $titulo, $texto, $tipo)
Start-Sleep -Seconds 16
$n.Dispose()
