"""What the window, the notifications and the icon's menu say in Norwegian (bokmål) and Thai. English is the key.
{} is a value, such as a file name; its place can differ from one language to the next."""
import ctypes
import os

import lan

LANGUAGES = ("nb", "th")
WORDS = {
    # The window
    "Opening…": ("Åpner …", "กำลังเปิด…"),
    "Phone": ("Telefon", "มือถือ"),
    "This PC": ("Denne PC-en", "คอมเครื่องนี้"),
    "From your phone": ("Fra telefonen", "จากมือถือ"),
    "Search by name": ("Søk etter navn", "ค้นหาชื่อไฟล์"),
    "Select": ("Velg", "เลือก"),
    "All": ("Alle", "ทั้งหมด"),
    "Photos": ("Bilder", "รูป"),
    "Videos": ("Videoer", "วิดีโอ"),
    "Documents": ("Dokumenter", "เอกสาร"),
    "Other": ("Annet", "อื่นๆ"),
    "When": ("Når", "ช่วงเวลา"),
    "Any time": ("Når som helst", "ทุกเวลา"),
    "Today": ("I dag", "วันนี้"),
    "Last 7 days": ("Siste 7 dager", "7 วันล่าสุด"),
    "Last 30 days": ("Siste 30 dager", "30 วันล่าสุด"),
    "Order": ("Rekkefølge", "เรียงตาม"),
    "Newest first": ("Nyeste først", "ใหม่สุดก่อน"),
    "Oldest first": ("Eldste først", "เก่าสุดก่อน"),
    "Name A–Z": ("Navn A–Å", "ชื่อ"),
    "Largest first": ("Største først", "ใหญ่สุดก่อน"),
    "Select all": ("Velg alle", "เลือกทั้งหมด"),
    "Select none": ("Velg ingen", "ไม่เลือกเลย"),
    "Copy": ("Kopier", "คัดลอก"),
    "Delete": ("Slett", "ลบ"),
    "Done": ("Ferdig", "เสร็จ"),
    "Send to your phone": ("Send til telefonen", "ส่งไปมือถือ"),
    "Send to": ("Send til", "ส่งไปที่"),
    "Choose files": ("Velg filer", "เลือกไฟล์"),
    "Write or paste text": ("Skriv eller lim inn tekst", "พิมพ์หรือวางข้อความ"),
    "Or drop files and folders anywhere in this window, or paste a picture or files with Ctrl+V. Then download them in Dropferry on the phone.":
        ("Du kan også slippe filer og mapper hvor som helst i vinduet, eller lime inn et bilde eller filer med Ctrl+V. Last dem så ned i Dropferry på telefonen.",
         "หรือลากไฟล์และโฟลเดอร์มาวางตรงไหนก็ได้ในหน้าต่างนี้ หรือวางรูปหรือไฟล์ด้วย Ctrl+V แล้วไปกดโหลดใน Dropferry บนมือถือ"),
    "Connected devices": ("Tilkoblede enheter", "เครื่องที่เชื่อมไว้"),
    "Connect a phone or iPad": ("Koble til en telefon eller iPad", "เชื่อมมือถือหรือ iPad"),
    "Open the folder": ("Åpne mappen", "เปิดโฟลเดอร์"),
    "Settings": ("Innstillinger", "ตั้งค่า"),
    "Quit Dropferry": ("Avslutt Dropferry", "ปิด Dropferry"),
    "Open": ("Åpne", "เปิด"),
    "Show in folder": ("Vis i mappen", "ดูในโฟลเดอร์"),
    "Close": ("Lukk", "ปิด"),
    "Cancel": ("Avbryt", "ยกเลิก"),
    "Drop to send to your phone": ("Slipp for å sende til telefonen", "วางตรงนี้เพื่อส่งไปมือถือ"),
    "Your devices": ("Enhetene dine", "เครื่องของคุณ"),
    "All devices": ("Alle enheter", "ทุกเครื่อง"),
    "1 file": ("1 fil", "1 ไฟล์"),
    "{} files": ("{} filer", "{} ไฟล์"),
    "File": ("Fil", "ไฟล์"),
    "{} copied. Paste with Ctrl+V.": ("{} kopiert. Lim inn med Ctrl+V.", "คัดลอก {} แล้ว วางด้วย Ctrl+V"),
    "In the Recycle Bin: {}": ("I papirkurven: {}", "อยู่ในถังขยะแล้ว: {}"),
    "Copied. Paste it with Ctrl+V.": ("Kopiert. Lim inn med Ctrl+V.", "คัดลอกแล้ว วางด้วย Ctrl+V"),
    "No files match.": ("Ingen filer passer.", "ไม่มีไฟล์ที่ตรงกัน"),
    "Nothing yet. Send a photo from Dropferry on your phone and it shows up here.":
        ("Ingenting ennå. Send et bilde fra Dropferry på telefonen, så dukker det opp her.", "ยังไม่มีอะไร ส่งรูปจาก Dropferry บนมือถือ แล้วจะขึ้นตรงนี้"),
    "Connect your phone first. Then everything you send shows up here.":
        ("Koble til telefonen først. Da dukker alt du sender opp her.", "เชื่อมมือถือก่อน แล้วทุกอย่างที่ส่งจะขึ้นตรงนี้"),
    "for {}": ("til {}", "ให้ {}"),
    "Stop offering {}": ("Ikke send {} likevel", "เลิกส่ง {}"),
    "Ready": ("Klar", "พร้อม"),
    "Connect a phone to start": ("Koble til en telefon for å starte", "เชื่อมมือถือเพื่อเริ่ม"),
    "Copying {}": ("Kopierer {}", "กำลังคัดลอก {}"),
    "Receiving {}": ("Mottar {}", "กำลังรับ {}"),
    "{} just arrived": ("{} kom nettopp", "{} เพิ่งมาถึง"),
    "Connected {}": ("Tilkoblet {}", "เชื่อมเมื่อ {}"),
    "Disconnect {}": ("Koble fra {}", "เลิกเชื่อม {}"),
    "Disconnect {}?": ("Koble fra {}?", "เลิกเชื่อม {} ไหม"),
    "Disconnect": ("Koble fra", "เลิกเชื่อม"),
    "It can no longer send files here. To use it again, scan a new code.":
        ("Den kan ikke lenger sende filer hit. Skann en ny kode for å bruke den igjen.", "เครื่องนั้นจะส่งไฟล์มาที่นี่ไม่ได้อีก ถ้าจะใช้ใหม่ให้สแกนโค้ดใหม่"),
    "{} is connected.": ("{} er tilkoblet.", "เชื่อม {} แล้ว"),
    "Close this window and open Dropferry again": ("Lukk vinduet og åpne Dropferry på nytt", "ปิดหน้าต่างนี้แล้วเปิด Dropferry ใหม่"),
    "Not a type that is safe to open from here, so look at it in the folder":
        ("Filtypen er ikke trygg å åpne herfra, så se på den i mappen", "ไฟล์ชนิดนี้เปิดจากตรงนี้ไม่ปลอดภัย ให้ไปดูในโฟลเดอร์"),
    "Quit Dropferry?": ("Avslutte Dropferry?", "ปิด Dropferry ไหม"),
    "Your phone cannot reach this PC until you open Dropferry again.":
        ("Telefonen når ikke denne PC-en før du åpner Dropferry igjen.", "มือถือจะหาคอมเครื่องนี้ไม่เจอจนกว่าจะเปิด Dropferry อีกครั้ง"),
    "Quit": ("Avslutt", "ปิดโปรแกรม"),
    "{} was not sent. {}": ("{} ble ikke sendt. {}", "{} ส่งไม่สำเร็จ {}"),
    "Some files could not be read.": ("Noen filer kunne ikke leses.", "บางไฟล์อ่านไม่ได้"),
    "Send text to your phone": ("Send tekst til telefonen", "ส่งข้อความไปมือถือ"),
    "Text": ("Tekst", "ข้อความ"),
    "Picture": ("Bilde", "รูป"),
    "It arrives as a small text file.": ("Den kommer frem som en liten tekstfil.", "จะไปถึงเป็นไฟล์ข้อความเล็กๆ"),
    "Send": ("Send", "ส่ง"),
    # Connecting
    "Use the same network as this PC. Open Dropferry on the phone and scan this code.":
        ("Bruk samme nettverk som denne PC-en. Åpne Dropferry på telefonen og skann koden.", "ใช้เน็ตวงเดียวกับคอมเครื่องนี้ เปิด Dropferry บนมือถือแล้วสแกนโค้ดนี้"),
    "QR code": ("QR-kode", "คิวอาร์โค้ด"),
    "No camera at hand?": ("Ikke noe kamera?", "ไม่มีกล้องใช่ไหม"),
    "Choose": ("Velg", "เลือก"),
    "under “Nearby” on the phone, or type": ("under «Nearby» på telefonen, eller skriv", "ใต้ “Nearby” บนมือถือ หรือพิมพ์"),
    "Type": ("Skriv", "พิมพ์"),
    "there.": ("der.", "ตรงนั้น"),
    "Make a new code": ("Lag en ny kode", "สร้างโค้ดใหม่"),
    "Connect": ("Koble til", "เชื่อม"),
    "Your phone shows this number:": ("Telefonen viser dette tallet:", "มือถือขึ้นเลขนี้:"),
    "Only say yes if the number is the same. It will be able to put files on this PC and set the clipboard.":
        ("Svar bare ja hvis tallet er det samme. Enheten kan da legge filer på denne PC-en og endre utklippstavlen.",
         "กดใช่เฉพาะตอนที่เลขตรงกัน เครื่องนั้นจะส่งไฟล์มาที่คอมนี้และเปลี่ยนคลิปบอร์ดได้"),
    "Yes, same number": ("Ja, samme tall", "ใช่ เลขตรงกัน"),
    "No": ("Nei", "ไม่"),
    "Address on your network: {}": ("Adresse på nettverket ditt: {}", "ที่อยู่ในวงเน็ต: {}"),
    "This code works once, for another {} seconds.": ("Koden virker én gang, i {} sekunder til.", "โค้ดนี้ใช้ได้ครั้งเดียว อีก {} วินาที"),
    "This code is no longer valid.": ("Koden er ikke gyldig lenger.", "โค้ดนี้หมดอายุแล้ว"),
    "The code could not be made. {}": ("Koden kunne ikke lages. {}", "สร้างโค้ดไม่ได้ {}"),
    "That device is no longer waiting": ("Enheten venter ikke lenger", "เครื่องนั้นไม่ได้รออยู่แล้ว"),
    "Connect a phone first.": ("Koble til en telefon først.", "เชื่อมมือถือก่อน"),
    # Settings
    "Look": ("Utseende", "หน้าตา"),
    "Colours": ("Farger", "สี"),
    "Same as Windows": ("Som i Windows", "ตาม Windows"),
    "Light": ("Lys", "สว่าง"),
    "Dark": ("Mørk", "มืด"),
    "Language": ("Språk", "ภาษา"),
    "Moving waves and ferry": ("Bølger og ferge som beveger seg", "คลื่นและเรือขยับ"),
    "Receiving": ("Mottak", "การรับไฟล์"),
    "Folder for new files": ("Mappe for nye filer", "โฟลเดอร์เก็บไฟล์ใหม่"),
    "Change": ("Endre", "เปลี่ยน"),
    "Notify me when files arrive": ("Varsle når filer kommer", "แจ้งเตือนเมื่อไฟล์มาถึง"),
    "Text that lands on the clipboard is always announced.": ("Du får alltid varsel når tekst legges på utklippstavlen.", "ข้อความที่เข้าคลิปบอร์ดจะแจ้งเตือนเสมอ"),
    "Name of this PC": ("Navn på denne PC-en", "ชื่อคอมเครื่องนี้"),
    "Shown when you connect a phone. Phones that are already connected keep the old name.":
        ("Vises når du kobler til en telefon. Telefoner som alt er tilkoblet, beholder det gamle navnet.", "ขึ้นตอนเชื่อมมือถือ เครื่องที่เชื่อมไว้แล้วจะเห็นชื่อเดิม"),
    "Safety": ("Sikkerhet", "ความปลอดภัย"),
    "Always on: every transfer is encrypted, only devices you connected get in, and no history is kept.":
        ("Alltid på: Alle overføringer er kryptert, bare enheter du har koblet til slipper inn, og ingen historikk lagres.",
         "เปิดไว้เสมอ: ทุกการส่งเข้ารหัส เข้าได้เฉพาะเครื่องที่คุณเชื่อมไว้ และไม่เก็บประวัติ"),
    "Phones may put text on the clipboard": ("Telefoner kan legge tekst på utklippstavlen", "ให้มือถือส่งข้อความเข้าคลิปบอร์ดได้"),
    "Disconnect all devices": ("Koble fra alle enheter", "เลิกเชื่อมทุกเครื่อง"),
    "If a phone is lost, for example. Nothing gets in until you connect again.":
        ("For eksempel hvis en telefon er mistet. Ingenting slipper inn før du kobler til igjen.", "เช่น ตอนมือถือหาย จะไม่มีเครื่องไหนเข้าได้จนกว่าจะเชื่อมใหม่"),
    "Disconnect all": ("Koble fra alle", "เลิกเชื่อมทั้งหมด"),
    "Disconnect all devices?": ("Koble fra alle enheter?", "เลิกเชื่อมทุกเครื่องไหม"),
    "None of them can send files here any more, and files that wait for them are removed. Your own files stay.":
        ("Ingen av dem kan sende filer hit lenger, og filer som venter på dem, fjernes. Dine egne filer blir værende.", "ทุกเครื่องจะส่งไฟล์มาที่นี่ไม่ได้อีก และไฟล์ที่รอส่งจะถูกลบ ไฟล์ของคุณเองยังอยู่"),
    "All devices are disconnected.": ("Alle enheter er koblet fra.", "เลิกเชื่อมทุกเครื่องแล้ว"),
    "Text from your phone was refused. You can allow it in Settings": ("Tekst fra telefonen ble avvist. Du kan tillate det i innstillingene", "ไม่รับข้อความจากมือถือ เปิดให้รับได้ในหน้าตั้งค่า"),
    "Only Windows Settings can change this.": ("Dette kan bare endres i Windows-innstillingene.", "เปลี่ยนได้ในการตั้งค่า Windows เท่านั้น"),
    "Sending": ("Sending", "การส่งไฟล์"),
    "Delete files the phone never fetched after": ("Slett filer telefonen aldri hentet, etter", "ลบไฟล์ที่มือถือไม่มารับหลังผ่านไป"),
    "Only the copy that waits for the phone is deleted, never your own file.":
        ("Bare kopien som venter på telefonen slettes, aldri din egen fil.", "ลบเฉพาะสำเนาที่รอส่ง ไม่แตะไฟล์ต้นฉบับ"),
    "1 day": ("1 dag", "1 วัน"),
    "7 days": ("7 dager", "7 วัน"),
    "30 days": ("30 dager", "30 วัน"),
    "Start with Windows": ("Start sammen med Windows", "เปิดพร้อม Windows"),
    "Off means that nothing can arrive until you open Dropferry.": ("Av betyr at ingenting kan komme frem før du åpner Dropferry.", "ถ้าปิดไว้ จะรับไฟล์ไม่ได้จนกว่าจะเปิด Dropferry เอง"),
    "Open Windows Settings": ("Åpne Windows-innstillinger", "เปิดการตั้งค่า Windows"),
    "About": ("Om", "เกี่ยวกับ"),
    "Version {}": ("Versjon {}", "เวอร์ชัน {}"),
    "Help": ("Hjelp", "ช่วยเหลือ"),
    "Privacy": ("Personvern", "ความเป็นส่วนตัว"),
    "New files go to {}. Earlier ones stay where they are.": ("Nye filer havner i {}. Tidligere filer blir der de er.", "ไฟล์ใหม่จะไปที่ {} ไฟล์เก่าอยู่ที่เดิม"),
    "Wait until the files are sent.": ("Vent til filene er sendt.", "รอให้ส่งไฟล์เสร็จก่อน"),
    # Notifications, the icon next to the clock and other messages from Windows
    "Open Dropferry": ("Åpne Dropferry", "เปิด Dropferry"),
    "{} arrived": ("{} har kommet", "{} มาถึงแล้ว"),
    "{} files arrived": ("{} filer har kommet", "มาถึงแล้ว {} ไฟล์"),
    "Text from your phone is on the clipboard": ("Tekst fra telefonen ligger på utklippstavlen", "ข้อความจากมือถืออยู่ในคลิปบอร์ดแล้ว"),
    "{} ready. Get it in Dropferry on your phone": ("{} er klar. Hent i Dropferry på telefonen", "{} พร้อมแล้ว ไปกดรับใน Dropferry บนมือถือ"),
    "Not sent. {}": ("Ikke sendt. {}", "ยังไม่ได้ส่ง {}"),
    "That is more than {} files. Make a zip file of them first.": ("Det er mer enn {} filer. Lag en zip-fil av dem først.", "เกิน {} ไฟล์ ให้รวมเป็นไฟล์ zip ก่อน"),
    "There are no files in there.": ("Det er ingen filer der.", "ในนั้นไม่มีไฟล์"),
    "Where should files from your phone go? Dropferry makes its own folder there.":
        ("Hvor skal filer fra telefonen havne? Dropferry lager sin egen mappe der.", "จะเก็บไฟล์จากมือถือไว้ที่ไหน Dropferry จะสร้างโฟลเดอร์ของตัวเองในนั้น"),
    "The window for choosing a folder is already open.": ("Vinduet for å velge mappe er allerede åpent.", "หน้าต่างเลือกโฟลเดอร์เปิดอยู่แล้ว"),
    "Windows and programs keep their own files there. Choose another folder.":
        ("Windows og programmer har sine egne filer der. Velg en annen mappe.", "ที่นั่นเป็นที่เก็บไฟล์ของ Windows และโปรแกรม เลือกโฟลเดอร์อื่น"),
    "The disk is almost full": ("Disken er nesten full", "พื้นที่ในดิสก์ใกล้เต็มแล้ว"),
    "The file was not deleted. Close it in other programs, then try again.":
        ("Filen ble ikke slettet. Lukk den i andre programmer og prøv igjen.", "ลบไฟล์ไม่ได้ ปิดไฟล์นี้ในโปรแกรมอื่นก่อนแล้วลองใหม่"),
    "This file is no longer in the folder": ("Filen er ikke lenger i mappen", "ไฟล์นี้ไม่อยู่ในโฟลเดอร์แล้ว"),
    "Some of these files are no longer in the folder. Nothing was changed.":
        ("Noen av filene er ikke lenger i mappen. Ingenting ble endret.", "บางไฟล์ไม่อยู่ในโฟลเดอร์แล้ว ยังไม่ได้เปลี่ยนอะไร"),
    "Dropferry needs Microsoft Edge for its window.": ("Dropferry trenger Microsoft Edge for å vise vinduet.", "Dropferry ต้องใช้ Microsoft Edge เพื่อเปิดหน้าต่าง"),
    "Dropferry could not start. {}": ("Dropferry kunne ikke starte. {}", "เปิด Dropferry ไม่ได้ {}"),
}


def language():
    """en, nb or th: what the user chose, or the language of Windows."""
    chosen = lan.settings()["language"]
    if chosen != "system":
        return chosen
    if os.name != "nt":
        return "en"
    return {0x14: "nb", 0x1E: "th"}.get(ctypes.windll.kernel32.GetUserDefaultUILanguage() & 0x3FF, "en")


def table(code):
    """English to `code`, for the window."""
    return {english: other[LANGUAGES.index(code)] for english, other in WORDS.items()} if code in LANGUAGES else {}


def say(text, *values):
    return table(language()).get(text, text).format(*values)
