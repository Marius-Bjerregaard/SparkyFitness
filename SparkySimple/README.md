# Sparky

En lille iPhone-app til en SparkyFitness-server. Du skriver, siger eller fotograferer, hvad du har spist, og Sparky skriver det ind. Øverst står dagens kalorier, protein og vand.

- Sparky spørger, før noget ændres eller slettes.
- Du kan bede Sparky om altid at være venlig. Det gælder så også i de andre Sparky-apps.
- Appen henter ikke data fra Apple Health. Behold den officielle app til det.

## Det skal du bruge

- En iPhone med iOS 26 eller nyere
- En Mac med Xcode 26 eller nyere
- En SparkyFitness-server, hvor der er sat en AI op

## Læg den på din iPhone

1. Åbn `SparkySimple.xcodeproj` i Xcode.
2. Vælg **SparkySimple** øverst til venstre, og åbn **Signing & Capabilities**.
3. Vælg dit eget navn under **Team**. Siger Xcode, at navnet er optaget, så ret **Bundle Identifier** til noget, kun du bruger.
4. Slut telefonen til, vælg den øverst, og tryk på afspilknappen.

Første gang skal du sige god for appen på telefonen under **Indstillinger → Generelt → VPN og enhedsadministration**. Med en gratis Apple-konto skal appen lægges på igen hver 7. dag.

## For udviklere

- `App/` er skærmene, og `SparkyKit/` er alt det andet: login, samtalen og dagens tal.
- `testserver/start.sh` starter en rigtig server med en attrap i stedet for en AI. Den kræver PostgreSQL og Node.
- `cd SparkyKit && swift test` kører testene. Sæt `SPARKY_TEST_URL=http://127.0.0.1:3910` for også at prøve mod testserveren.
- `.github/workflows/sparky-simple.yml` bygger appen, bruger den i en simulator og gemmer billeder af den.
