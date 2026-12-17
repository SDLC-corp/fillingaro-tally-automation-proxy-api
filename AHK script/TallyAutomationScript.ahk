#Requires AutoHotkey v2.0
#SingleInstance Force

; No MsgBox anywhere: nobody clicks OK on the RDP machine, and the API
; waits for this script to exit. Results go to stdout as one JSON line
; that automation-bridge parses (parseAhkResult reads the last line).
JsonStr(s) {
    s := StrReplace(s, "\", "\\")
    s := StrReplace(s, '"', '\"')
    s := StrReplace(s, "`r", "\r")
    s := StrReplace(s, "`n", "\n")
    s := StrReplace(s, "`t", "\t")
    return '"' . s . '"'
}

; Writes {"status","message","companies":[...]} to stdout and exits.
; Exit code 1 makes the bridge report the message as an error.
Report(status, message, names := [], code := 0) {
    list := ""
    for n in names
        list .= (A_Index > 1 ? "," : "") . JsonStr(n)
    FileAppend('{"status":' . JsonStr(status) . ',"message":' . JsonStr(message)
        . ',"companies":[' . list . ']}`n', "*", "UTF-8-RAW")
    ExitApp(code)
}

; Args passed by automation-bridge:
;   A_Args[1] = defaultCompanies, A_Args[2] = secondsPerCompany,
;   A_Args[3] = tallyPath, A_Args[4] = dataPath, A_Args[5..] = companies
if (A_Args.Length < 5) {
    Report("error", "Expected args: defaultCompanies secondsPerCompany tallyPath dataPath company1 [company2 ...]", , 1)
}
defaultCompanies := Number(A_Args[1])
secondsPerCompany := Number(A_Args[2])
tallyPath := A_Args[3]
dataPath := A_Args[4]
companies := []
Loop A_Args.Length - 4
    companies.Push(A_Args[A_Index + 4])

downsPerPick := 0      ; extra Down presses before each Enter
                       ;   0 = current row is already a company
                       ;   1 = step down one row first

; Set to true ONLY for an unlicensed/Educational (EDU) install that
; shows the "Continue In Educational Mode" License screen on launch.
; For a paid license (SILVER / GOLD) leave this false - there is no
; such screen, and pressing "t" would misfire into TallyCapital.
educationalMode := false
; ------------------------------------------------------------

; Match Tally windows by the FULL exe path sent from the frontend, not
; just "tally.exe": this machine has more than one Tally install (ours
; on port 8000 and the client's), and both run as tally.exe.
tallyWin := "ahk_exe " . tallyPath

; Find our Tally's CURRENT window and bring it to the front. Tally swaps
; windows while starting (splash -> main), so a saved handle goes stale;
; always look it up again by path.
FocusTally(timeoutSec) {
    global tallyWin, tallyPath
    hwnd := WinWait(tallyWin, , timeoutSec)
    if !hwnd {
        Report("error", "Tally window did not appear within " . timeoutSec . " seconds: " . tallyPath, , 1)
    }
    try {
        WinActivate("ahk_id " . hwnd)
        WinWaitActive("ahk_id " . hwnd, , 5)
    } catch {
        ; Window closed between WinWait and WinActivate: try the new one.
        Sleep(1000)
        return FocusTally(timeoutSec)
    }
    return hwnd
}

; Type text into Tally one key at a time. Tally drops spaces when text
; arrives in one burst (SendText / Send), turning "Companies Parked" into
; "CompaniesParked", so each space is a real {Space} key press and every
; character gets a short pause.
TypeInTally(text) {
    for ch in StrSplit(text) {
        if (ch = " ")
            Send("{Space}")
        else
            Send("{Raw}" . ch)
        Sleep(40)
    }
}

; 0. Use Tally if a window is open in THIS session, otherwise launch it.
;    ProcessExist sees tally.exe in every RDP session (other users,
;    disconnected or orphan sessions), so it can't decide this.
;    WinExist only sees windows on this session's desktop.
if WinExist(tallyWin) {
    ; Tally is already open here: no License screen to dismiss.
    justLaunched := false
} else {
    if !FileExist(tallyPath) {
        Report("error", "Tally is not open and tallyPath was not found: " . tallyPath, , 1)
    }
    ; Start in Tally's own folder so it finds tally.ini and its files.
    SplitPath(tallyPath, , &tallyDir)
    Run(tallyPath, tallyDir)
    justLaunched := true
}

FocusTally(60)
Sleep(600)

; 0b. Dismiss the License screen (Continue In Educational Mode) only
;     when we just launched an unlicensed/EDU install.
if (justLaunched && educationalMode) {
    Send("t")
    Sleep(1500)
}

; 0c. Wait for the default companies to finish loading before F3.
waitMs := Round(defaultCompanies * secondsPerCompany * 1000)
if (waitMs > 0) {
    ToolTip("Waiting " . (waitMs // 1000) . "s for " . defaultCompanies
        . " default companies to load...")
    Sleep(waitMs)
    ToolTip()
}

; 1. Load each company. TallyPrime loads one company per
;    Select Company cycle and returns to the Gateway, so we repeat
;    the whole F3 -> Specify Path -> dataPath -> pick sequence
;    for each name.
; F3 behaves differently depending on whether a company is loaded:
;   - no company loaded (fresh launch): F3 opens Select Company directly
;   - a company loaded (Tally was already open, or after we load one):
;     F3 opens the Company list, so "Select Company" + Enter is needed
companyLoaded := !justLaunched
picked := 0
for name in companies {
    ; Re-focus our Tally so keys never land in the client's Tally.
    FocusTally(30)
    Send("{F3}")
    Sleep(1500)
    if companyLoaded {
        TypeInTally("Select Company")
        Sleep(500)
        Send("{Enter}")
        Sleep(1500)
    }

    ; Pick "Specify Path" from that list to open the
    ; "Specify Company/Folder Path" box. A bare Enter here would load
    ; the highlighted company instead.
    TypeInTally("Specify Path")
    Sleep(600)
    Send("{Enter}")
    Sleep(1500)
    ; The box keeps the last value typed (cursor at its start), so clear
    ; it first: Delete removes text after the cursor, Backspace before it.
    Send("{Delete 300}")
    Send("{Backspace 300}")
    Sleep(300)
    TypeInTally(dataPath)
    Sleep(500)
    Send("{Enter}")
    Sleep(2000)            ; wait for the list to reload from dataPath

    ; Filter the List of Companies to this name and load it. Typing
    ; the name narrows the list; Enter loads the highlighted company.
    TypeInTally(name)
    Sleep(600)
    Loop downsPerPick {
        Send("{Down}")
        Sleep(250)
    }
    Send("{Enter}")        ; load the highlighted company
    picked++
    companyLoaded := true  ; next F3 opens the Company list
    Sleep(1500)            ; wait for the Gateway to settle
}

; Done. The company is loaded at the Gateway of Tally. No extra
; keystrokes here, or Tally walks into the Create/Group screens.
; The API then checks Tally itself for which of these actually loaded.
Report("success", "Sent load keystrokes for " . picked . " company(ies)", companies)
