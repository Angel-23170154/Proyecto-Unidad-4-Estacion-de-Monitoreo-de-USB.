TITLE Monitor de temperatura por USB (MASM x86 / Irvine32)

; ==========================================================================
; Proyecto   : Monitor de temperatura simulada desde una memoria USB
; Asignatura : Lenguajes de Interfaz
; Integrantes: Jose Orlando Ramirez Castro
;              Jose Angel Garcia Chavez
; Plataforma : MASM x86 de 32 bits + Irvine32 (Visual Studio)
;
; Flujo: espera USB -> detecta sensor.ini -> abre lecturas.csv ->
;        muestra lecturas -> guarda resultados.csv -> espera el retiro.
; ==========================================================================

INCLUDE Irvine32.inc
INCLUDELIB kernel32.lib

; --- Prototipos de la API de Windows que Irvine32 no declara.
; --- Si el ensamblador marca "redefinicion" en alguno, borre esa linea.
GetLogicalDrives         PROTO
GetFileAttributesA       PROTO, lpFileName:PTR BYTE
FlushFileBuffers         PROTO, hFile:DWORD
SetErrorMode             PROTO, uMode:DWORD
GetPrivateProfileStringA PROTO, lpAppName:PTR BYTE, lpKeyName:PTR BYTE, lpDefault:PTR BYTE, lpReturnedString:PTR BYTE, nSize:DWORD, lpFileName:PTR BYTE
GetPrivateProfileIntA    PROTO, lpAppName:PTR BYTE, lpKeyName:PTR BYTE, nDefault:SDWORD, lpFileName:PTR BYTE

; --- Colores (texto + fondo * 16) ---
COL_ESPERA    = lightGray  + (black * 16)
COL_DETECTADA = cyan       + (black * 16)
COL_LEYENDO   = white      + (blue  * 16)
COL_LECTURA   = lightGreen + (black * 16)
COL_FINAL     = lightGreen + (black * 16)
COL_ERROR     = lightRed   + (black * 16)

; --- Constantes ---
FILA_ESTADO  = 3          ; renglon fijo donde se muestran los mensajes
ANCHO_CAMPO  = 70         ; ancho del campo que se limpia en cada mensaje
TAM_ENTRADA  = 16384      ; bytes maximos que se leen de lecturas.csv
TAM_SALIDA   = 65536      ; tamano del buffer de resultados.csv
MAX_LECTURAS = 500
PAUSA_SONDEO = 300        ; ms entre revisiones de las unidades

.data
tituloPrograma  BYTE "Monitor de temperatura por USB - Lenguajes de Interfaz",0
avisoSalida     BYTE "(Cierre la ventana para terminar el programa)",0

msgEspera       BYTE "Esperando memoria USB...",0
msgDetectada    BYTE "USB detectada: ",0
msgLeyendo      BYTE "Leyendo archivo...",0
msgLectura      BYTE "Lectura ",0
msgDosPuntos    BYTE ": ",0
msgUnidadC      BYTE " C",0
msgFin          BYTE "Proceso terminado. Puede retirar la USB.",0
msgErrAbrir     BYTE "Error al abrir lecturas.csv",0
msgErrGuardar   BYTE "Error al guardar resultados.csv",0
campoVacio      BYTE ANCHO_CAMPO DUP(' '),0

seccionSensor   BYTE "sensor",0
claveSitio      BYTE "SITIO",0
claveIntervalo  BYTE "INTERVALO_MS",0
cadenaVacia     BYTE 0
encabezadoSal   BYTE "sitio,numero,temperatura_c",0Dh,0Ah,0

; La primera letra se sustituye por la de la unidad detectada
rutaIni         BYTE "X:\sensor.ini",0
rutaCsv         BYTE "X:\lecturas.csv",0
rutaRes         BYTE "X:\resultados.csv",0

mascaraPrevia   DWORD 0
mascaraActual   DWORD 0
indiceUnidad    DWORD 0
intervaloMs     DWORD 0
manejador       DWORD 0
bytesLeidos     DWORD 0
bytesEscritos   DWORD 0
apuntadorEnt    DWORD 0
finEntrada      DWORD 0
numLectura      DWORD 0
longSalida      DWORD 0

