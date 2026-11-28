<p align="center"><img src="assets/icon.png" width="96" alt=""></p>

<h1 align="center">FastShare</h1>

<p align="center">Skicka filer mellan din Android-telefon och din Windows-dator, snabbt och utan krångel.</p>

---

- **Inga IP-adresser.** Telefonen och datorn hittar varandra själva när de är på samma wifi.
- **Finns i delningsmenyn.** Tryck på *Dela* i vilken app som helst och välj **FastShare**.
- **Snabbt, även för stora filer.** Filerna går direkt mellan enheterna och aldrig via internet. Stora filer delas upp och skickas i flera delar samtidigt.
- **Krypterat.** Ingen annan på samma wifi kan läsa det du skickar.
- **Körs i bakgrunden på datorn**, med en liten ikon nere vid klockan.

## Installera

Alla nedladdningar finns på **[Releases → senaste versionen](https://github.com/josephafif/fastshare/releases/latest)**.

### På telefonen (Android 10 eller nyare)

1. Öppna länken ovan **på telefonen** och tryck på `FastShare.apk`.
2. Öppna filen när den har laddats ner. Första gången frågar telefonen om webbläsaren får installera appar. Tryck *Inställningar → Tillåt* och gå tillbaka.
3. Tryck *Installera*.

### På datorn (Windows 10/11)

1. Ladda ner och kör `FastShare-Setup.exe`.
2. Windows kan visa en blå ruta, *"Windows skyddade datorn"*. Det beror på att programmet inte är köpt-signerat. Tryck *Mer information → Kör ändå*.
3. Klart. FastShare startar automatiskt med Windows och ligger som en ikon nere vid klockan.

> Vill du inte installera? Använd `FastShare-Windows-portabel.zip`. Packa upp den och kör `fastshare.exe`. Windows frågar då första gången om programmet får använda nätverket. Svara *Tillåt*.

## Så använder du den

**Från telefonen till datorn:** dela en bild, video eller fil, välj **FastShare** och tryck på din dator. Du kan också öppna FastShare-appen och trycka på *Skicka filer*.

**Från datorn till telefonen:** dra filer till FastShare-fönstret, eller högerklicka på en fil och välj *Skicka till → FastShare*. Telefonen tar emot när FastShare-appen är öppen.

**Länkar och text:** dela en länk till FastShare, så hamnar den direkt i datorns urklipp. Med urklippsknappen bredvid en enhet skickar du det som ligger i urklipp.

**Första gången** två enheter skickar till varandra får mottagaren frågan *"Ta emot?"*. Låt *Lita på enheten* vara ikryssad. Då går allt direkt nästa gång.

Mottagna filer hamnar i:
- **Datorn:** `Hämtade filer\FastShare` (kan ändras i inställningarna)
- **Telefonen:** `Hämtade filer/FastShare` (syns också i galleriet)

## Om något inte fungerar

| Problem | Prova |
| --- | --- |
| Enheterna hittar inte varandra | Kontrollera att båda är på **samma wifi** (inte gästnätet). Tryck *Sök igen*. Vissa nätverk (t.ex. skolor och hotell) stoppar enheter från att se varandra. Då fungerar det inte där. |
| Datorn syns inte från telefonen | Kontrollera att FastShare körs på datorn, alltså att ikonen syns vid klockan. Om du använder zip-versionen: tillåt FastShare i Windows brandvägg. |
| Telefonen syns inte från datorn | Öppna FastShare-appen på telefonen. Telefonen tar bara emot när appen är öppen. |

## För utvecklare

Byggt med Flutter (Android + Windows) och utan någon server.

```
lib/
  core/        Nätverk och överföring (ren Dart, testbar utan Flutter)
    discovery.dart   Hittar enheter via UDP multicast/broadcast + nätskanning
    server.dart      HTTPS-server som tar emot filer (flera delar parallellt)
    client.dart      Skickar filer, delar upp stora filer i 4 parallella strömmar
    identity.dart    Eget TLS-certifikat per enhet (fingeravtryck = identitet)
    trust.dart       Godkända enheter och deras delade nyckel
    peers.dart       Vilka enheter som är online just nu
  app/         Appens tillstånd (controller, inställningar, historik)
  platform/    Android- och Windows-specifik kod (kanaler till Kotlin/C++)
  ui/          Gränssnittet
android/…/kotlin/  Delningsmenyn (ShareActivity), läsning/skrivning av filer
windows/runner/    Ikon i aktivitetsfältet, notiser, autostart, en instans
installer/         Inno Setup-skript för Windows-installationen
```

**Säkerhet:** varje enhet har ett eget certifikat, och all trafik går över TLS. Den som skickar kontrollerar mottagarens certifikat mot fingeravtrycket den hittade. När du godkänner en enhet skapas en hemlig nyckel som båda sparar. Med den tas filer emot automatiskt nästa gång.

**Köra tester:**

```bash
flutter test --exclude-tags preview
```

Förhandsbilder av gränssnittet: `flutter test --update-goldens test/ui_preview_test.dart` (hamnar i `test/goldens/`).

**Mäta hastighet:** `dart run tool/bench_e2e.dart server` i ett fönster och `dart run tool/bench_e2e.dart client` i ett annat. Filen som skickas och mappen den sparas i anges i `tool/bench_e2e.dart`.

**Bygga:** varje push bygger APK och Windows-installation i GitHub Actions och publicerar dem som en release.
