# Panóptico v3.1

Muestra el uso de RAM en Windows. Cierra procesos, detiene servicios y borra temporales.
Funciona en PowerShell.

**Defecto conocido**: `ram2` cierra los procesos de `Ram1_Targets` sin avisar.
No usar `ram2` en esta versión. Se corrige en la v3.2.

---

## Características

### Memoria
- `ram1`: cierra procesos de fondo.
- `ram2`: recorta el working set. También cierra procesos de fondo, por un defecto.
- `ram3`: cierra procesos de fondo y aplicaciones, y recorta el working set.

### Servicios
- `hiber1`: telemetría.
- `hiber2`: servicios de fabricante (Lenovo, Adobe, Brave).
- `hiber3`: modo enfoque.
- `reversahiber`: devuelve los servicios a su estado anterior.
- `panestado`: muestra el estado de cada servicio. Solo lee.

### Monitor
- `top`: muestra RAM, procesos y GPU NVIDIA.

### Limpieza
- `purga`: caché DNS, temporales de más de un día, informes de error y logs de Ollama.
- `purgap`: kernels de Jupyter, caché de pip y de conda.

---

## Instalación

### Requisitos
- Windows 10 u 11.
- PowerShell 5.1 o 7.x.
- Administrador para `ram2`, `ram3` y para aplicar cambios en servicios.

### Pasos
```powershell
git clone https://github.com/CarlosCarriel/panoptico.git
cd panoptico
git checkout v3.1
Get-ChildItem *.ps1, *.psm1 | Unblock-File
. .\Panoptico.ps1
pan
```

`Unblock-File` quita la marca de archivo descargado. Con esa marca, PowerShell puede
negarse a ejecutarlo.

### Configuración
Editar `config.json`:
- `Ram1_Targets`: procesos que cierra `ram1`.
- `Ram3_Aggressive`: aplicaciones que además cierra `ram3`.
- `VipProcesses`: procesos protegidos.
- `Hibernation`: servicios de cada nivel.

La lista incluida es un ejemplo. Revisarla antes de usar.

---

## Uso

`hiber`, `reversahiber`, `purga` y `purgap` simulan primero. Para aplicar: `-Ejecutar`.
`ram1`, `ram2` y `ram3` se aplican directo.

```powershell
pan           # Menú
top           # Monitor
ram1          # Cierra procesos de fondo
ram2          # Recorta y cierra procesos de fondo (Admin)
ram3          # Cierra y recorta. Pide confirmar si hay aplicaciones abiertas (Admin)
hiber1        # Simula. hiber1 -Ejecutar aplica (Admin)
hiber2        # Igual
hiber3        # Igual
reversahiber  # Simula. Con -Ejecutar restaura (Admin). -Fabrica: valores de fábrica
panestado     # Solo lee
purga         # Simula. purga -Ejecutar borra. -Dias cambia el plazo
purgap        # Simula. Con -Ejecutar cierra todos los kernels
focalizar     # Lista de procesos protegidos
```

### Focalizar
Abre un menú para agregar o quitar procesos protegidos. `ram1`, `ram2` y `ram3` no los
tocan.

### Atajos
```powershell
e             # Abre el Explorador
ex            # Cierra la consola
lab           # Jupyter Lab, con registro de la sesión
```

---

## Estructura

```
panoptico/
├── Panoptico.ps1           # Interfaz y comandos
├── Panoptico_Core.psm1     # Motor
├── config.json             # Configuración
├── deploy.example.ps1      # Ejemplo de despliegue
└── README.md
```

---

## Ejemplo

```powershell
top                 # Ver el estado
ram1                # Cerrar procesos de fondo
hiber1              # Ver qué se detendría
hiber1 -Ejecutar    # Detener
top                 # Comparar
```

---

## Cambios

### v3.1

Servicios
- El estado de cada servicio se guarda en disco. `reversahiber` funciona después de reiniciar.
- `reversahiber` devuelve el modo de inicio original e inicia lo que estaba en marcha.
- `reversahiber -Fabrica` recupera servicios apagados por versiones anteriores.
- Las tareas programadas también se restauran.
- Los servicios quedan en inicio Manual, salvo los que `config.json` marca como `disabled`.
- El antivirus y los servicios vitales no se tocan.
- Nuevo: `panestado`.

Memoria
- `ram3` no cierra ni recorta los procesos protegidos.

Limpieza
- `purga` borra solo temporales de más de un día. `-Dias` cambia el plazo.
- `purga` busca los logs de Ollama en su carpeta.
- `purgap` usa el pip del Python activo y el conda de `config.json`.

General
- `hiber`, `reversahiber`, `purga` y `purgap` simulan primero.
- Cada cambio en servicios queda en `panoptico_cambios.csv`.
- `config.json` guarda un respaldo antes de cambiar.
- Funciona también en PowerShell 5.1.

### v3.0
- El programa se separa en interfaz, motor y configuración.

---

## Pruebas

No incluye pruebas automáticas.

Uso real: `reversahiber -Fabrica` restauró 9 de 9 servicios el 2026-10-25.

---

## Medición de RAM

Cada herramienta mide distinto. Para comparar, usar la misma antes y después.

La memoria que recorta `ram2` no es memoria ganada. Los programas la vuelven a cargar
cuando la usan.

---

## Advertencias

- `ram1`, `ram2` y `ram3` cierran procesos. Se pierde lo no guardado.
- `ram1`, `ram2` y `ram3` pueden fallar si la memoria cambia en más de 2 GB. Se corrige en la v3.2.
- La protección es por nombre. `python` protege todos los procesos python.
- Detener servicios puede afectar funciones de Windows. Se revierte con `reversahiber`.

---

## Contribuciones

Proyecto personal. Para informar un error, abrir un Issue con el problema y el log.

---

## Licencia

MIT. Ver `LICENSE`.

---

## Agradecimientos

- ¿Jugaste Doom en los 90? Yo sí, en un 486 de 4mb en ram y para que eso fuera posible, debíamos interrumpir la carga del sistema (iniciando MS-DOS...) con F5/F8, de esa forma liberábamos la RAM suficiente para ese y otros juegos. Eso, de alguna manera, me recuerda que, ajustando las tuercas, siempre puedes obtener mejor rendimiento.
- Herramientas clásicas de optimización DOS/Windows.

---

**Versión**: 3.1.0  
**Fecha de la versión**: 2026-10-25  
**Autor**: Carlos Carriel Álvarez