sitio           BYTE 64 DUP(0)
tempTexto       BYTE 32 DUP(0)
lineaMsg        BYTE 128 DUP(0)
bufEntrada      BYTE TAM_ENTRADA DUP(0)
bufSalida       BYTE TAM_SALIDA DUP(0)

.code
;---------------------------------------------------------------------------
; main: pantalla inicial y ciclo de sondeo de unidades
;---------------------------------------------------------------------------
main PROC
    INVOKE SetErrorMode, 1              ; sin ventanas de "no hay disco"
    mov  eax, COL_ESPERA
    call SetTextColor
    call Clrscr
    mov  dh, 0
    mov  dl, 0
    call Gotoxy
    mov  edx, OFFSET tituloPrograma
    call WriteString
    mov  dh, 5
    mov  dl, 0
    call Gotoxy
    mov  edx, OFFSET avisoSalida
    call WriteString
    call MostrarEspera

Sondeo:
    INVOKE GetLogicalDrives             ; EAX = mascara de bits (bit 0 = A:)
    mov  mascaraActual, eax
    mov  ebx, mascaraPrevia
    not  ebx
    and  ebx, eax                       ; EBX = unidades que aparecieron ahora
    mov  mascaraPrevia, eax
    xor  ecx, ecx
BuscaBit:
    cmp  ecx, 26
    jae  FinBusqueda
    bt   ebx, ecx
    jnc  SiguienteBit
    push ebx
    push ecx
    mov  indiceUnidad, ecx
    call ProbarUnidad
    pop  ecx
    pop  ebx
SiguienteBit:
    inc  ecx
    jmp  BuscaBit
FinBusqueda:
    mov  eax, PAUSA_SONDEO
    call Delay
    jmp  Sondeo

    INVOKE ExitProcess, 0
main ENDP

;---------------------------------------------------------------------------
; ProbarUnidad: arma las rutas con la letra detectada y, si la unidad tiene
; un sensor.ini valido, ejecuta una sola sesion completa.
;---------------------------------------------------------------------------
ProbarUnidad PROC
    mov  eax, indiceUnidad
    add  al, 'A'
    mov  rutaIni, al
    mov  rutaCsv, al
    mov  rutaRes, al
    call LeerPerfil
    cmp  eax, 0
    je   PU_Fin
    call EjecutarSesion                 ; vuelve hasta que se retira la USB
    mov  eax, indiceUnidad
    btr  mascaraPrevia, eax             ; la proxima conexion cuenta como nueva
    call MostrarEspera
PU_Fin:
    ret
ProbarUnidad ENDP

;---------------------------------------------------------------------------
; LeerPerfil: EAX = 1 si existe sensor.ini con SITIO e INTERVALO_MS validos
;---------------------------------------------------------------------------
LeerPerfil PROC
    INVOKE GetFileAttributesA, ADDR rutaIni
    cmp  eax, 0FFFFFFFFh
    je   LP_NoHay
    INVOKE GetPrivateProfileStringA, ADDR seccionSensor, ADDR claveSitio, ADDR cadenaVacia, ADDR sitio, 63, ADDR rutaIni
    cmp  eax, 0
    je   LP_NoHay
    INVOKE GetPrivateProfileIntA, ADDR seccionSensor, ADDR claveIntervalo, 0, ADDR rutaIni
    cmp  eax, 0
    jle  LP_NoHay
    mov  intervaloMs, eax
    mov  eax, 1
    ret
LP_NoHay:
    xor  eax, eax
    ret
LeerPerfil ENDP

