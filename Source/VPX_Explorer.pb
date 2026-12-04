; =====================================================================
;  VPX-Explorer
;  by Siegfried Rings aka RAROS

;  Zeigt die Inhalte von Visual-Pinball-X-Tischen (*.vpx) und
;  Backglass-Dateien (*.directb2s) an:
;    - Bilder   -> Vorschau
;    - Sounds   -> Wiedergabe
;    - Script   -> Textanzeige (VBScript)
;    - Tabellen-Infos (Autor, Beschreibung, Regeln ...) -> Textanzeige
;    - Schriften -> Export
;  Alle Einträge können einzeln oder komplett exportiert werden.
;  Oberfläche zweisprachig (Deutsch / Englisch, umschaltbar, wird gespeichert).
;  Liste per Klick auf die Spaltenüberschrift sortierbar.
;  Script (VBScript) und XML mit Syntaxfärbung (ScintillaGadget).
;  BITS-Rohbilder werden entpackt, WebP über libwebp (falls vorhanden).
;
;  Quelltext ist UTF-8 (mit BOM); PureBasic 6 arbeitet intern mit Unicode.
;
;  PureBasic 6.x  (Windows / Linux / macOS)
;  Aufruf auch per Kommandozeile oder Drag & Drop einer .vpx/.directb2s-Datei.
; =====================================================================
;
;  Technischer Hintergrund:
;  Eine .vpx-Datei ist ein "OLE Compound File" (Structured Storage).
;  Darin liegen u.a. die Streams
;     GameStg/GameData        BIFF-Records, Record "CODE" = Script
;     GameStg/Image0..n       BIFF-Records, Bilddaten unter "JPEG" -> "DATA"
;     GameStg/Sound0..n       Name, Pfad, int. Name, WAVEFORMATEX + PCM
;                             (bzw. Länge + komplette OGG/MP3-Datei)
;     GameStg/Font0..n        BIFF-Records mit "DATA"
;     GameStg/Version         Int (z.B. 1080 = 10.8)
;     TableInfo/*             UTF-16-Texte (Name, Autor, Regeln ...)
;  Das Compound-File-Format wird hier selbst gelesen (keine COM-Aufrufe),
;  deshalb läuft das Programm auf allen Plattformen.
;
;  .directb2s-Dateien sind XML. Bilder (Backglass, DMD, Thumbnail,
;  Lampen/Bulbs, Reels ...) stecken Base64-kodiert in Attributen.
;  Sie werden über die PureBasic-XML-Bibliothek gelesen.
; =====================================================================

EnableExplicit

UsePNGImageDecoder()
UsePNGImageEncoder()
UseJPEGImageDecoder()
UseTGAImageDecoder()
UseTIFFImageDecoder()
UseGIFImageDecoder()
UseOGGSoundDecoder()
UseFLACSoundDecoder()

; ---------------------------------------------------------------------
;  Konstanten
; ---------------------------------------------------------------------
Enumeration Windows
  #WinMain
EndEnumeration

Enumeration Gadgets
  #G_Open
  #G_Export
  #G_ExportAll
  #G_Lang
  #G_Filter
  #G_Search
  #G_List
  #G_Header
  #G_Fit
  #G_ImgScroll
  #G_Image
  #G_Text
  #G_SoundBox
  #G_SoundInfo
  #G_Play
  #G_Stop
EndEnumeration

Enumeration ItemTypes
  #T_Script
  #T_Info
  #T_Image
  #T_Sound
  #T_Font
EndEnumeration

Enumeration Syntax
  #SYN_NONE
  #SYN_VBS
  #SYN_XML
EndEnumeration

Enumeration Panels
  #PANEL_IMAGE
  #PANEL_TEXT
  #PANEL_SOUND
EndEnumeration

#STATUSBAR_MAIN    = 0

CompilerIf #PB_Compiler_OS = #PB_OS_Windows
  #NL$ = #CRLF$
CompilerElse
  #NL$ = #LF$
CompilerEndIf

; ---------------------------------------------------------------------
;  Strukturen
; ---------------------------------------------------------------------
Structure CfbStream
  path.s
  start.l
  size.q
EndStructure

Structure WalkNode
  id.i
  prefix.s
EndStructure

Structure VpxItem
  type.i
  name.s
  info.s
  ext.s        ; Dateiendung für Export (ohne Punkt)
  text.s       ; für Script / Info
  *data        ; Rohdaten (Bild-/Sounddatei, Script-Bytes ...)
  size.i
  syntax.i     ; Textfärbung: #SYN_NONE / #SYN_VBS / #SYN_XML
EndStructure

; ---------------------------------------------------------------------
;  Globale Daten
; ---------------------------------------------------------------------
; Compound File
Global *gFile, gFileSize.q
Global gSectorSize.i, gMiniSize.i, gMiniCutoff.i
Global Dim gFat.l(0)
Global gFatCount.i
Global Dim gMiniFat.l(0)
Global gMiniFatCount.i
Global *gMiniStream, gMiniStreamSize.q
Global NewMap gStreams.CfbStream()

; Programm
Global NewList gItems.VpxItem()
Global gFileName.s
Global gCurIdx.i = -1
Global gCurImage.i, gShownImage.i
Global gSound.i, gSoundOK.i
Global gTableVersion.i

; =====================================================================
;  Sprachen (Deutsch / Englisch)
;  T("key")            -> Text in der aktuellen Sprache
;                         %1..%3 = Parameter, %n = Zeilenumbruch
;  LocText("... {key} ...") -> ersetzt {key}-Platzhalter in gespeicherten
;                         Texten, damit Listeneinträge beim Umschalten
;                         der Sprache nicht neu geladen werden müssen.
; =====================================================================
Enumeration Languages
  #UI_LANG_DE
  #UI_LANG_EN
EndEnumeration

Global gLang.i = #UI_LANG_DE
Global NewMap gLangText.s()

Procedure L(key$, de$, en$)
  If gLang = #UI_LANG_EN
    gLangText(key$) = en$
  Else
    gLangText(key$) = de$
  EndIf
EndProcedure

Procedure SetLanguage(lang.i)
  gLang = lang
  ClearMap(gLangText())

  ; --- Bedienelemente ---
  L("btn_open",      "Datei öffnen...",          "Open file...")
  L("btn_export",    "Auswahl exportieren...",   "Export selection...")
  L("btn_exportall", "Alles exportieren...",     "Export all...")
  L("f_all",         "Alle",                     "All")
  L("f_script",      "Script",                   "Script")
  L("f_info",        "Infos",                    "Info")
  L("f_images",      "Bilder",                   "Images")
  L("f_sounds",      "Sounds",                   "Sounds")
  L("f_fonts",       "Schriften",                "Fonts")
  L("search_tip",    "Suche im Namen",           "Search in name")
  L("lang_tip",      "Sprache",                  "Language")
  L("col_type",      "Typ",                      "Type")
  L("col_name",      "Name",                     "Name")
  L("col_info",      "Info",                     "Info")
  L("col_size",      "Größe",                    "Size")
  L("sort_tip",      "Zum Sortieren auf eine Spaltenüberschrift klicken", "Click a column header to sort")
  L("fit",           "Einpassen",                "Fit to window")
  L("play",          "Abspielen",                "Play")
  L("stop",          "Stopp",                    "Stop")

  ; --- Typen ---
  L("t_script",      "Script",                   "Script")
  L("t_info",        "Info",                     "Info")
  L("t_image",       "Bild",                     "Image")
  L("t_sound",       "Sound",                    "Sound")
  L("t_font",        "Schrift",                  "Font")

  ; --- Statusleiste / Meldungen ---
  L("welcome",       "VPX-Tisch (*.vpx), Backglass (*.directb2s) oder XML-Datei öffnen (Button oder Drag & Drop)%nund einen Eintrag in der Liste anklicken.",
                     "Open a VPX table (*.vpx), a backglass (*.directb2s) or an XML file (button or drag & drop)%nand click an entry in the list.")
  L("ready",         "Bereit.",                  "Ready.")
  L("nosound",       "Hinweis: Das Sound-System konnte nicht gestartet werden – Sounds werden extern geöffnet.",
                     "Note: the sound system could not be started – sounds are opened externally.")
  L("loading",       "Lade %1 ...",              "Loading %1 ...")
  L("load_error",    "Fehler beim Laden.",       "Error while loading.")
  L("err_vpx",       "Die Datei konnte nicht gelesen werden.%nIst es eine gültige .vpx-Datei?%n%n%1",
                     "The file could not be read.%nIs it a valid .vpx file?%n%n%1")
  L("err_b2s",       "Die Backglass-Datei konnte nicht gelesen werden.%nIst es eine gültige .directb2s-Datei?%n%n%1",
                     "The backglass file could not be read.%nIs it a valid .directb2s file?%n%n%1")
  L("sum_version",   "VPX-Version %1",           "VPX version %1")
  L("sum_vpx",       "%1 Bilder, %2 Sounds, %3 Schriften", "%1 images, %2 sounds, %3 fonts")
  L("sum_b2s",       "Backglass   |   %1 Bilder", "Backglass   |   %1 images")
  L("sum_xml",       "XML   |   %1 Bilder",     "XML   |   %1 images")
  L("sum_b2s_snd",   ", %1 Sounds",              ", %1 sounds")
  L("playing",       "Spiele: %1",               "Playing: %1")
  L("stopped",       "Gestoppt.",                "Stopped.")
  L("ext_opened",    "Extern geöffnet: %1",      "Opened externally: %1")
  L("play_failed",   "Sound konnte nicht abgespielt werden.", "Sound could not be played.")
  L("img_unsupported", "Dieses Format (%1) kann nicht angezeigt werden.%nMit „Auswahl exportieren...“ lässt sich die Datei speichern.",
                       "This format (%1) cannot be displayed.%nUse “Export selection...” to save the file.")
  L("webp_missing",  "Für WebP-Bilder wird die freie Bibliothek libwebp benötigt.%n" +
                     "Windows: libwebp.dll (64 oder 32 Bit passend zum Programm) neben die EXE legen.%n" +
                     "Download: https://developers.google.com/speed/webp/download (Ordner bin).%n" +
                     "Linux/macOS: Paket libwebp installieren.",
                     "WebP images need the free libwebp library.%n" +
                     "Windows: put libwebp.dll (64 or 32 bit, matching the program) next to the EXE.%n" +
                     "Download: https://developers.google.com/speed/webp/download (bin folder).%n" +
                     "Linux/macOS: install the libwebp package.")
  L("font_note",     "Schriftarten werden nicht angezeigt, können aber exportiert werden.",
                     "Fonts are not displayed, but they can be exported.")

  ; --- Export ---
  L("exp_title",     "Export",                   "Export")
  L("exp_select",    "Bitte zuerst einen Eintrag in der Liste auswählen.", "Please select an entry in the list first.")
  L("exp_nodata",    "Für diesen Eintrag sind keine exportierbaren Daten vorhanden.", "This entry has no data that could be exported.")
  L("exp_dlg",       "Eintrag exportieren",      "Export entry")
  L("exp_done",      "Exportiert: %1",           "Exported: %1")
  L("exp_err",       "Datei konnte nicht geschrieben werden:%n%1", "File could not be written:%n%1")
  L("exp_folder",    "Zielordner für den Export wählen", "Choose a target folder for the export")
  L("exp_all_done",  "%1 Dateien exportiert nach:%n%2", "%1 files exported to:%n%2")
  L("exp_all_status","%1 Dateien exportiert nach %2", "%1 files exported to %2")

  ; --- Dateidialog ---
  L("open_dlg",      "Tisch oder Backglass öffnen", "Open table or backglass")
  L("pat_all",       "Tische und Backglasses",   "Tables and backglasses")
  L("pat_vpx",       "Visual Pinball X",         "Visual Pinball X")
  L("pat_b2s",       "Backglass",                "Backglass")
  L("pat_any",       "Alle Dateien",             "All files")

  ; --- Platzhalter in Listeneinträgen ({key}) ---
  L("lines",         "Zeilen",                   "lines")
  L("channels",      "Kanäle",                   "channels")
  L("bits_unsup",    "Rohformat (BITS) – Dekodierung fehlgeschlagen", "raw format (BITS) – decoding failed")
  L("no_imgdata",    "keine Bilddaten gefunden", "no image data found")
  L("snd_unknown",   "unbekanntes Soundformat",  "unknown sound format")
  L("no_data",       "keine Daten gefunden",     "no data found")
  L("name_script",   "Tisch-Script",             "Table script")
  L("name_b2sinfo",  "Backglass-Infos",          "Backglass info")
  L("name_xml",      "XML-Struktur",             "XML structure")
  L("b64sum",        "(Base64-Daten zusammengefasst)", "(Base64 data summarized)")
  L("info_file",     "Datei",                    "File")
  L("info_format",   "Format",                   "Format")
EndProcedure

Procedure.s T(key$, p1$ = "", p2$ = "", p3$ = "")
  Protected s$
  If FindMapElement(gLangText(), key$)
    s$ = gLangText()
  Else
    s$ = key$
  EndIf
  s$ = ReplaceString(s$, "%n", #NL$)
  s$ = ReplaceString(s$, "%1", p1$)
  s$ = ReplaceString(s$, "%2", p2$)
  s$ = ReplaceString(s$, "%3", p3$)
  ProcedureReturn s$
EndProcedure

; ersetzt {key}-Platzhalter (nur bekannte Schlüssel)
Procedure.s LocText(s$)
  Protected p, e, key$, rep$
  p = FindString(s$, "{")
  While p
    e = FindString(s$, "}", p + 1)
    If e = 0 : Break : EndIf
    key$ = Mid(s$, p + 1, e - p - 1)
    If Len(key$) > 0 And Len(key$) < 30 And FindMapElement(gLangText(), key$)
      rep$ = gLangText()
      s$ = Left(s$, p - 1) + rep$ + Mid(s$, e + 1)
      p = FindString(s$, "{", p + Len(rep$))
    Else
      p = FindString(s$, "{", p + 1)
    EndIf
  Wend
  ProcedureReturn s$
EndProcedure

; --- Einstellungen (Sprache) speichern / laden ---
Procedure.s PrefsFile()
  ProcedureReturn GetUserDirectory(#PB_Directory_ProgramData) + "VPX-Explorer.prefs"
EndProcedure

Procedure.i LoadLanguagePref()
  Protected lang = #UI_LANG_DE
  If OpenPreferences(PrefsFile())
    lang = ReadPreferenceInteger("Language", #UI_LANG_DE)
    ClosePreferences()
  EndIf
  If lang <> #UI_LANG_EN : lang = #UI_LANG_DE : EndIf
  ProcedureReturn lang
EndProcedure

Procedure SaveLanguagePref()
  If CreatePreferences(PrefsFile())
    WritePreferenceInteger("Language", gLang)
    ClosePreferences()
  EndIf
EndProcedure

; =====================================================================
;  Compound-File-Leser (OLE Structured Storage)
; =====================================================================

Procedure CfbClose()
  If *gFile : FreeMemory(*gFile) : *gFile = 0 : EndIf
  If *gMiniStream : FreeMemory(*gMiniStream) : *gMiniStream = 0 : EndIf
  gFileSize = 0 : gMiniStreamSize = 0
  gFatCount = 0 : gMiniFatCount = 0
  ClearMap(gStreams())
EndProcedure

Procedure.q SectorOffset(sid.l)
  ProcedureReturn (sid + 1) * gSectorSize
EndProcedure

Procedure.i NextFat(sid.l)
  If sid >= 0 And sid < gFatCount
    ProcedureReturn gFat(sid)
  EndIf
  ProcedureReturn -2 ; ENDOFCHAIN
EndProcedure

Procedure.i CfbChainLength(start.l)
  Protected sid.l = start, n.i
  While sid >= 0 And n <= gFatCount
    n + 1
    sid = NextFat(sid)
  Wend
  ProcedureReturn n
EndProcedure

; Liest eine Sektorkette in einen neuen Speicherblock (Aufrufer gibt frei)
Procedure CfbReadChain(start.l, size.q, mini.i)
  Protected *buf, done.q, n.q, off.q, sid.l, chunk.i, maxSteps.i, steps.i

  If size <= 0
    ProcedureReturn AllocateMemory(1)
  EndIf
  *buf = AllocateMemory(size, #PB_Memory_NoClear)
  If *buf = 0 : ProcedureReturn 0 : EndIf

  If mini
    chunk = gMiniSize : maxSteps = gMiniFatCount
  Else
    chunk = gSectorSize : maxSteps = gFatCount
  EndIf

  sid = start
  While done < size And sid >= 0 And steps <= maxSteps
    n = size - done
    If n > chunk : n = chunk : EndIf
    If mini
      off = sid * gMiniSize
      If off + n > gMiniStreamSize : Break : EndIf
      CopyMemory(*gMiniStream + off, *buf + done, n)
      If sid < gMiniFatCount : sid = gMiniFat(sid) : Else : sid = -2 : EndIf
    Else
      off = SectorOffset(sid)
      If off + n > gFileSize : Break : EndIf
      CopyMemory(*gFile + off, *buf + done, n)
      sid = NextFat(sid)
    EndIf
    done + n
    steps + 1
  Wend

  If done < size
    FreeMemory(*buf)
    ProcedureReturn 0
  EndIf
  ProcedureReturn *buf
EndProcedure

Procedure.i CfbOpen(file$)
  Protected f, i, j, per, s.l, d.l, k, off.q
  Protected numFat.l, firstDir.l, firstMiniFat.l, numMiniFat.l, firstDifat.l, numDifat.l
  Protected *dir, dirBytes.q, dirCount, *mf, rootStart.l, rootSize.q
  Protected id, prefix$, name$, nameLen, type, *e
  Protected NewList fatSecs.l()
  Protected NewList stack.WalkNode()

  CfbClose()

  f = ReadFile(#PB_Any, file$, #PB_File_SharedRead)
  If f = 0 : ProcedureReturn #False : EndIf
  gFileSize = Lof(f)
  If gFileSize < 512
    CloseFile(f) : ProcedureReturn #False
  EndIf
  *gFile = AllocateMemory(gFileSize, #PB_Memory_NoClear)
  If *gFile = 0
    CloseFile(f) : ProcedureReturn #False
  EndIf
  If ReadData(f, *gFile, gFileSize) <> gFileSize
    CloseFile(f) : CfbClose() : ProcedureReturn #False
  EndIf
  CloseFile(f)

  ; Signatur D0 CF 11 E0 A1 B1 1A E1
  If (PeekL(*gFile) & $FFFFFFFF) <> $E011CFD0 Or (PeekL(*gFile + 4) & $FFFFFFFF) <> $E11AB1A1
    CfbClose() : ProcedureReturn #False
  EndIf

  gSectorSize  = 1 << PeekU(*gFile + $1E)
  gMiniSize    = 1 << PeekU(*gFile + $20)
  numFat       = PeekL(*gFile + $2C)
  firstDir     = PeekL(*gFile + $30)
  gMiniCutoff  = PeekL(*gFile + $38)
  firstMiniFat = PeekL(*gFile + $3C)
  numMiniFat   = PeekL(*gFile + $40)
  firstDifat   = PeekL(*gFile + $44)
  numDifat     = PeekL(*gFile + $48)

  If (gSectorSize <> 512 And gSectorSize <> 4096) Or gMiniSize < 16
    CfbClose() : ProcedureReturn #False
  EndIf
  per = gSectorSize / 4

  ; --- FAT-Sektoren sammeln (Header-DIFAT + DIFAT-Kette) ---
  For i = 0 To 108
    s = PeekL(*gFile + $4C + i * 4)
    If s >= 0 And ListSize(fatSecs()) < numFat
      AddElement(fatSecs()) : fatSecs() = s
    EndIf
  Next
  d = firstDifat : k = 0
  While d >= 0 And k < numDifat
    off = SectorOffset(d)
    If off + gSectorSize > gFileSize : Break : EndIf
    For i = 0 To per - 2
      s = PeekL(*gFile + off + i * 4)
      If s >= 0 And ListSize(fatSecs()) < numFat
        AddElement(fatSecs()) : fatSecs() = s
      EndIf
    Next
    d = PeekL(*gFile + off + (per - 1) * 4)
    k + 1
  Wend

  gFatCount = ListSize(fatSecs()) * per
  If gFatCount = 0
    CfbClose() : ProcedureReturn #False
  EndIf
  ReDim gFat.l(gFatCount - 1)
  j = 0
  ForEach fatSecs()
    off = SectorOffset(fatSecs())
    If off + gSectorSize <= gFileSize
      CopyMemory(*gFile + off, @gFat(j * per), gSectorSize)
    Else
      For i = 0 To per - 1 : gFat(j * per + i) = -1 : Next
    EndIf
    j + 1
  Next

  ; --- Verzeichnis ---
  dirBytes = CfbChainLength(firstDir) * gSectorSize
  *dir = CfbReadChain(firstDir, dirBytes, #False)
  If *dir = 0 Or dirBytes < 128
    If *dir : FreeMemory(*dir) : EndIf
    CfbClose() : ProcedureReturn #False
  EndIf
  dirCount = dirBytes / 128

  ; --- Mini-FAT und Mini-Stream (Root-Eintrag) ---
  If numMiniFat > 0 And firstMiniFat >= 0
    *mf = CfbReadChain(firstMiniFat, numMiniFat * gSectorSize, #False)
    If *mf
      gMiniFatCount = numMiniFat * per
      ReDim gMiniFat.l(gMiniFatCount - 1)
      CopyMemory(*mf, @gMiniFat(0), numMiniFat * gSectorSize)
      FreeMemory(*mf)
    EndIf
  EndIf
  rootStart = PeekL(*dir + $74)
  rootSize  = PeekL(*dir + $78) & $FFFFFFFF
  If rootSize > 0 And rootStart >= 0
    *gMiniStream = CfbReadChain(rootStart, rootSize, #False)
    If *gMiniStream : gMiniStreamSize = rootSize : EndIf
  EndIf

  ; --- Verzeichnisbaum iterativ durchlaufen (Rot-Schwarz-Baum) ---
  Protected Dim visited.b(dirCount)
  visited(0) = 1
  AddElement(stack()) : stack()\id = PeekL(*dir + $4C) : stack()\prefix = ""

  While ListSize(stack()) > 0
    LastElement(stack())
    id = stack()\id : prefix$ = stack()\prefix
    DeleteElement(stack())
    If id < 0 Or id >= dirCount : Continue : EndIf
    If visited(id) : Continue : EndIf
    visited(id) = 1

    *e = *dir + id * 128
    nameLen = PeekU(*e + $40)
    type    = PeekA(*e + $42)
    If nameLen >= 4 And nameLen <= 64
      name$ = PeekS(*e, nameLen / 2 - 1, #PB_Unicode)
    Else
      name$ = ""
    EndIf

    AddElement(stack()) : stack()\id = PeekL(*e + $44) : stack()\prefix = prefix$ ; links
    AddElement(stack()) : stack()\id = PeekL(*e + $48) : stack()\prefix = prefix$ ; rechts

    Select type
      Case 1 ; Storage
        AddElement(stack()) : stack()\id = PeekL(*e + $4C) : stack()\prefix = prefix$ + name$ + "/"
      Case 2 ; Stream
        AddMapElement(gStreams(), LCase(prefix$ + name$))
        gStreams()\path  = prefix$ + name$
        gStreams()\start = PeekL(*e + $74)
        gStreams()\size  = PeekL(*e + $78) & $FFFFFFFF
    EndSelect
  Wend

  FreeMemory(*dir)
  ProcedureReturn #True
EndProcedure

Procedure.i CfbHasStream(path$)
  ProcedureReturn Bool(FindMapElement(gStreams(), LCase(path$)) <> 0)
EndProcedure

; Liefert einen neuen Speicherblock mit dem Stream-Inhalt (Aufrufer gibt frei)
Procedure CfbReadStream(path$, *outSize.Integer)
  Protected *mem, start.l, size.q
  *outSize\i = 0
  If FindMapElement(gStreams(), LCase(path$)) = 0 : ProcedureReturn 0 : EndIf
  start = gStreams()\start
  size  = gStreams()\size
  If size < gMiniCutoff And *gMiniStream
    *mem = CfbReadChain(start, size, #True)
  Else
    *mem = CfbReadChain(start, size, #False)
  EndIf
  If *mem : *outSize\i = size : EndIf
  ProcedureReturn *mem
EndProcedure

; =====================================================================
;  Hilfsfunktionen
; =====================================================================

Procedure CopyBlock(*src, n.i)
  Protected *dst
  If n <= 0 Or *src = 0 : ProcedureReturn 0 : EndIf
  *dst = AllocateMemory(n, #PB_Memory_NoClear)
  If *dst : CopyMemory(*src, *dst, n) : EndIf
  ProcedureReturn *dst
EndProcedure

Procedure.s TypeName(t.i)
  Select t
    Case #T_Script : ProcedureReturn T("t_script")
    Case #T_Info   : ProcedureReturn T("t_info")
    Case #T_Image  : ProcedureReturn T("t_image")
    Case #T_Sound  : ProcedureReturn T("t_sound")
    Case #T_Font   : ProcedureReturn T("t_font")
  EndSelect
  ProcedureReturn "?"
EndProcedure

Procedure.s FormatSize(n.q)
  If n < 1024 : ProcedureReturn Str(n) + " B" : EndIf
  If n < 1024 * 1024 : ProcedureReturn StrD(n / 1024.0, 1) + " KB" : EndIf
  ProcedureReturn StrD(n / 1048576.0, 2) + " MB"
EndProcedure

Procedure.s SafeName(name$)
  Protected i, c$, r$
  For i = 1 To Len(name$)
    c$ = Mid(name$, i, 1)
    If FindString("\/:*?" + Chr(34) + "<>|", c$) Or Asc(c$) < 32
      r$ + "_"
    Else
      r$ + c$
    EndIf
  Next
  r$ = Trim(r$)
  If r$ = "" : r$ = "unbenannt" : EndIf
  ProcedureReturn r$
EndProcedure

; BIFF-String: Int32-Länge + ANSI-Zeichen
Procedure.s BiffString(*mem, size.i, pos.i)
  Protected n
  If pos + 4 > size : ProcedureReturn "" : EndIf
  n = PeekL(*mem + pos)
  If n <= 0 Or pos + 4 + n > size : ProcedureReturn "" : EndIf
  ProcedureReturn PeekS(*mem + pos + 4, n, #PB_Ascii)
EndProcedure

; Längenpräfix-String lesen und Position weitersetzen
Procedure.i ReadLenString(*mem, size.i, *pos.Integer, *out.String)
  Protected n, p = *pos\i
  If p + 4 > size : ProcedureReturn #False : EndIf
  n = PeekL(*mem + p)
  If n < 0 Or n > 4096 Or p + 4 + n > size : ProcedureReturn #False : EndIf
  If n > 0
    *out\s = PeekS(*mem + p + 4, n, #PB_Ascii)
  Else
    *out\s = ""
  EndIf
  *pos\i = p + 4 + n
  ProcedureReturn #True
EndProcedure

Procedure.i IsValidUTF8(*p, n.i)
  Protected i, k, c, cnt
  While i < n
    c = PeekA(*p + i)
    If c < $80
      cnt = 0
    ElseIf c & $E0 = $C0
      cnt = 1
    ElseIf c & $F0 = $E0
      cnt = 2
    ElseIf c & $F8 = $F0
      cnt = 3
    Else
      ProcedureReturn #False
    EndIf
    If i + cnt >= n And cnt > 0 : ProcedureReturn #False : EndIf
    For k = 1 To cnt
      If PeekA(*p + i + k) & $C0 <> $80 : ProcedureReturn #False : EndIf
    Next
    i + cnt + 1
  Wend
  ProcedureReturn #True
EndProcedure

Procedure.s DecodeText8(*p, n.i)
  Protected t$
  If n <= 0 Or *p = 0 : ProcedureReturn "" : EndIf
  If n >= 3 And PeekA(*p) = $EF And PeekA(*p + 1) = $BB And PeekA(*p + 2) = $BF
    If n = 3 : ProcedureReturn "" : EndIf
    t$ = PeekS(*p + 3, n - 3, #PB_UTF8 | #PB_ByteLength)
  ElseIf IsValidUTF8(*p, n)
    t$ = PeekS(*p, n, #PB_UTF8 | #PB_ByteLength)
  Else
    t$ = PeekS(*p, n, #PB_Ascii)
  EndIf
  ; Zeilenenden vereinheitlichen
  t$ = ReplaceString(t$, #CRLF$, #LF$)
  t$ = ReplaceString(t$, #CR$, #LF$)
  CompilerIf #PB_Compiler_OS = #PB_OS_Windows
    t$ = ReplaceString(t$, #LF$, #CRLF$)
  CompilerEndIf
  ProcedureReturn t$
EndProcedure

; Bildformat anhand der Signatur erkennen ("" = unbekannt)
Procedure.s DetectImageExt(*p, n.i)
  If n < 4 : ProcedureReturn "" : EndIf
  If PeekA(*p) = $89 And PeekA(*p + 1) = 'P' And PeekA(*p + 2) = 'N' And PeekA(*p + 3) = 'G' : ProcedureReturn "png" : EndIf
  If PeekA(*p) = $FF And PeekA(*p + 1) = $D8 : ProcedureReturn "jpg" : EndIf
  If PeekA(*p) = 'B' And PeekA(*p + 1) = 'M' : ProcedureReturn "bmp" : EndIf
  If PeekA(*p) = 'G' And PeekA(*p + 1) = 'I' And PeekA(*p + 2) = 'F' : ProcedureReturn "gif" : EndIf
  If PeekA(*p) = '#' And PeekA(*p + 1) = '?' : ProcedureReturn "hdr" : EndIf
  If PeekA(*p) = $76 And PeekA(*p + 1) = $2F And PeekA(*p + 2) = $31 And PeekA(*p + 3) = $01 : ProcedureReturn "exr" : EndIf
  If (PeekA(*p) = 'I' And PeekA(*p + 1) = 'I' And PeekA(*p + 2) = 42) Or (PeekA(*p) = 'M' And PeekA(*p + 1) = 'M' And PeekA(*p + 3) = 42)
    ProcedureReturn "tif"
  EndIf
  If n >= 12 And PeekS(*p, 4, #PB_Ascii) = "RIFF" And PeekS(*p + 8, 4, #PB_Ascii) = "WEBP" : ProcedureReturn "webp" : EndIf
  ProcedureReturn ""
EndProcedure

; Audioformat anhand der Signatur erkennen ("" = unbekannt)
Procedure.s DetectAudioExt(*p, n.i)
  If n < 4 : ProcedureReturn "" : EndIf
  Select PeekS(*p, 4, #PB_Ascii)
    Case "OggS" : ProcedureReturn "ogg"
    Case "fLaC" : ProcedureReturn "flac"
    Case "RIFF" : ProcedureReturn "wav"
  EndSelect
  If PeekS(*p, 3, #PB_Ascii) = "ID3" : ProcedureReturn "mp3" : EndIf
  If PeekA(*p) = $FF And (PeekA(*p + 1) & $E0) = $E0 : ProcedureReturn "mp3" : EndIf
  ProcedureReturn ""
EndProcedure

Procedure.i WriteRawFile(file$, *data, size.i)
  Protected f = CreateFile(#PB_Any, file$)
  If f = 0 : ProcedureReturn #False : EndIf
  If *data And size > 0 : WriteData(f, *data, size) : EndIf
  CloseFile(f)
  ProcedureReturn #True
EndProcedure

Procedure OpenWithSystem(file$)
  CompilerSelect #PB_Compiler_OS
    CompilerCase #PB_OS_Windows
      RunProgram(file$)
    CompilerCase #PB_OS_MacOS
      RunProgram("open", Chr(34) + file$ + Chr(34), "")
    CompilerDefault
      RunProgram("xdg-open", Chr(34) + file$ + Chr(34), "")
  CompilerEndSelect
EndProcedure

; =====================================================================
;  Bild-Hilfen: BGRA-Puffer -> Image, LZW-Decoder (BITS), WebP
; =====================================================================

; 32-Bit-BGRA-Puffer (top-down) in ein PureBasic-Image mit Alphakanal
Procedure.i ImageFromBGRA(*src, w.i, h.i, pitch.i)
  Protected img, *buf, dp, pf, rev, rgb, x, y, *d, *s, px.l

  If *src = 0 Or w <= 0 Or h <= 0 : ProcedureReturn 0 : EndIf
  img = CreateImage(#PB_Any, w, h, 32, #PB_Image_Transparent)
  If img = 0 : ProcedureReturn 0 : EndIf

  If StartDrawing(ImageOutput(img))
    *buf = DrawingBuffer()
    dp   = DrawingBufferPitch()
    pf   = DrawingBufferPixelFormat()
    rev  = Bool(pf & #PB_PixelFormat_ReversedY)
    rgb  = Bool(pf & #PB_PixelFormat_32Bits_RGB)
    For y = 0 To h - 1
      If rev
        *d = *buf + (h - 1 - y) * dp
      Else
        *d = *buf + y * dp
      EndIf
      *s = *src + y * pitch
      If rgb
        For x = 0 To w - 1
          px = PeekL(*s + x * 4)
          PokeL(*d + x * 4, (px & $FF00FF00) | ((px >> 16) & $FF) | ((px & $FF) << 16))
        Next
      Else
        CopyMemory(*s, *d, w * 4)
      EndIf
    Next
    StopDrawing()
  Else
    FreeImage(img)
    ProcedureReturn 0
  EndIf
  ProcedureReturn img
EndProcedure

; Image -> PNG-Datei im Speicher (Aufrufer gibt frei)
Procedure EncodePNG(img.i, *outSize.Integer)
  Protected *png
  *outSize\i = 0
  If img = 0 Or IsImage(img) = 0 : ProcedureReturn 0 : EndIf
  *png = EncodeImage(img, #PB_ImagePlugin_PNG, 0, 32)
  If *png : *outSize\i = MemorySize(*png) : EndIf
  ProcedureReturn *png
EndProcedure

; ---------------------------------------------------------------------
;  LZW-Decoder für VPX-"BITS"-Bilder
;  VPX speichert diese Bilder GIF-artig LZW-komprimiert (8-Bit-Symbole,
;  Codes 9..12 Bit, LSB zuerst, in Blöcken mit vorangestelltem
;  Längenbyte). Entpackt ergibt sich ein BGRA-Puffer (top-down).
; ---------------------------------------------------------------------
Global *gLzwSrc, gLzwSize.i, gLzwPos.i
Global gLzwBitsLeft.i, gLzwAvail.i, gLzwB1.i, gLzwCurSize.i, gLzwBlockIdx.i
Global Dim gLzwBlock.a(255)

Procedure.i LzwByte()
  If gLzwPos >= gLzwSize : ProcedureReturn -1 : EndIf
  gLzwPos + 1
  ProcedureReturn PeekA(*gLzwSrc + gLzwPos - 1)
EndProcedure

Procedure.i LzwFillBlock()
  Protected i, x
  gLzwAvail = LzwByte()
  If gLzwAvail <= 0 : ProcedureReturn #False : EndIf
  For i = 0 To gLzwAvail - 1
    x = LzwByte()
    If x < 0 : ProcedureReturn #False : EndIf
    gLzwBlock(i) = x
  Next
  gLzwBlockIdx = 0
  ProcedureReturn #True
EndProcedure

Procedure.i LzwGetCode()
  Protected ret
  If gLzwBitsLeft = 0
    If gLzwAvail <= 0
      If LzwFillBlock() = #False : ProcedureReturn -1 : EndIf
    EndIf
    gLzwB1 = gLzwBlock(gLzwBlockIdx) : gLzwBlockIdx + 1
    gLzwBitsLeft = 8
    gLzwAvail - 1
  EndIf
  ret = gLzwB1 >> (8 - gLzwBitsLeft)
  While gLzwCurSize > gLzwBitsLeft
    If gLzwAvail <= 0
      If LzwFillBlock() = #False : ProcedureReturn -1 : EndIf
    EndIf
    gLzwB1 = gLzwBlock(gLzwBlockIdx) : gLzwBlockIdx + 1
    ret | (gLzwB1 << gLzwBitsLeft)
    gLzwBitsLeft + 8
    gLzwAvail - 1
  Wend
  gLzwBitsLeft - gLzwCurSize
  ProcedureReturn ret & ((1 << gLzwCurSize) - 1)
EndProcedure

; entpackt nach *out (total Bytes); Rückgabe: Anzahl geschriebener Bytes
Procedure.i LzwDecode(*src, srcSize.i, *out, total.i)
  Protected Dim prefix.w(4096)
  Protected Dim suffix.a(4096)
  Protected Dim stack.a(4100)
  Protected c, oc, fc, code, sp, slot, topSlot, outPos
  Protected clear = 256, ending = 257, newcodes = 258

  *gLzwSrc = *src : gLzwSize = srcSize : gLzwPos = 0
  gLzwBitsLeft = 0 : gLzwAvail = 0 : gLzwCurSize = 9
  slot = newcodes : topSlot = 1 << gLzwCurSize

  Repeat
    c = LzwGetCode()
    If c < 0 Or c = ending : Break : EndIf

    If c = clear
      gLzwCurSize = 9 : slot = newcodes : topSlot = 1 << gLzwCurSize
      Repeat
        c = LzwGetCode()
      Until c <> clear
      If c < 0 Or c = ending : Break : EndIf
      If c >= slot : c = 0 : EndIf
      oc = c : fc = c
      If outPos >= total : Break : EndIf
      PokeA(*out + outPos, c) : outPos + 1
    Else
      code = c
      If code >= slot
        code = oc
        stack(sp) = fc : sp + 1
      EndIf
      While code >= newcodes And sp < 4096
        stack(sp) = suffix(code) : sp + 1
        code = prefix(code)
      Wend
      stack(sp) = code : sp + 1
      If slot < topSlot
        fc = code & $FF
        suffix(slot) = fc
        prefix(slot) = oc
        slot + 1
        oc = c
      EndIf
      If slot >= topSlot And gLzwCurSize < 12
        topSlot << 1
        gLzwCurSize + 1
      EndIf
      While sp > 0
        sp - 1
        If outPos < total
          PokeA(*out + outPos, stack(sp)) : outPos + 1
        EndIf
      Wend
      If outPos >= total : Break : EndIf
    EndIf
  ForEver

  ProcedureReturn outPos
EndProcedure

; BITS-Daten -> PNG im Speicher (Aufrufer gibt frei), 0 bei Fehler
Procedure DecodeBitsToPNG(*src, srcSize.i, w.i, h.i, *outSize.Integer)
  Protected *pix, total.q, i, allZero, img, *png

  *outSize\i = 0
  If w <= 0 Or h <= 0 Or w > 16384 Or h > 16384 : ProcedureReturn 0 : EndIf
  total = w * h * 4
  *pix = AllocateMemory(total)          ; mit 0 vorbelegt
  If *pix = 0 : ProcedureReturn 0 : EndIf

  If LzwDecode(*src, srcSize, *pix, total) <= 0
    FreeMemory(*pix)
    ProcedureReturn 0
  EndIf

  ; ältere Tische speichern Alpha = 0 -> dann komplett deckend
  allZero = #True
  For i = 3 To total - 1 Step 4
    If PeekA(*pix + i) <> 0 : allZero = #False : Break : EndIf
  Next
  If allZero
    For i = 3 To total - 1 Step 4
      PokeA(*pix + i, 255)
    Next
  EndIf

  img = ImageFromBGRA(*pix, w, h, w * 4)
  FreeMemory(*pix)
  If img
    *png = EncodePNG(img, *outSize)
    FreeImage(img)
  EndIf
  ProcedureReturn *png
EndProcedure

; ---------------------------------------------------------------------
;  WebP über die freie Google-Bibliothek libwebp (wird zur Laufzeit
;  geladen). Windows: libwebp.dll neben das Programm legen
;  (https://developers.google.com/speed/webp/download, Ordner bin\).
;  Linux/macOS: Paket "libwebp" installieren.
; ---------------------------------------------------------------------
PrototypeC.i ProtoWebPDecodeBGRA(*data, dataSize.i, *width, *height)
PrototypeC   ProtoWebPFree(*ptr)

Global gWebPLib.i
Global WebPDecodeBGRA_.ProtoWebPDecodeBGRA
Global WebPFree_.ProtoWebPFree

Procedure.i InitWebP()
  Protected dir$, lib
  Protected NewList names.s()
  dir$ = GetPathPart(ProgramFilename())

  CompilerSelect #PB_Compiler_OS
    CompilerCase #PB_OS_Windows
      AddElement(names()) : names() = dir$ + "libwebp.dll"
      AddElement(names()) : names() = dir$ + "webp.dll"
      AddElement(names()) : names() = dir$ + "libwebp-7.dll"
      AddElement(names()) : names() = "libwebp.dll"
      AddElement(names()) : names() = "libwebp-7.dll"
    CompilerCase #PB_OS_MacOS
      AddElement(names()) : names() = dir$ + "libwebp.dylib"
      AddElement(names()) : names() = "/opt/homebrew/lib/libwebp.dylib"
      AddElement(names()) : names() = "/usr/local/lib/libwebp.dylib"
      AddElement(names()) : names() = "libwebp.dylib"
    CompilerDefault
      AddElement(names()) : names() = dir$ + "libwebp.so"
      AddElement(names()) : names() = "libwebp.so.7"
      AddElement(names()) : names() = "libwebp.so.6"
      AddElement(names()) : names() = "libwebp.so"
  CompilerEndSelect

  ForEach names()
    lib = OpenLibrary(#PB_Any, names())
    If lib
      If GetFunction(lib, "WebPDecodeBGRA")
        gWebPLib = lib
        WebPDecodeBGRA_ = GetFunction(lib, "WebPDecodeBGRA")
        WebPFree_       = GetFunction(lib, "WebPFree")   ; ab libwebp 1.0
        ProcedureReturn #True
      EndIf
      CloseLibrary(lib)
    EndIf
  Next
  ProcedureReturn #False
EndProcedure

Procedure.i WebPToImage(*data, size.i)
  Protected w.l, h.l, *px, img
  If gWebPLib = 0 Or WebPDecodeBGRA_ = 0 : ProcedureReturn 0 : EndIf
  *px = WebPDecodeBGRA_(*data, size, @w, @h)
  If *px = 0 : ProcedureReturn 0 : EndIf
  img = ImageFromBGRA(*px, w, h, w * 4)
  If WebPFree_ : WebPFree_(*px) : EndIf
  ProcedureReturn img
EndProcedure

; Bild aus Speicher laden – alle unterstützten Formate inkl. WebP
Procedure.i CatchImageEx(*data, size.i, ext$)
  If *data = 0 Or size <= 0 : ProcedureReturn 0 : EndIf
  If ext$ = "webp"
    ProcedureReturn WebPToImage(*data, size)
  EndIf
  ProcedureReturn CatchImage(#PB_Any, *data, size)
EndProcedure

; =====================================================================
;  VPX-Inhalte parsen
; =====================================================================

; --- Script aus GameStg/GameData ---
Procedure ParseGameData(*mem, size.i)
  Protected pos, len, p, n, tag$
  While pos + 8 <= size
    len  = PeekL(*mem + pos)
    tag$ = PeekS(*mem + pos + 4, 4, #PB_Ascii)
    p    = pos + 8
    If tag$ = "CODE"
      ; nach dem Tag folgt: Int32 Länge + Script-Bytes
      If p + 4 <= size
        n = PeekL(*mem + p)
        If n > 0 And p + 4 + n <= size
          AddElement(gItems())
          gItems()\type = #T_Script
          gItems()\name = "{name_script}"
          gItems()\syntax = #SYN_VBS
          gItems()\ext  = "vbs"
          gItems()\data = CopyBlock(*mem + p + 4, n)
          gItems()\size = n
          gItems()\text = DecodeText8(*mem + p + 4, n)
          gItems()\info = Str(CountString(gItems()\text, #LF$) + 1) + " {lines}"
        EndIf
      EndIf
      Break
    EndIf
    If tag$ = "ENDB" Or len < 4 Or p + len - 4 > size : Break : EndIf
    pos = p + len - 4
  Wend
EndProcedure

; --- Bild aus GameStg/ImageN ---
Procedure ParseImage(*mem, size.i, index.i)
  Protected pos, len, p, tag$, inSub, w, h, path$, sub$, dataPos = -1, dataLen, bits, ext$
  Protected bitsPos, *png, pngSize.i

  While pos + 8 <= size
    len  = PeekL(*mem + pos)
    tag$ = PeekS(*mem + pos + 4, 4, #PB_Ascii)
    p    = pos + 8
    If len < 4 Or p + len - 4 > size : Break : EndIf

    Select tag$
      Case "NAME"
        If inSub = #False : sub$ = BiffString(*mem, size, p) : EndIf
      Case "PATH"
        If path$ = "" : path$ = BiffString(*mem, size, p) : EndIf
      Case "WDTH"
        If len >= 8 And inSub = #False : w = PeekL(*mem + p) : EndIf
      Case "HGHT"
        If len >= 8 And inSub = #False : h = PeekL(*mem + p) : EndIf
      Case "JPEG"
        inSub = #True ; eingebettete Datei: Sub-Records folgen direkt
      Case "DATA"
        If inSub : dataPos = p : dataLen = len - 4 : EndIf
      Case "BITS"
        bits = #True  ; LZW-komprimierte Rohpixel, ohne Längenangabe
        bitsPos = p + len - 4
        Break
      Case "ENDB"
        If inSub : inSub = #False : Else : Break : EndIf
    EndSelect
    pos = p + len - 4
  Wend

  AddElement(gItems())
  gItems()\type = #T_Image
  gItems()\name = sub$
  If gItems()\name = "" : gItems()\name = "Image" + Str(index) : EndIf

  If dataPos >= 0 And dataLen > 0
    gItems()\data = CopyBlock(*mem + dataPos, dataLen)
    gItems()\size = dataLen
    ext$ = DetectImageExt(*mem + dataPos, dataLen)
    If ext$ = "" : ext$ = LCase(GetExtensionPart(path$)) : EndIf
    If ext$ = "" : ext$ = "bin" : EndIf
    gItems()\ext  = ext$
    gItems()\info = Str(w) + " x " + Str(h) + "  " + UCase(ext$)
  ElseIf bits
    ; Rohpixel entpacken und als PNG ablegen (Anzeige + Export)
    If bitsPos < size
      *png = DecodeBitsToPNG(*mem + bitsPos, size - bitsPos, w, h, @pngSize)
    EndIf
    If *png
      gItems()\data = *png
      gItems()\size = pngSize
      gItems()\ext  = "png"
      gItems()\info = Str(w) + " x " + Str(h) + "  BITS " + Chr($2192) + " PNG"
    Else
      gItems()\ext  = ""
      gItems()\info = Str(w) + " x " + Str(h) + "  {bits_unsup}"
    EndIf
  Else
    gItems()\info = "{no_imgdata}"
  EndIf
EndProcedure

; WAVEFORMATEX (18 Byte) + Int32 Länge + PCM -> komplette WAV-Datei
Procedure.i TryWaveFormat(*mem, size.i, pos.i)
  Protected fmt, ch, rate, bits, avg, n, *dst

  If pos + 22 > size : ProcedureReturn #False : EndIf
  fmt  = PeekU(*mem + pos)
  ch   = PeekU(*mem + pos + 2)
  rate = PeekL(*mem + pos + 4)
  avg  = PeekL(*mem + pos + 8)
  bits = PeekU(*mem + pos + 14)
  n    = PeekL(*mem + pos + 18)
  If (fmt <> 1 And fmt <> 3 And fmt <> $FFFE) Or ch < 1 Or ch > 8 Or rate < 4000 Or rate > 384000
    ProcedureReturn #False
  EndIf
  If n < 0 Or pos + 22 + n > size : ProcedureReturn #False : EndIf

  If n >= 12 And PeekS(*mem + pos + 22, 4, #PB_Ascii) = "RIFF"
    ; Daten sind bereits eine vollständige WAV-Datei
    gItems()\data = CopyBlock(*mem + pos + 22, n)
    gItems()\size = n
  Else
    *dst = AllocateMemory(44 + n)
    If *dst = 0 : ProcedureReturn #False : EndIf
    PokeL(*dst,      $46464952)   ; "RIFF"
    PokeL(*dst + 4,  36 + n)
    PokeL(*dst + 8,  $45564157)   ; "WAVE"
    PokeL(*dst + 12, $20746D66)   ; "fmt "
    PokeL(*dst + 16, 16)
    CopyMemory(*mem + pos, *dst + 20, 16)
    If fmt = $FFFE : PokeU(*dst + 20, 1) : EndIf
    PokeL(*dst + 36, $61746164)   ; "data"
    PokeL(*dst + 40, n)
    If n > 0 : CopyMemory(*mem + pos + 22, *dst + 44, n) : EndIf
    gItems()\data = *dst
    gItems()\size = 44 + n
  EndIf

  gItems()\ext = "wav"
  gItems()\info = "WAV " + Str(rate) + " Hz, " + Str(bits) + " Bit, "
  If ch = 1 : gItems()\info + "Mono" : ElseIf ch = 2 : gItems()\info + "Stereo" : Else : gItems()\info + Str(ch) + " {channels}" : EndIf
  If avg > 0 : gItems()\info + ", " + StrD(n / (avg * 1.0), 2) + " s" : EndIf
  ProcedureReturn #True
EndProcedure

; Int32 Länge + komplette Audiodatei (OGG, MP3, FLAC ...)
Procedure.i TryRawAudio(*mem, size.i, pos.i, pathExt$)
  Protected n, ext$
  If pos + 4 > size : ProcedureReturn #False : EndIf
  n = PeekL(*mem + pos)
  If n <= 0 Or pos + 4 + n > size : ProcedureReturn #False : EndIf
  ext$ = DetectAudioExt(*mem + pos + 4, n)
  If ext$ = ""
    If pathExt$ = "" Or pathExt$ = "wav" : ProcedureReturn #False : EndIf
    ext$ = pathExt$
  EndIf
  gItems()\data = CopyBlock(*mem + pos + 4, n)
  gItems()\size = n
  gItems()\ext  = ext$
  gItems()\info = UCase(ext$)
  ProcedureReturn #True
EndProcedure

; --- Sound aus GameStg/SoundN ---
Procedure ParseSound(*mem, size.i, index.i)
  Protected pos.i, base.i, try, ok, name$, path$, pathExt$
  Protected s.String

  AddElement(gItems())
  gItems()\type = #T_Sound

  If ReadLenString(*mem, size, @pos, @s) : name$ = s\s : EndIf
  If ReadLenString(*mem, size, @pos, @s) : path$ = s\s : EndIf
  gItems()\name = name$
  If gItems()\name = "" : gItems()\name = "Sound" + Str(index) : EndIf
  pathExt$ = LCase(GetExtensionPart(path$))
  base = pos

  ; Variante 0: mit internem (Kleinbuchstaben-)Namen  (Standard bei VPX)
  ; Variante 1: ohne diesen Namen
  For try = 0 To 1
    pos = base
    If try = 0
      If ReadLenString(*mem, size, @pos, @s) = #False : Continue : EndIf
    EndIf
    If pathExt$ = "wav" Or pathExt$ = ""
      ok = TryWaveFormat(*mem, size, pos)
      If Not ok : ok = TryRawAudio(*mem, size, pos, pathExt$) : EndIf
    Else
      ok = TryRawAudio(*mem, size, pos, pathExt$)
      If Not ok : ok = TryWaveFormat(*mem, size, pos) : EndIf
    EndIf
    If ok : Break : EndIf
  Next

  If Not ok
    gItems()\info = "{snd_unknown}"
  EndIf
EndProcedure

; --- Schrift aus GameStg/FontN (PinBinary-Records) ---
Procedure ParseFont(*mem, size.i, index.i)
  Protected pos, len, p, tag$, name$, path$, dataPos = -1, dataLen, ext$

  While pos + 8 <= size
    len  = PeekL(*mem + pos)
    tag$ = PeekS(*mem + pos + 4, 4, #PB_Ascii)
    p    = pos + 8
    If len < 4 Or p + len - 4 > size : Break : EndIf
    Select tag$
      Case "NAME" : name$ = BiffString(*mem, size, p)
      Case "PATH" : path$ = BiffString(*mem, size, p)
      Case "DATA" : dataPos = p : dataLen = len - 4
      Case "ENDB" : Break
    EndSelect
    pos = p + len - 4
  Wend

  AddElement(gItems())
  gItems()\type = #T_Font
  gItems()\name = name$
  If gItems()\name = "" : gItems()\name = "Font" + Str(index) : EndIf
  ext$ = LCase(GetExtensionPart(path$))
  If ext$ = "" : ext$ = "ttf" : EndIf
  gItems()\ext = ext$
  If dataPos >= 0 And dataLen > 0
    gItems()\data = CopyBlock(*mem + dataPos, dataLen)
    gItems()\size = dataLen
    gItems()\info = UCase(ext$)
  Else
    gItems()\info = "{no_data}"
  EndIf
EndProcedure

; --- Tabellen-Infos (TableInfo/*, UTF-16) ---
Procedure ParseTableInfo()
  Protected NewList paths.s()
  Protected *m, sz.i, ext$, t$

  ForEach gStreams()
    If Left(MapKey(gStreams()), 10) = "tableinfo/"
      AddElement(paths()) : paths() = gStreams()\path
    EndIf
  Next
  SortList(paths(), #PB_Sort_Ascending | #PB_Sort_NoCase)

  ForEach paths()
    *m = CfbReadStream(paths(), @sz)
    If *m = 0 : Continue : EndIf
    ext$ = DetectImageExt(*m, sz)
    AddElement(gItems())
    gItems()\name = StringField(paths(), 2, "/")
    If ext$ <> ""
      ; z.B. TableInfo/Screenshot
      gItems()\type = #T_Image
      gItems()\ext  = ext$
      gItems()\data = CopyBlock(*m, sz)
      gItems()\size = sz
      gItems()\info = UCase(ext$)
    Else
      gItems()\type = #T_Info
      gItems()\ext  = "txt"
      If sz >= 2
        t$ = PeekS(*m, sz / 2, #PB_Unicode)
      Else
        t$ = ""
      EndIf
      t$ = ReplaceString(t$, #CRLF$, #LF$)
      CompilerIf #PB_Compiler_OS = #PB_OS_Windows
        t$ = ReplaceString(t$, #LF$, #CRLF$)
      CompilerEndIf
      gItems()\text = t$
      t$ = ReplaceString(ReplaceString(t$, #CR$, " "), #LF$, " ")
      If Len(t$) > 60 : t$ = Left(t$, 57) + "..." : EndIf
      gItems()\info = t$
    EndIf
    FreeMemory(*m)
  Next
EndProcedure

; =====================================================================
;  Backglass-Dateien (*.directb2s)
;  Aufbau: XML, Bilder (Backglass, DMD, Thumbnail, Bulbs, Reels ...)
;  stecken Base64-kodiert in Attributen (meist "Value", "Image",
;  "OffImage") oder seltener im Text eines Knotens.
; =====================================================================
Global gB2SImages.i, gB2SSounds.i

; Base64 -> neuer Speicherblock (Aufrufer gibt frei)
Procedure B2SDecode(value$, *outSize.Integer)
  Protected *buf, n, cap
  *outSize\i = 0
  If FindString(value$, #LF$) Or FindString(value$, #CR$) Or FindString(value$, " ") Or FindString(value$, #TAB$)
    value$ = RemoveString(value$, #CR$)
    value$ = RemoveString(value$, #LF$)
    value$ = RemoveString(value$, " ")
    value$ = RemoveString(value$, #TAB$)
  EndIf
  cap = Len(value$) * 3 / 4 + 8
  *buf = AllocateMemory(cap)
  If *buf = 0 : ProcedureReturn 0 : EndIf
  n = Base64Decoder(value$, *buf, cap)
  If n <= 0
    FreeMemory(*buf)
    ProcedureReturn 0
  EndIf
  *outSize\i = n
  ProcedureReturn *buf
EndProcedure

; Prüft anhand der ersten Bytes, ob ein Base64-Text ein Bild/Sound ist.
; Rückgabe: "img:png", "snd:ogg" ... oder ""
Procedure.s B2SProbe(value$)
  Protected *tmp, n, head$, ext$, result$
  If Len(value$) < 64 : ProcedureReturn "" : EndIf
  head$ = Trim(Left(LTrim(value$), 48))
  head$ = Left(head$, (Len(head$) / 4) * 4)
  If head$ = "" : ProcedureReturn "" : EndIf
  *tmp = AllocateMemory(64)
  If *tmp = 0 : ProcedureReturn "" : EndIf
  n = Base64Decoder(head$, *tmp, 64)
  If n >= 4
    ext$ = DetectImageExt(*tmp, n)
    If ext$ <> ""
      result$ = "img:" + ext$
    Else
      ext$ = DetectAudioExt(*tmp, n)
      If ext$ <> "" : result$ = "snd:" + ext$ : EndIf
    EndIf
  EndIf
  FreeMemory(*tmp)
  ProcedureReturn result$
EndProcedure

; Bildgröße aus PNG- bzw. BMP-Header ("" wenn unbekannt)
Procedure.s QuickImageSize(*p, n.i)
  Protected w, h
  If n >= 24 And PeekA(*p) = $89 And PeekA(*p + 1) = 'P'
    w = (PeekA(*p + 16) << 24) | (PeekA(*p + 17) << 16) | (PeekA(*p + 18) << 8) | PeekA(*p + 19)
    h = (PeekA(*p + 20) << 24) | (PeekA(*p + 21) << 16) | (PeekA(*p + 22) << 8) | PeekA(*p + 23)
    ProcedureReturn Str(w) + " x " + Str(h) + "  "
  EndIf
  If n >= 26 And PeekA(*p) = 'B' And PeekA(*p + 1) = 'M'
    w = PeekL(*p + 18)
    h = Abs(PeekL(*p + 22))
    ProcedureReturn Str(w) + " x " + Str(h) + "  "
  EndIf
  ProcedureReturn ""
EndProcedure

; Base64-Daten als Bild/Sound in die Liste aufnehmen.
; Rückgabe: Kurzinfo für die XML-Übersicht, "" wenn nichts hinzugefügt wurde.
Procedure.s B2SAddBinary(value$, label$, attr$)
  Protected kind$, ext$, *d, sz.i, name$

  kind$ = B2SProbe(value$)
  If kind$ = "" : ProcedureReturn "" : EndIf
  *d = B2SDecode(value$, @sz)
  If *d = 0 : ProcedureReturn "" : EndIf

  ext$ = StringField(kind$, 2, ":")
  ; echte Endung nach vollständiger Dekodierung noch einmal prüfen
  If Left(kind$, 4) = "img:"
    If DetectImageExt(*d, sz) <> "" : ext$ = DetectImageExt(*d, sz) : EndIf
  EndIf

  name$ = label$
  If attr$ <> "" And attr$ <> "Value" And attr$ <> "Image"
    name$ + "  [" + attr$ + "]"
  EndIf

  AddElement(gItems())
  gItems()\name = name$
  gItems()\ext  = ext$
  gItems()\data = *d
  gItems()\size = sz
  If Left(kind$, 4) = "img:"
    gItems()\type = #T_Image
    gItems()\info = QuickImageSize(*d, sz) + UCase(ext$)
    gB2SImages + 1
    ProcedureReturn gItems()\info + ", " + FormatSize(sz)   ; sprachneutral (schnell bei großen Dateien)
  Else
    gItems()\type = #T_Sound
    gItems()\info = UCase(ext$)
    gB2SSounds + 1
    ProcedureReturn gItems()\info + ", " + FormatSize(sz)   ; sprachneutral (schnell bei großen Dateien)
  EndIf
EndProcedure

Procedure.i B2SHasElementChild(node)
  Protected child = ChildXMLNode(node)
  While child
    If XMLNodeType(child) = #PB_XML_Normal : ProcedureReturn #True : EndIf
    child = NextXMLNode(child)
  Wend
  ProcedureReturn #False
EndProcedure

; XML-Baum rekursiv durchlaufen: Bilder/Sounds sammeln und eine
; lesbare Übersicht (ohne Base64-Datenberge) erzeugen.
Procedure B2SWalk(node, parent$, depth.i, *out.String)
  Protected child, name$, label$, attr$, val$, ind$, line$, t$, res$, hasChildren
  Protected q$ = Chr(34)

  If XMLNodeType(node) <> #PB_XML_Normal : ProcedureReturn : EndIf

  name$ = GetXMLNodeName(node)
  ind$  = Space(depth * 2)

  ; sprechende Bezeichnung für die Liste
  label$ = name$
  If parent$ <> "" : label$ = parent$ + "/" + name$ : EndIf
  t$ = GetXMLAttribute(node, "Name")
  If t$ <> "" : label$ + " " + t$ : EndIf
  t$ = GetXMLAttribute(node, "ID")
  If t$ <> "" : label$ + " #" + t$ : EndIf
  t$ = GetXMLAttribute(node, "Text")
  If t$ <> "" And Len(t$) < 40 : label$ + " '" + t$ + "'" : EndIf

  line$ = ind$ + "<" + name$
  If ExamineXMLAttributes(node)
    While NextXMLAttribute(node)
      attr$ = XMLAttributeName(node)
      val$  = XMLAttributeValue(node)
      res$  = ""
      If Len(val$) >= 64
        res$ = B2SAddBinary(val$, label$, attr$)
      EndIf
      If res$ <> ""
        line$ + " " + attr$ + "=" + q$ + "[" + res$ + "]" + q$
      Else
        If Len(val$) > 200 : val$ = Left(val$, 200) + "..." : EndIf
        line$ + " " + attr$ + "=" + q$ + val$ + q$
      EndIf
    Wend
  EndIf

  hasChildren = B2SHasElementChild(node)

  ; Base64 oder Text direkt im Knoten
  If hasChildren = #False
    t$ = Trim(GetXMLNodeText(node))
    If t$ <> ""
      res$ = ""
      If Len(t$) >= 64 : res$ = B2SAddBinary(t$, label$, "") : EndIf
      If res$ <> ""
        *out\s + line$ + ">[" + res$ + "]</" + name$ + ">" + #NL$
      Else
        If Len(t$) > 200 : t$ = Left(t$, 200) + "..." : EndIf
        *out\s + line$ + ">" + t$ + "</" + name$ + ">" + #NL$
      EndIf
    Else
      *out\s + line$ + " />" + #NL$
    EndIf
    ProcedureReturn
  EndIf

  *out\s + line$ + ">" + #NL$
  child = ChildXMLNode(node)
  While child
    B2SWalk(child, name$, depth + 1, *out)
    child = NextXMLNode(child)
  Wend
  *out\s + ind$ + "</" + name$ + ">" + #NL$
EndProcedure

; =====================================================================
;  Textanzeige mit Scintilla und eigener Syntaxfärbung
;  (VBScript für das Tisch-Script, XML für die Backglass-Struktur).
;  Die Färbung wird selbst berechnet und mit SCI_SETSTYLINGEX in einem
;  Rutsch gesetzt – unabhängig davon, ob die Scintilla-Version von
;  PureBasic eingebaute Lexer mitbringt.
; =====================================================================

Enumeration SciStyles
  #STY_DEFAULT       ; 0
  #STY_COMMENT
  #STY_STRING
  #STY_NUMBER
  #STY_KEYWORD
  #STY_BUILTIN
  #STY_OPERATOR
  #STY_XML_TAG
  #STY_XML_ATTR
  #STY_XML_VALUE
  #STY_XML_COMMENT
  #STY_XML_PI
  #STY_XML_MARKER
  #STY_XML_ENTITY
EndEnumeration

Global NewMap gVbsWords.i()

Procedure AddVbsWords(list$, style.i)
  Protected i, n = CountString(list$, " ") + 1, w$
  For i = 1 To n
    w$ = LCase(StringField(list$, i, " "))
    If w$ <> "" : gVbsWords(w$) = style : EndIf
  Next
EndProcedure

Procedure InitVbsWords()
  ; Sprachschlüsselwörter
  AddVbsWords("and as byref byval call case class const default dim do each else elseif empty end " +
              "eqv erase error execute executeglobal exit explicit false for function get global goto " +
              "if imp in is let loop me mod new next not nothing null on option or preserve private " +
              "property public randomize redim rem resume select set step stop sub then to true until " +
              "wend while with xor", #STY_KEYWORD)
  ; eingebaute Funktionen und häufige VPX-/VPinMAME-Befehle
  AddVbsWords("abs array asc atn cbool cbyte ccur cdate cdbl chr cint clng cos createobject csng cstr " +
              "date dateadd datediff datepart dateserial day eval exp filter fix formatnumber getobject " +
              "getref hex hour instr instrrev int isarray isdate isempty isnull isnumeric isobject join " +
              "lbound lcase left len log ltrim mid minute month msgbox now oct replace rgb right rnd round " +
              "rtrim second sgn sin space split sqr strcomp string strreverse tan time timer trim typename " +
              "ubound ucase vartype weekday year " +
              "playsound stopsound playmusic endmusic loadvpm loadcontroller vpminit vpmtimer controller " +
              "activeball getballs gameitems keydownhandler keyuphandler addscore dof lampz playsoundat " +
              "randomsoundat soundfx volume pan audiopan audiofade ballvel ballspeed table1 " +
              "showdt plungerkey leftflipperkey rightflipperkey leftmagnasave rightmagnasave startgamekey " +
              "addcreditkey lockbarkey mechanicaltilt lefttiltkey righttiltkey centertiltkey", #STY_BUILTIN)
EndProcedure

; ---------- Hilfen auf UTF-8-Bytes ----------
Macro IsDigitB(b)
  Bool((b) >= '0' And (b) <= '9')
EndMacro
Macro IsAlphaB(b)
  Bool(((b) >= 'a' And (b) <= 'z') Or ((b) >= 'A' And (b) <= 'Z') Or (b) = '_' Or (b) >= $80)
EndMacro
Macro IsSpaceB(b)
  Bool((b) = 32 Or (b) = 9 Or (b) = 10 Or (b) = 13)
EndMacro

; prüft, ob an Position i genau die ASCII-Folge pat$ steht
Procedure.i MatchAt(*t, n.i, i.i, pat$)
  Protected k, m = Len(pat$)
  If i + m > n : ProcedureReturn #False : EndIf
  For k = 0 To m - 1
    If PeekA(*t + i + k) <> Asc(Mid(pat$, k + 1, 1)) : ProcedureReturn #False : EndIf
  Next
  ProcedureReturn #True
EndProcedure

Procedure.i FindBytes(*t, n.i, start.i, pat$)
  ; sucht die ASCII-Zeichenfolge pat$ ab start, Rückgabe Position oder -1
  Protected i, k, m = Len(pat$), ok
  For i = start To n - m
    ok = #True
    For k = 0 To m - 1
      If PeekA(*t + i + k) <> Asc(Mid(pat$, k + 1, 1)) : ok = #False : Break : EndIf
    Next
    If ok : ProcedureReturn i : EndIf
  Next
  ProcedureReturn -1
EndProcedure

Procedure FillStyle(*s, from.i, count.i, style.i)
  If count > 0 : FillMemory(*s + from, count, style, #PB_Byte) : EndIf
EndProcedure

; ---------- VBScript ----------
Procedure StyleVbs(*t, n.i, *s)
  Protected i, j, c, b, word$, prev

  While i < n
    c = PeekA(*t + i)

    If c = 39                                   ; ' Kommentar
      j = i
      While j < n And PeekA(*t + j) <> 10 And PeekA(*t + j) <> 13 : j + 1 : Wend
      FillStyle(*s, i, j - i, #STY_COMMENT) : i = j

    ElseIf c = 34                               ; "String" ("" = Escape)
      j = i + 1
      While j < n
        b = PeekA(*t + j)
        If b = 34
          If j + 1 < n And PeekA(*t + j + 1) = 34
            j + 2 : Continue
          EndIf
          j + 1 : Break
        ElseIf b = 10 Or b = 13
          Break
        EndIf
        j + 1
      Wend
      FillStyle(*s, i, j - i, #STY_STRING) : i = j

    ElseIf c = '&' And i + 1 < n And (PeekA(*t + i + 1) = 'h' Or PeekA(*t + i + 1) = 'H')   ; &HFF
      j = i + 2
      While j < n
        b = PeekA(*t + j)
        If IsDigitB(b) Or (b >= 'a' And b <= 'f') Or (b >= 'A' And b <= 'F') Or b = '&' : j + 1 : Else : Break : EndIf
      Wend
      FillStyle(*s, i, j - i, #STY_NUMBER) : i = j

    ElseIf IsDigitB(c) Or (c = '.' And i + 1 < n And IsDigitB(PeekA(*t + i + 1)) And (i = 0 Or IsAlphaB(PeekA(*t + i - 1)) = 0))
      j = i + 1
      While j < n
        b = PeekA(*t + j)
        If IsDigitB(b) Or b = '.' Or b = 'e' Or b = 'E' : j + 1 : Else : Break : EndIf
      Wend
      FillStyle(*s, i, j - i, #STY_NUMBER) : i = j

    ElseIf IsAlphaB(c)                          ; Bezeichner / Schlüsselwort
      j = i + 1
      While j < n
        b = PeekA(*t + j)
        If IsAlphaB(b) Or IsDigitB(b) : j + 1 : Else : Break : EndIf
      Wend
      prev = 0
      If i > 0 : prev = PeekA(*t + i - 1) : EndIf
      word$ = LCase(PeekS(*t + i, j - i, #PB_Ascii))
      If word$ = "rem" And prev <> '.' And (j >= n Or IsSpaceB(PeekA(*t + j)) Or PeekA(*t + j) = ':')
        While j < n And PeekA(*t + j) <> 10 And PeekA(*t + j) <> 13 : j + 1 : Wend
        FillStyle(*s, i, j - i, #STY_COMMENT)
      ElseIf prev <> '.' And FindMapElement(gVbsWords(), word$)
        FillStyle(*s, i, j - i, gVbsWords())
      Else
        FillStyle(*s, i, j - i, #STY_DEFAULT)
      EndIf
      i = j

    ElseIf FindString("=+-*/\<>&^(),.:;", Chr(c))
      PokeA(*s + i, #STY_OPERATOR) : i + 1

    Else
      PokeA(*s + i, #STY_DEFAULT) : i + 1
    EndIf
  Wend
EndProcedure

; ---------- XML ----------
Procedure StyleXml(*t, n.i, *s)
  Protected i, j, k, c, b, q, e

  While i < n
    c = PeekA(*t + i)

    If c = '<'
      If MatchAt(*t, n, i, "<!--")
        e = FindBytes(*t, n, i + 4, "-->")
        If e < 0 : j = n : Else : j = e + 3 : EndIf
        FillStyle(*s, i, j - i, #STY_XML_COMMENT) : i = j
      ElseIf i + 1 < n And (PeekA(*t + i + 1) = '?' Or PeekA(*t + i + 1) = '!')
        j = i + 1
        While j < n And PeekA(*t + j) <> '>' : j + 1 : Wend
        If j < n : j + 1 : EndIf
        FillStyle(*s, i, j - i, #STY_XML_PI) : i = j
      Else
        ; <tag ...> bzw. </tag>
        j = i + 1
        If j < n And PeekA(*t + j) = '/' : j + 1 : EndIf
        While j < n
          b = PeekA(*t + j)
          If IsSpaceB(b) Or b = '>' Or b = '/' : Break : EndIf
          j + 1
        Wend
        FillStyle(*s, i, j - i, #STY_XML_TAG)
        ; Attribute
        While j < n
          b = PeekA(*t + j)
          If b = '>'
            PokeA(*s + j, #STY_XML_TAG) : j + 1 : Break
          ElseIf b = '/' And j + 1 < n And PeekA(*t + j + 1) = '>'
            FillStyle(*s, j, 2, #STY_XML_TAG) : j + 2 : Break
          ElseIf IsSpaceB(b)
            PokeA(*s + j, #STY_DEFAULT) : j + 1
          ElseIf b = 34 Or b = 39
            q = b : k = j + 1
            While k < n And PeekA(*t + k) <> q : k + 1 : Wend
            If k < n : k + 1 : EndIf
            If j + 1 < n And PeekA(*t + j + 1) = '['
              FillStyle(*s, j, k - j, #STY_XML_MARKER)     ; [PNG 1920 x 1080, ...]
            Else
              FillStyle(*s, j, k - j, #STY_XML_VALUE)
            EndIf
            j = k
          ElseIf b = '='
            PokeA(*s + j, #STY_OPERATOR) : j + 1
          ElseIf b = '<'
            Break                                        ; kaputter Tag
          Else
            k = j
            While k < n
              b = PeekA(*t + k)
              If IsSpaceB(b) Or b = '=' Or b = '>' Or b = '/' Or b = 34 Or b = 39 Or b = '<' : Break : EndIf
              k + 1
            Wend
            If k = j : k = j + 1 : EndIf
            FillStyle(*s, j, k - j, #STY_XML_ATTR)
            j = k
          EndIf
        Wend
        i = j
      EndIf

    ElseIf c = '&'                                       ; &amp; &lt; ...
      j = i + 1
      While j < n And j - i < 12 And PeekA(*t + j) <> ';' And IsSpaceB(PeekA(*t + j)) = 0 : j + 1 : Wend
      If j < n And PeekA(*t + j) = ';'
        FillStyle(*s, i, j - i + 1, #STY_XML_ENTITY) : i = j + 1
      Else
        PokeA(*s + i, #STY_DEFAULT) : i + 1
      EndIf

    ElseIf c = '['                                       ; [Bild-Markierung] im Text
      j = i + 1
      While j < n And PeekA(*t + j) <> ']' And PeekA(*t + j) <> 10 And PeekA(*t + j) <> '<' : j + 1 : Wend
      If j < n And PeekA(*t + j) = ']' : j + 1 : EndIf
      FillStyle(*s, i, j - i, #STY_XML_MARKER) : i = j

    Else
      PokeA(*s + i, #STY_DEFAULT) : i + 1
    EndIf
  Wend
EndProcedure

; ---------- Scintilla einrichten ----------
Procedure SciStyle(style.i, fore.i, bold.i = #False, italic.i = #False)
  ScintillaSendMessage(#G_Text, #SCI_STYLESETFORE, style, fore)
  ScintillaSendMessage(#G_Text, #SCI_STYLESETBOLD, style, bold)
  ScintillaSendMessage(#G_Text, #SCI_STYLESETITALIC, style, italic)
EndProcedure

Procedure SciSetup()
  Protected font$, size, *f

  CompilerSelect #PB_Compiler_OS
    CompilerCase #PB_OS_Windows : font$ = "Consolas"  : size = 10
    CompilerCase #PB_OS_MacOS   : font$ = "Menlo"     : size = 12
    CompilerDefault             : font$ = "Monospace" : size = 10
  CompilerEndSelect

  ScintillaSendMessage(#G_Text, #SCI_SETCODEPAGE, #SC_CP_UTF8)

  ; Schriftname muss als 8-Bit-String übergeben werden
  *f = AllocateMemory(StringByteLength(font$, #PB_UTF8) + 1)
  If *f
    PokeS(*f, font$, -1, #PB_UTF8)
    ScintillaSendMessage(#G_Text, #SCI_STYLESETFONT, #STYLE_DEFAULT, *f)
    FreeMemory(*f)
  EndIf
  ScintillaSendMessage(#G_Text, #SCI_STYLESETSIZE, #STYLE_DEFAULT, size)
  ScintillaSendMessage(#G_Text, #SCI_STYLESETFORE, #STYLE_DEFAULT, RGB(30, 30, 30))
  ScintillaSendMessage(#G_Text, #SCI_STYLESETBACK, #STYLE_DEFAULT, RGB(255, 255, 255))
  ScintillaSendMessage(#G_Text, #SCI_STYLECLEARALL)          ; Vorgaben auf alle Stile

  ; VBScript
  SciStyle(#STY_COMMENT,  RGB(0, 128, 0), #False, #True)
  SciStyle(#STY_STRING,   RGB(163, 21, 21))
  SciStyle(#STY_NUMBER,   RGB(9, 134, 120))
  SciStyle(#STY_KEYWORD,  RGB(0, 0, 220), #True)
  SciStyle(#STY_BUILTIN,  RGB(140, 0, 160))
  SciStyle(#STY_OPERATOR, RGB(90, 90, 90))
  ; XML
  SciStyle(#STY_XML_TAG,     RGB(0, 0, 170), #True)
  SciStyle(#STY_XML_ATTR,    RGB(200, 0, 0))
  SciStyle(#STY_XML_VALUE,   RGB(128, 0, 128))
  SciStyle(#STY_XML_COMMENT, RGB(0, 128, 0), #False, #True)
  SciStyle(#STY_XML_PI,      RGB(128, 128, 128))
  SciStyle(#STY_XML_MARKER,  RGB(0, 130, 130), #False, #True)
  SciStyle(#STY_XML_ENTITY,  RGB(200, 100, 0))

  ; Zeilennummern
  ScintillaSendMessage(#G_Text, #SCI_STYLESETBACK, #STYLE_LINENUMBER, RGB(240, 240, 240))
  ScintillaSendMessage(#G_Text, #SCI_STYLESETFORE, #STYLE_LINENUMBER, RGB(130, 130, 130))
  ScintillaSendMessage(#G_Text, #SCI_SETMARGINTYPEN, 0, #SC_MARGIN_NUMBER)
  ScintillaSendMessage(#G_Text, #SCI_SETMARGINWIDTHN, 1, 0)

  ScintillaSendMessage(#G_Text, #SCI_SETTABWIDTH, 4)
  ScintillaSendMessage(#G_Text, #SCI_SETCARETLINEVISIBLE, #True)
  ScintillaSendMessage(#G_Text, #SCI_SETCARETLINEBACK, RGB(245, 245, 225))
  ScintillaSendMessage(#G_Text, #SCI_SETREADONLY, #True)
EndProcedure

; Text anzeigen und färben
Procedure SciShowText(text$, syntax.i = #SYN_NONE)
  Protected n, *t, *s, lines, digits, wrap

  n = StringByteLength(text$, #PB_UTF8)
  *t = AllocateMemory(n + 1)
  If *t = 0 : ProcedureReturn : EndIf
  PokeS(*t, text$, -1, #PB_UTF8)

  ScintillaSendMessage(#G_Text, #SCI_SETREADONLY, #False)
  ScintillaSendMessage(#G_Text, #SCI_SETTEXT, 0, *t)

  If syntax <> #SYN_NONE And n > 0
    *s = AllocateMemory(n)                  ; 0 = #STY_DEFAULT
    If *s
      Select syntax
        Case #SYN_VBS : StyleVbs(*t, n, *s)
        Case #SYN_XML : StyleXml(*t, n, *s)
      EndSelect
      ScintillaSendMessage(#G_Text, #SCI_STARTSTYLING, 0, $FF)
      ScintillaSendMessage(#G_Text, #SCI_SETSTYLINGEX, n, *s)
      FreeMemory(*s)
    EndIf
  EndIf
  FreeMemory(*t)

  ; Zeilennummern nur bei Script/XML, Breite nach Zeilenanzahl
  If syntax <> #SYN_NONE
    lines  = ScintillaSendMessage(#G_Text, #SCI_GETLINECOUNT)
    digits = Len(Str(lines)) + 1
    ScintillaSendMessage(#G_Text, #SCI_SETMARGINWIDTHN, 0, digits * 9 + 8)
    wrap = #SC_WRAP_NONE
  Else
    ScintillaSendMessage(#G_Text, #SCI_SETMARGINWIDTHN, 0, 0)
    wrap = #SC_WRAP_WORD                     ; Fließtext umbrechen
  EndIf
  ScintillaSendMessage(#G_Text, #SCI_SETWRAPMODE, wrap)

  ScintillaSendMessage(#G_Text, #SCI_EMPTYUNDOBUFFER)
  ScintillaSendMessage(#G_Text, #SCI_GOTOPOS, 0)
  ScintillaSendMessage(#G_Text, #SCI_SETREADONLY, #True)
EndProcedure

; =====================================================================
;  Oberfläche
; =====================================================================

Structure SortRow
  idx.i
  key.s
  num.q
EndStructure

Global gSortCol.i = -1       ; -1 = Originalreihenfolge
Global gSortDesc.i = #False
Global gCntImg.i, gCntSnd.i, gCntFnt.i, gIsB2S.i, gLoaded.i

Procedure.i ItemSize()
  ; Größe des aktuellen gItems()-Elements in Bytes
  If gItems()\type = #T_Info
    ProcedureReturn StringByteLength(LocText(gItems()\text), #PB_UTF8)
  EndIf
  ProcedureReturn gItems()\size
EndProcedure

Procedure ShowPanel(panel.i)
  HideGadget(#G_ImgScroll, Bool(panel <> #PANEL_IMAGE))
  HideGadget(#G_Fit,       Bool(panel <> #PANEL_IMAGE))
  HideGadget(#G_Text,      Bool(panel <> #PANEL_TEXT))
  HideGadget(#G_SoundBox,  Bool(panel <> #PANEL_SOUND))
EndProcedure

Procedure SetStatus(text$)
  StatusBarText(#STATUSBAR_MAIN, 0, text$)
EndProcedure

Procedure ShowSummary()
  Protected s$
  If gLoaded = #False
    If gSoundOK : s$ = T("ready") : Else : s$ = T("ready") + "   " + T("nosound") : EndIf
  ElseIf gIsB2S
    If LCase(GetExtensionPart(gFileName)) = "xml"
      s$ = T("sum_xml", Str(gCntImg))
    Else
      s$ = T("sum_b2s", Str(gCntImg))
    EndIf
    If gCntSnd > 0 : s$ + T("sum_b2s_snd", Str(gCntSnd)) : EndIf
    s$ + "   |   " + GetFilePart(gFileName)
  Else
    If gTableVersion > 0
      s$ = T("sum_version", Str(gTableVersion / 100) + "." + RSet(Str(gTableVersion % 100), 2, "0")) + "   |   "
    EndIf
    s$ + T("sum_vpx", Str(gCntImg), Str(gCntSnd), Str(gCntFnt)) + "   |   " + GetFilePart(gFileName)
  EndIf
  SetStatus(s$)
EndProcedure

Procedure DoLayout()
  Protected w, h, listW, y0, px, pw, py, ph

  w = WindowWidth(#WinMain)
  h = WindowHeight(#WinMain) - StatusBarHeight(#STATUSBAR_MAIN)
  listW = w * 45 / 100
  If listW < 360 : listW = 360 : EndIf
  If listW > 680 : listW = 680 : EndIf
  y0 = 44

  ResizeGadget(#G_Lang, w - 138, 10, 130, 24)
  ResizeGadget(#G_Filter, 8, y0, 130, 24)
  ResizeGadget(#G_Search, 146, y0, listW - 146, 24)
  ResizeGadget(#G_List, 8, y0 + 30, listW - 8, h - y0 - 38)

  px = listW + 8
  pw = w - px - 8
  py = y0 + 30
  ph = h - py - 8
  ResizeGadget(#G_Header, px, y0 + 4, pw - 150, 22)
  ResizeGadget(#G_Fit, px + pw - 140, y0, 140, 24)
  ResizeGadget(#G_ImgScroll, px, py, pw, ph)
  ResizeGadget(#G_Text, px, py, pw, ph)
  ResizeGadget(#G_SoundBox, px, py, pw, ph)
  ResizeGadget(#G_SoundInfo, 10, 10, pw - 20, 110)
  ResizeGadget(#G_Play, 10, 130, 140, 32)
  ResizeGadget(#G_Stop, 160, 130, 140, 32)
EndProcedure

Procedure StopCurrentSound()
  If gSound And IsSound(gSound)
    StopSound(gSound)
    FreeSound(gSound)
  EndIf
  gSound = 0
EndProcedure

Procedure FreeImages()
  If gCurImage And IsImage(gCurImage) : FreeImage(gCurImage) : EndIf
  gCurImage = 0
  SetGadgetState(#G_Image, 0)
  If gShownImage And IsImage(gShownImage) : FreeImage(gShownImage) : EndIf
  gShownImage = 0
EndProcedure

Procedure UpdateImageView()
  Protected w, h, aw, ah, sc.d, nw, nh, tmp

  If gCurImage = 0 Or IsImage(gCurImage) = 0 : ProcedureReturn : EndIf
  w  = ImageWidth(gCurImage)
  h  = ImageHeight(gCurImage)
  aw = GadgetWidth(#G_ImgScroll) - 24
  ah = GadgetHeight(#G_ImgScroll) - 24

  tmp = CopyImage(gCurImage, #PB_Any)
  If tmp = 0 : ProcedureReturn : EndIf

  If GetGadgetState(#G_Fit) And aw > 10 And ah > 10 And (w > aw Or h > ah)
    sc = (1.0 * aw) / w
    If (1.0 * ah) / h < sc : sc = (1.0 * ah) / h : EndIf
    nw = w * sc : If nw < 1 : nw = 1 : EndIf
    nh = h * sc : If nh < 1 : nh = 1 : EndIf
    ResizeImage(tmp, nw, nh, #PB_Image_Smooth)
  EndIf

  SetGadgetState(#G_Image, ImageID(tmp))
  ResizeGadget(#G_Image, 0, 0, ImageWidth(tmp), ImageHeight(tmp))
  SetGadgetAttribute(#G_ImgScroll, #PB_ScrollArea_InnerWidth, ImageWidth(tmp))
  SetGadgetAttribute(#G_ImgScroll, #PB_ScrollArea_InnerHeight, ImageHeight(tmp))

  If gShownImage And IsImage(gShownImage) : FreeImage(gShownImage) : EndIf
  gShownImage = tmp
EndProcedure

Procedure PlayCurrentSound()
  Protected tmp$

  StopCurrentSound()
  If gCurIdx < 0 Or SelectElement(gItems(), gCurIdx) = 0 : ProcedureReturn : EndIf
  If gItems()\type <> #T_Sound Or gItems()\data = 0 : ProcedureReturn : EndIf

  If gSoundOK
    gSound = CatchSound(#PB_Any, gItems()\data, gItems()\size)
  EndIf

  If gSound
    PlaySound(gSound)
    SetStatus(T("playing", gItems()\name))
  Else
    ; Format nicht direkt abspielbar (z.B. MP3) -> mit Standardprogramm öffnen
    tmp$ = GetTemporaryDirectory() + "vpxexplorer_" + SafeName(gItems()\name) + "." + gItems()\ext
    If WriteRawFile(tmp$, gItems()\data, gItems()\size)
      OpenWithSystem(tmp$)
      SetStatus(T("ext_opened", tmp$))
    Else
      SetStatus(T("play_failed"))
    EndIf
  EndIf
EndProcedure

Procedure ShowItem(idx.i, play.i = #True)
  Protected type, name$, info$, ext$, *data, size, size$

  StopCurrentSound()
  FreeImages()
  If idx < 0 Or SelectElement(gItems(), idx) = 0 : ProcedureReturn : EndIf
  gCurIdx = idx

  type  = gItems()\type
  name$ = LocText(gItems()\name)
  info$ = LocText(gItems()\info)
  ext$  = gItems()\ext
  *data = gItems()\data
  size  = gItems()\size
  size$ = FormatSize(ItemSize())

  SetGadgetText(#G_Header, TypeName(type) + ":  " + name$)

  Select type
    Case #T_Image
      If *data
        gCurImage = CatchImageEx(*data, size, ext$)
      EndIf
      If gCurImage
        ShowPanel(#PANEL_IMAGE)
        UpdateImageView()
        SetStatus(name$ + "  -  " + info$ + ", " + size$)
      Else
        ShowPanel(#PANEL_TEXT)
        If ext$ = "webp" And gWebPLib = 0
          SciShowText(T("t_image") + ": " + name$ + #NL$ + info$ + ", " + size$ + #NL$ + #NL$ + T("webp_missing"))
        Else
          SciShowText(T("t_image") + ": " + name$ + #NL$ + info$ + ", " + size$ + #NL$ + #NL$ +
                      T("img_unsupported", UCase(ext$)))
        EndIf
        SetStatus(name$)
      EndIf

    Case #T_Sound
      ShowPanel(#PANEL_SOUND)
      SetGadgetText(#G_SoundInfo, T("t_sound") + ": " + name$ + #NL$ + #NL$ + info$ + #NL$ + size$)
      If play
        PlayCurrentSound()
      Else
        SetStatus(name$)
      EndIf

    Case #T_Script
      ShowPanel(#PANEL_TEXT)
      SciShowText(gItems()\text, gItems()\syntax)   ; Script unverändert, mit Färbung
      SetStatus(name$ + "  -  " + info$ + ", " + size$)

    Case #T_Info
      ShowPanel(#PANEL_TEXT)
      SciShowText(LocText(gItems()\text), gItems()\syntax)
      SetStatus(name$ + "  -  " + size$)

    Case #T_Font
      ShowPanel(#PANEL_TEXT)
      SciShowText(T("t_font") + ": " + name$ + #NL$ + info$ + ", " + size$ + #NL$ + #NL$ + T("font_note"))
      SetStatus(name$)
  EndSelect
EndProcedure

; Spaltenüberschriften inkl. Sortierpfeil (Unicode ▲ / ▼)
Procedure UpdateColumnHeaders()
  Protected c, t$
  For c = 0 To 3
    Select c
      Case 0 : t$ = T("col_type")
      Case 1 : t$ = T("col_name")
      Case 2 : t$ = T("col_info")
      Case 3 : t$ = T("col_size")
    EndSelect
    If c = gSortCol
      If gSortDesc : t$ + " " + Chr($25BC) : Else : t$ + " " + Chr($25B2) : EndIf
    EndIf
    SetGadgetItemText(#G_List, -1, t$, c)
  Next
EndProcedure

Procedure FillList()
  Protected filter, search$, row, name$, opt, selRow = -1
  Protected NewList rows.SortRow()

  filter  = GetGadgetState(#G_Filter)          ; 0 = Alle, sonst Typ + 1
  search$ = LCase(Trim(GetGadgetText(#G_Search)))

  ForEach gItems()
    If filter > 0 And gItems()\type <> filter - 1 : Continue : EndIf
    name$ = LocText(gItems()\name)
    If search$ <> "" And FindString(LCase(name$), search$) = 0 : Continue : EndIf
    AddElement(rows())
    rows()\idx = ListIndex(gItems())
    Select gSortCol
      Case 0 : rows()\key = RSet(Str(gItems()\type), 3, "0") + LCase(name$)
      Case 1 : rows()\key = LCase(name$)
      Case 2 : rows()\key = LCase(LocText(gItems()\info))
      Case 3 : rows()\num = ItemSize()
    EndSelect
  Next

  If gSortCol >= 0
    If gSortDesc : opt = #PB_Sort_Descending : Else : opt = #PB_Sort_Ascending : EndIf
    If gSortCol = 3
      SortStructuredList(rows(), opt, OffsetOf(SortRow\num), TypeOf(SortRow\num))
    Else
      SortStructuredList(rows(), opt, OffsetOf(SortRow\key), TypeOf(SortRow\key))
    EndIf
  EndIf

  ClearGadgetItems(#G_List)
  ForEach rows()
    SelectElement(gItems(), rows()\idx)
    AddGadgetItem(#G_List, -1, TypeName(gItems()\type) + Chr(10) + LocText(gItems()\name) + Chr(10) +
                               LocText(gItems()\info) + Chr(10) + FormatSize(ItemSize()))
    SetGadgetItemData(#G_List, row, rows()\idx)
    If rows()\idx = gCurIdx : selRow = row : EndIf
    row + 1
  Next

  ; Auswahl erhalten
  If selRow >= 0
    SetGadgetState(#G_List, selRow)
  EndIf
EndProcedure

Procedure ClearItems()
  StopCurrentSound()
  FreeImages()
  ForEach gItems()
    If gItems()\data : FreeMemory(gItems()\data) : EndIf
  Next
  ClearList(gItems())
  gCurIdx = -1
  gLoaded = #False
  gCntImg = 0 : gCntSnd = 0 : gCntFnt = 0 : gTableVersion = 0
  ClearGadgetItems(#G_List)
  SetGadgetText(#G_Header, "")
  SciShowText("")
  ShowPanel(#PANEL_TEXT)
EndProcedure

; =====================================================================
;  Laden: VPX-Tisch
; =====================================================================
Procedure LoadVpx(file$)
  Protected *m, sz.i, i

  If file$ = "" : ProcedureReturn : EndIf
  ClearItems()
  SetStatus(T("loading", file$))

  If CfbOpen(file$) = #False
    SetStatus(T("load_error"))
    MessageRequester("VPX-Explorer", T("err_vpx", file$), #PB_MessageRequester_Error)
    ProcedureReturn
  EndIf
  gFileName = file$
  gIsB2S = #False

  ; Version
  *m = CfbReadStream("GameStg/Version", @sz)
  If *m
    If sz >= 4 : gTableVersion = PeekL(*m) : EndIf
    FreeMemory(*m)
  EndIf

  ; Script
  *m = CfbReadStream("GameStg/GameData", @sz)
  If *m
    ParseGameData(*m, sz)
    FreeMemory(*m)
  EndIf

  ; Tabellen-Infos
  ParseTableInfo()

  ; Bilder
  i = 0
  While CfbHasStream("GameStg/Image" + Str(i))
    *m = CfbReadStream("GameStg/Image" + Str(i), @sz)
    If *m
      ParseImage(*m, sz, i)
      FreeMemory(*m)
      gCntImg + 1
    EndIf
    i + 1
  Wend

  ; Sounds
  i = 0
  While CfbHasStream("GameStg/Sound" + Str(i))
    *m = CfbReadStream("GameStg/Sound" + Str(i), @sz)
    If *m
      ParseSound(*m, sz, i)
      FreeMemory(*m)
      gCntSnd + 1
    EndIf
    i + 1
  Wend

  ; Schriften
  i = 0
  While CfbHasStream("GameStg/Font" + Str(i))
    *m = CfbReadStream("GameStg/Font" + Str(i), @sz)
    If *m
      ParseFont(*m, sz, i)
      FreeMemory(*m)
      gCntFnt + 1
    EndIf
    i + 1
  Wend

  CfbClose() ; Rohdaten freigeben, die Inhalte liegen jetzt in gItems()

  gLoaded = #True
  FillList()
  SetWindowTitle(#WinMain, "VPX-Explorer - " + GetFilePart(file$))
  ShowSummary()
EndProcedure

; =====================================================================
;  Laden: Backglass (*.directb2s)
; =====================================================================
Procedure LoadB2S(file$)
  Protected xml, root, child, info$, v$, ver$, outlineIdx, preview$
  Protected out.String

  If file$ = "" : ProcedureReturn : EndIf
  ClearItems()
  SetStatus(T("loading", file$))
  gB2SImages = 0 : gB2SSounds = 0

  xml = LoadXML(#PB_Any, file$)
  If xml = 0 Or XMLStatus(xml) <> #PB_XML_Success
    If xml : FreeXML(xml) : EndIf
    SetStatus(T("load_error"))
    MessageRequester("VPX-Explorer", T("err_b2s", file$), #PB_MessageRequester_Error)
    ProcedureReturn
  EndIf
  gFileName = file$
  gIsB2S = #True
  root = MainXMLNode(xml)

  ; --- Allgemeine Infos (einfache "Value"-Knoten unter der Wurzel) ---
  If root
    ver$ = GetXMLAttribute(root, "Version")
    info$ = "{info_file}: " + GetFilePart(file$) + #NL$
    info$ + "{info_format}: " + GetXMLNodeName(root)
    If ver$ <> "" : info$ + "  Version " + ver$ : EndIf
    info$ + #NL$ + #NL$
    child = ChildXMLNode(root)
    While child
      If XMLNodeType(child) = #PB_XML_Normal And B2SHasElementChild(child) = #False
        v$ = GetXMLAttribute(child, "Value")
        If v$ <> "" And Len(v$) < 300
          info$ + LSet(GetXMLNodeName(child) + ":", 22) + v$ + #NL$
          If GetXMLNodeName(child) = "Name" : preview$ = v$ : EndIf
        EndIf
      EndIf
      child = NextXMLNode(child)
    Wend
  EndIf

  AddElement(gItems())
  gItems()\type = #T_Info
  gItems()\name = "{name_b2sinfo}"
  gItems()\ext  = "txt"
  gItems()\text = info$
  gItems()\info = preview$

  AddElement(gItems())
  gItems()\type = #T_Info
  gItems()\name = "{name_xml}"
  gItems()\syntax = #SYN_XML
  gItems()\ext  = "txt"
  outlineIdx = ListIndex(gItems())

  ; --- Baum durchlaufen: Bilder/Sounds + Übersicht ---
  If root
    B2SWalk(root, "", 0, @out)
  EndIf
  FreeXML(xml)

  If SelectElement(gItems(), outlineIdx)
    gItems()\text = out\s
    gItems()\info = Str(CountString(out\s, #LF$)) + " {lines} {b64sum}"
  EndIf

  gCntImg = gB2SImages
  gCntSnd = gB2SSounds
  gLoaded = #True
  FillList()
  SetWindowTitle(#WinMain, "VPX-Explorer - " + GetFilePart(file$))
  ShowSummary()
EndProcedure

; Lädt je nach Endung einen Tisch oder ein Backglass
Procedure LoadFile(file$)
  If file$ = "" : ProcedureReturn : EndIf
  If LCase(GetExtensionPart(file$)) = "directb2s" Or LCase(GetExtensionPart(file$)) = "xml"
    LoadB2S(file$)
  Else
    LoadVpx(file$)
  EndIf
EndProcedure

; =====================================================================
;  Export
; =====================================================================
Procedure.i WriteItem(file$)
  ; schreibt das aktuelle Element von gItems()
  Protected f
  If gItems()\type = #T_Info
    f = CreateFile(#PB_Any, file$)
    If f = 0 : ProcedureReturn #False : EndIf
    WriteStringFormat(f, #PB_UTF8)
    WriteString(f, LocText(gItems()\text), #PB_UTF8)
    CloseFile(f)
    ProcedureReturn #True
  EndIf
  If gItems()\data = 0 : ProcedureReturn #False : EndIf
  ProcedureReturn WriteRawFile(file$, gItems()\data, gItems()\size)
EndProcedure

Procedure ExportSelected()
  Protected def$, file$
  If gCurIdx < 0 Or SelectElement(gItems(), gCurIdx) = 0
    MessageRequester(T("exp_title"), T("exp_select"))
    ProcedureReturn
  EndIf
  If gItems()\data = 0 And gItems()\type <> #T_Info
    MessageRequester(T("exp_title"), T("exp_nodata"))
    ProcedureReturn
  EndIf
  def$ = GetPathPart(gFileName) + SafeName(LocText(gItems()\name)) + "." + gItems()\ext
  file$ = SaveFileRequester(T("exp_dlg"), def$, T("pat_any") + " (*.*)|*.*", 0)
  If file$ = "" : ProcedureReturn : EndIf
  If GetExtensionPart(file$) = "" : file$ + "." + gItems()\ext : EndIf
  If WriteItem(file$)
    SetStatus(T("exp_done", file$))
  Else
    MessageRequester(T("exp_title"), T("exp_err", file$), #PB_MessageRequester_Error)
  EndIf
EndProcedure

Procedure ExportAll()
  Protected dir$, base$, sub$, file$, stem$, n, count

  If ListSize(gItems()) = 0 : ProcedureReturn : EndIf
  dir$ = PathRequester(T("exp_folder"), GetPathPart(gFileName))
  If dir$ = "" : ProcedureReturn : EndIf

  base$ = dir$ + SafeName(GetFilePart(gFileName, #PB_FileSystem_NoExtension)) + #PS$
  CreateDirectory(base$)

  ForEach gItems()
    If gItems()\data = 0 And gItems()\type <> #T_Info : Continue : EndIf
    Select gItems()\type
      Case #T_Script : sub$ = "Script"
      Case #T_Info   : sub$ = "Info"
      Case #T_Image  : sub$ = "Images"
      Case #T_Sound  : sub$ = "Sounds"
      Case #T_Font   : sub$ = "Fonts"
    EndSelect
    CreateDirectory(base$ + sub$)
    stem$ = base$ + sub$ + #PS$ + SafeName(LocText(gItems()\name))
    file$ = stem$ + "." + gItems()\ext
    n = 1
    While FileSize(file$) >= 0      ; doppelte Namen vermeiden
      file$ = stem$ + "_" + Str(n) + "." + gItems()\ext
      n + 1
    Wend
    If WriteItem(file$) : count + 1 : EndIf
  Next

  SetStatus(T("exp_all_status", Str(count), base$))
  MessageRequester(T("exp_title"), T("exp_all_done", Str(count), base$))
EndProcedure

; =====================================================================
;  Ereignisse
; =====================================================================
Procedure OnListEvent(evType.i)
  Protected row, idx
  row = GetGadgetState(#G_List)
  If row < 0 : ProcedureReturn : EndIf
  idx = GetGadgetItemData(#G_List, row)
  If idx <> gCurIdx
    ShowItem(idx)
  ElseIf evType = #PB_EventType_LeftDoubleClick
    ; Doppelklick auf einen Sound spielt ihn noch einmal
    If SelectElement(gItems(), idx) And gItems()\type = #T_Sound
      PlayCurrentSound()
    EndIf
  EndIf
EndProcedure

Procedure OnColumnClick()
  Protected col = GetGadgetAttribute(#G_List, #PB_ListIcon_ClickedColumn)
  If col < 0 Or col > 3 : ProcedureReturn : EndIf
  If col = gSortCol
    gSortDesc = 1 - gSortDesc          ; gleiche Spalte -> Richtung umkehren
  Else
    gSortCol = col
    gSortDesc = #False
  EndIf
  UpdateColumnHeaders()
  FillList()
EndProcedure

; alle sichtbaren Texte in der aktuellen Sprache setzen
Procedure ApplyLanguage()
  Protected filterState = GetGadgetState(#G_Filter)

  SetGadgetText(#G_Open,      T("btn_open"))
  SetGadgetText(#G_Export,    T("btn_export"))
  SetGadgetText(#G_ExportAll, T("btn_exportall"))
  SetGadgetText(#G_Fit,       T("fit"))
  SetGadgetText(#G_Play,      T("play"))
  SetGadgetText(#G_Stop,      T("stop"))
  GadgetToolTip(#G_Search,    T("search_tip"))
  GadgetToolTip(#G_Lang,      T("lang_tip"))
  GadgetToolTip(#G_List,      T("sort_tip"))

  ClearGadgetItems(#G_Filter)
  AddGadgetItem(#G_Filter, -1, T("f_all"))
  AddGadgetItem(#G_Filter, -1, T("f_script"))
  AddGadgetItem(#G_Filter, -1, T("f_info"))
  AddGadgetItem(#G_Filter, -1, T("f_images"))
  AddGadgetItem(#G_Filter, -1, T("f_sounds"))
  AddGadgetItem(#G_Filter, -1, T("f_fonts"))
  If filterState < 0 : filterState = 0 : EndIf
  SetGadgetState(#G_Filter, filterState)

  UpdateColumnHeaders()
  FillList()

  If gCurIdx >= 0
    ShowItem(gCurIdx, #False)
  Else
    SciShowText(T("welcome"))
  EndIf
  ShowSummary()
EndProcedure

; =====================================================================
;  Hauptprogramm
; =====================================================================
Define event.i, file$

gSoundOK = InitSound()
InitVbsWords()
InitWebP()
SetLanguage(LoadLanguagePref())

If OpenWindow(#WinMain, 0, 0, 1240, 780, "VPX-Explorer",
              #PB_Window_SystemMenu | #PB_Window_MinimizeGadget | #PB_Window_MaximizeGadget |
              #PB_Window_SizeGadget | #PB_Window_ScreenCentered) = 0
  End
EndIf
WindowBounds(#WinMain, 860, 520, #PB_Ignore, #PB_Ignore)


ButtonGadget(#G_Open,      8,   8, 170, 28, "")
ButtonGadget(#G_Export,    186, 8, 170, 28, "")
ButtonGadget(#G_ExportAll, 364, 8, 170, 28, "")

ComboBoxGadget(#G_Lang, 0, 0, 10, 10)
AddGadgetItem(#G_Lang, #UI_LANG_DE, "Deutsch")
AddGadgetItem(#G_Lang, #UI_LANG_EN, "English")
SetGadgetState(#G_Lang, gLang)

ComboBoxGadget(#G_Filter, 0, 0, 10, 10)
StringGadget(#G_Search, 0, 0, 10, 10, "")

ListIconGadget(#G_List, 0, 0, 10, 10, "", 70,
               #PB_ListIcon_FullRowSelect | #PB_ListIcon_GridLines | #PB_ListIcon_AlwaysShowSelection)
AddGadgetColumn(#G_List, 1, "", 210)
AddGadgetColumn(#G_List, 2, "", 200)
AddGadgetColumn(#G_List, 3, "", 80)

TextGadget(#G_Header, 0, 0, 10, 10, "")
CheckBoxGadget(#G_Fit, 0, 0, 10, 10, "")
SetGadgetState(#G_Fit, #PB_Checkbox_Checked)

ScrollAreaGadget(#G_ImgScroll, 0, 0, 10, 10, 10, 10, 20)
  ImageGadget(#G_Image, 0, 0, 10, 10, 0)
CloseGadgetList()

ScintillaGadget(#G_Text, 0, 0, 10, 10, 0)
SciSetup()

ContainerGadget(#G_SoundBox, 0, 0, 10, 10)
  TextGadget(#G_SoundInfo, 0, 0, 10, 10, "")
  ButtonGadget(#G_Play, 0, 0, 10, 10, "")
  ButtonGadget(#G_Stop, 0, 0, 10, 10, "")
CloseGadgetList()

CreateStatusBar(#STATUSBAR_MAIN, WindowID(#WinMain))
AddStatusBarField(#PB_Ignore)

ShowPanel(#PANEL_TEXT)
DoLayout()
ApplyLanguage()
EnableWindowDrop(#WinMain, #PB_Drop_Files, #PB_Drag_Copy)

; Datei aus der Kommandozeile
If CountProgramParameters() > 0
  LoadFile(ProgramParameter(0))
EndIf

Repeat
  event = WaitWindowEvent()
  Select event

    Case #PB_Event_Gadget
      Select EventGadget()
        Case #G_Open
          file$ = OpenFileRequester(T("open_dlg"), GetPathPart(gFileName),
                                    T("pat_all") + " (*.vpx;*.directb2s;*.xml)|*.vpx;*.directb2s;*.xml|" +
                                    T("pat_vpx") + " (*.vpx)|*.vpx|" +
                                    T("pat_b2s") + " (*.directb2s)|*.directb2s|" +
                                    "XML (*.xml)|*.xml|" +
                                    T("pat_any") + " (*.*)|*.*", 0)
          If file$ <> "" : LoadFile(file$) : EndIf
        Case #G_Export
          ExportSelected()
        Case #G_ExportAll
          ExportAll()
        Case #G_Lang
          If EventType() = #PB_EventType_Change And GetGadgetState(#G_Lang) <> gLang And GetGadgetState(#G_Lang) >= 0
            SetLanguage(GetGadgetState(#G_Lang))
            SaveLanguagePref()
            ApplyLanguage()
          EndIf
        Case #G_Filter
          If EventType() = #PB_EventType_Change : FillList() : EndIf
        Case #G_Search
          If EventType() = #PB_EventType_Change : FillList() : EndIf
        Case #G_List
          Select EventType()
            Case #PB_EventType_ColumnClick
              OnColumnClick()
            Case #PB_EventType_Change, #PB_EventType_LeftClick, #PB_EventType_LeftDoubleClick
              OnListEvent(EventType())
          EndSelect
        Case #G_Play
          PlayCurrentSound()
        Case #G_Stop
          StopCurrentSound()
          SetStatus(T("stopped"))
        Case #G_Fit
          UpdateImageView()
      EndSelect

    Case #PB_Event_SizeWindow
      DoLayout()
      UpdateImageView()

    Case #PB_Event_WindowDrop
      LoadFile(StringField(EventDropFiles(), 1, Chr(10)))

  EndSelect
Until event = #PB_Event_CloseWindow

ClearItems()
End
; IDE Options = PureBasic 6.30 (Linux - x64)
; CursorPosition = 2
; Folding = ---------------
; EnableXP
; UseIcon = Visual Pinball X Folder.ico
; Executable = VPX_Explorer_linux.exe