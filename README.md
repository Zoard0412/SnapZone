# SnapZone

Windows-szerű ablakigazítás macOS-re. Háttérben fut (nincs Dock- és menüsor ikon), bejelentkezéskor indul.
A beállításokhoz nyisd meg újra az Alkalmazások mappából – ekkor megjelenik a beállítóablak.

| Húzd az ablakot a címsoránál fogva… | Eredmény |
|---|---|
| a képernyő tetejére | teljes képernyő (menüsor és Dock nélkül) |
| a bal / jobb szélére | bal / jobb fél |
| egy sarkába | az adott negyed |
| a notch alá (M-es MacBookokon) | elrendezésválasztó: a kívánt zónára engedd el |
| **jobb klikk a zöld gombon** | a választó (teljes képernyővel); alatta az „‹App› menüje” sor (csak eszközsoros ablakoknál) megnyitja az app saját menüjét (⌥ + jobb klikk: rögtön az app menüje) |

- Elengedés előtt félátlátszó előnézet mutatja, hova kerül az ablak.
- Igazított ablakot elhúzva visszakapja az eredeti méretét.
- A felület magyar vagy angol; alapból a rendszer nyelvét követi, a beállítóablakban átállítható.
- Ha a túloldalon már van a szélhez igazított, de szélesebb/keskenyebb ablak, az új ablak a maradék helyet tölti ki.

## Fogyasztás

- A bal egérgomb lenyomás / húzás / felengedés eseményeit hallgatózó módban figyeli (nem késlelteti az egeret),
  egérmozgást csak addig, amíg a zöld gombos választó nyitva van.
- Jobb klikknél gyors előszűrés dönti el, hogy ablaksarok közelében van-e; a többit érintetlenül továbbengedi.
- Húzás elején egyszer kérdezi le az ablakot az Accessibility API-n, utána a WindowServertől olvassa a helyét
  (~0,1 ms); üresjáratban nincs időzítő, nincs polling.
- Mérve: ~20 MB memória, 0% CPU, 0 ébresztés/s üresjáratban.

## Telepítés a kiadásból

macOS 14 vagy újabb, Apple Silicon. Töltsd le a `SnapZone-<verzió>.zip` fájlt a Releases oldalról, csomagold ki,
és húzd a `SnapZone.app`-ot az Alkalmazások mappába. Az app nincs notarizálva az Apple-nél, ezért letöltés után az
első megnyitást a macOS letiltja: **Rendszerbeállítások › Adatvédelem és biztonság › Megnyitás mindenképp**.

## Első indítás

1. **Rendszerbeállítások › Adatvédelem és biztonság › Kisegítő hozzáférés** → SnapZone bekapcsolása.
2. A macOS 15+ saját „szélre húzás” csempézése ütközik vele – az app első indításkor felajánlja a kikapcsolását
   (vagy: Rendszerbeállítások › Asztal és Dock › Ablakok).
3. Felhúzott ablakra a macOS megnyitja a Mission Controlt – ezt is felajánlja kikapcsolni
   (`com.apple.dock enterMissionControlByTopWindowDrag`, a Dock újraindul).

## Hibakeresés

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "com.zoard.SnapZone"' --style compact
```

## Build és telepítés

```bash
scripts/install.sh
```

(XcodeGen + Xcode kell hozzá. Az app a valódi fejlesztői aláírással készül, így a Kisegítő hozzáférés engedély
újrabuildelés után is megmarad.)

Más fejlesztői fiókkal a `project.yml`-ben a `DEVELOPMENT_TEAM` értékét írd át a sajátodra.

## Licenc

[MIT](LICENSE)