;---------------------------------------------------------------------------
; EjecutarSesion: etapas 2 a 5 y espera del retiro de la memoria
;---------------------------------------------------------------------------
EjecutarSesion PROC
    ; --- Etapa 2: "USB detectada: <sitio>" ---
    mov  edi, OFFSET lineaMsg
    mov  esi, OFFSET msgDetectada
    call CopiarTexto
    mov  esi, OFFSET sitio
    call CopiarTexto
    mov  BYTE PTR [edi], 0
    mov  eax, COL_DETECTADA
    mov  edx, OFFSET lineaMsg
    call MostrarEstado
    mov  eax, 1200
    call Delay

    ; --- Etapa 3: abrir lecturas.csv ---
    INVOKE CreateFile, ADDR rutaCsv, GENERIC_READ, 1, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0
    cmp  eax, INVALID_HANDLE_VALUE
    je   ES_ErrAbrir
    mov  manejador, eax
    mov  eax, COL_LEYENDO
    mov  edx, OFFSET msgLeyendo
    call MostrarEstado
    mov  eax, 1200
    call Delay

    INVOKE ReadFile, manejador, ADDR bufEntrada, TAM_ENTRADA - 1, ADDR bytesLeidos, 0
    test eax, eax
    jz   ES_ErrLectura
    INVOKE CloseHandle, manejador

    ; Solo se procesan los bytes que ReadFile indico haber entregado
    mov  eax, OFFSET bufEntrada
    mov  apuntadorEnt, eax
    add  eax, bytesLeidos
    mov  finEntrada, eax
    mov  numLectura, 0

    ; Encabezado de resultados.csv
    mov  edi, OFFSET bufSalida
    mov  esi, OFFSET encabezadoSal
    call CopiarTexto
    sub  edi, OFFSET bufSalida
    mov  longSalida, edi

    call SiguienteLinea                 ; descarta el encabezado temperatura_c
    cmp  eax, 0
    je   ES_ErrAbrir

    ; --- Etapa 4: una lectura por intervalo, en el mismo renglon ---
ES_Lee:
    call SiguienteLinea
    cmp  eax, 0
    je   ES_Guardar
    cmp  numLectura, MAX_LECTURAS
    jae  ES_Guardar
    inc  numLectura

    mov  edi, OFFSET lineaMsg           ; "Lectura N: T C"
    mov  esi, OFFSET msgLectura
    call CopiarTexto
    mov  eax, numLectura
    call EnteroATexto
    mov  esi, OFFSET msgDosPuntos
    call CopiarTexto
    mov  esi, OFFSET tempTexto
    call CopiarTexto
    mov  esi, OFFSET msgUnidadC
    call CopiarTexto
    mov  BYTE PTR [edi], 0
    mov  eax, COL_LECTURA
    mov  edx, OFFSET lineaMsg
    call MostrarEstado

    mov  edi, OFFSET bufSalida          ; "sitio,numero,temperatura"
    add  edi, longSalida
    mov  esi, OFFSET sitio
    call CopiarTexto
    mov  BYTE PTR [edi], ','
    inc  edi
    mov  eax, numLectura
    call EnteroATexto
    mov  BYTE PTR [edi], ','
    inc  edi
    mov  esi, OFFSET tempTexto
    call CopiarTexto
    mov  BYTE PTR [edi], 0Dh
    mov  BYTE PTR [edi + 1], 0Ah
    add  edi, 2
    sub  edi, OFFSET bufSalida
    mov  longSalida, edi

    mov  eax, intervaloMs
    call Delay
    jmp  ES_Lee

    ; --- Etapa 5: guardar resultados.csv (reemplaza el anterior) ---
ES_Guardar:
    INVOKE CreateFile, ADDR rutaRes, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0
    cmp  eax, INVALID_HANDLE_VALUE
    je   ES_ErrGuardar
    mov  manejador, eax
    INVOKE WriteFile, manejador, ADDR bufSalida, longSalida, ADDR bytesEscritos, 0
    test eax, eax
    jz   ES_ErrGuardarCierra
    mov  eax, bytesEscritos
    cmp  eax, longSalida                ; se guardaron los bytes previstos?
    jne  ES_ErrGuardarCierra
    INVOKE FlushFileBuffers, manejador
    INVOKE CloseHandle, manejador
    mov  eax, COL_FINAL
    mov  edx, OFFSET msgFin
    call MostrarEstado
    jmp  ES_EsperaRetiro

ES_ErrGuardarCierra:
    INVOKE CloseHandle, manejador
ES_ErrGuardar:
    mov  eax, COL_ERROR
    mov  edx, OFFSET msgErrGuardar
    call MostrarEstado
    jmp  ES_EsperaRetiro

ES_ErrLectura:
    INVOKE CloseHandle, manejador
ES_ErrAbrir:
    mov  eax, COL_ERROR
    mov  edx, OFFSET msgErrAbrir
    call MostrarEstado

    ; --- Etapa 6: se conserva el estado final hasta que se retire la USB ---
ES_EsperaRetiro:
    mov  eax, PAUSA_SONDEO
    call Delay
    INVOKE GetLogicalDrives
    mov  ecx, indiceUnidad
    bt   eax, ecx
    jc   ES_EsperaRetiro
    ret
EjecutarSesion ENDP

;---------------------------------------------------------------------------
; SiguienteLinea: toma la siguiente linea no vacia de bufEntrada y la deja
; en tempTexto (sin CR, LF ni espacios). EAX = 1 si hubo linea, 0 si no.
;---------------------------------------------------------------------------
SiguienteLinea PROC USES esi edi ecx
SL_Inicio:
    mov  esi, apuntadorEnt
    cmp  esi, finEntrada
    jae  SL_Fin
    mov  edi, OFFSET tempTexto
    xor  ecx, ecx
SL_Car:
    cmp  esi, finEntrada
    jae  SL_FinLinea
    mov  al, [esi]
    inc  esi
    cmp  al, 0Ah
    je   SL_FinLinea
    cmp  al, 0Dh
    je   SL_Car
    cmp  al, ' '
    je   SL_Car
    cmp  al, 9
    je   SL_Car
    cmp  ecx, 30
    jae  SL_Car
    mov  [edi], al
    inc  edi
    inc  ecx
    jmp  SL_Car
SL_FinLinea:
    mov  apuntadorEnt, esi
    mov  BYTE PTR [edi], 0
    cmp  ecx, 0
    je   SL_Inicio                      ; linea vacia: buscar otra
    mov  eax, 1
    ret
SL_Fin:
    xor  eax, eax
    ret
SiguienteLinea ENDP

;---------------------------------------------------------------------------
; MostrarEstado: EAX = color, EDX = mensaje (ASCIIZ).
; Posiciona el cursor con Gotoxy, limpia el campo completo y escribe.
;---------------------------------------------------------------------------
MostrarEstado PROC USES eax edx
    push edx
    call SetTextColor
    mov  dh, FILA_ESTADO
    mov  dl, 0
    call Gotoxy
    mov  edx, OFFSET campoVacio
    call WriteString
    mov  dh, FILA_ESTADO
    mov  dl, 0
    call Gotoxy
    pop  edx
    call WriteString
    ret
MostrarEstado ENDP

MostrarEspera PROC
    mov  eax, COL_ESPERA
    mov  edx, OFFSET msgEspera
    call MostrarEstado
    ret
MostrarEspera ENDP

;---------------------------------------------------------------------------
; CopiarTexto: copia la cadena en ESI hacia EDI (sin el nulo). EDI queda al final.
;---------------------------------------------------------------------------
CopiarTexto PROC
CT_Sig:
    mov  al, [esi]
    cmp  al, 0
    je   CT_Fin
    mov  [edi], al
    inc  esi
    inc  edi
    jmp  CT_Sig
CT_Fin:
    ret
CopiarTexto ENDP

;---------------------------------------------------------------------------
; EnteroATexto: escribe EAX en decimal en [EDI] y avanza EDI.
;---------------------------------------------------------------------------
EnteroATexto PROC USES eax ebx ecx edx
    mov  ebx, 10
    xor  ecx, ecx
ET_Div:
    xor  edx, edx
    div  ebx
    add  dl, '0'
    push edx
    inc  ecx
    test eax, eax
    jnz  ET_Div
ET_Saca:
    pop  edx
    mov  [edi], dl
    inc  edi
    loop ET_Saca
    ret
EnteroATexto ENDP

END main
