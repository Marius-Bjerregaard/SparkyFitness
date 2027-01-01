# Sparky

En lille iPhone-app til en SparkyFitness-server. Du skriver, siger eller fotograferer, hvad du har spist, og Sparky skriver det ind. Øverst står dagens kalorier, protein og vand.

- Er noget blevet forkert, så skriv det, for eksempel "slet min frokost" eller "det var kun 2 dl". Sparky spørger, før noget ændres eller slettes.
- Du kan bede Sparky om altid at være venlig. Det gælder så også på hjemmesiden og i den officielle app.
- Under tandhjulet kan du lade Sparky skrive til dig, for eksempel om morgenen.
- Under tandhjulet kan du også lade fasten starte af sig selv efter aftensmad. Den begynder forfra, hvis du spiser mere. Glemte du at skrive maden ind, så skriv hvornår, for eksempel "jeg spiste aftensmad kl. 18".
- Du kan lukke appen, så snart du har sendt en besked. Svaret står klar, når du kommer tilbage, og du får som regel en notifikation.
- Under tandhjulet kan du lade appen hente skridt, forbrænding, puls, søvn, vægt og træning fra Apple Health og sende det til din server. Det sker, når du åbner appen. Den kan bruges sammen med den officielle app.
- Tryk på grafen øverst for at se alle dine tal, dag for dag og over tid.

## Det skal du bruge

- En iPhone med iOS 26 eller nyere
- En Mac med Xcode 26 eller nyere
- En SparkyFitness-server, hvor der er sat en AI op

## Læg den på din iPhone

1. Hent koden: tryk på den grønne knap **Code** øverst på GitHub-siden, vælg **Download ZIP**, og pak filen ud.
2. Åbn `SparkySimple/SparkySimple.xcodeproj` i Xcode.
3. Vælg **SparkySimple** øverst til venstre, og åbn **Signing & Capabilities**.
4. Vælg dit eget navn under **Team**. Siger Xcode, at navnet er optaget, så ret **Bundle Identifier** til noget, kun du bruger.
5. Slut telefonen til, vælg den øverst, og tryk på afspilknappen.

Første gang skal du sige god for appen på telefonen under **Indstillinger → Generelt → VPN og enhedsadministration**. Med en gratis Apple-konto skal appen lægges på igen hver 7. dag.

Når appen spørger efter din server, skal den have den adresse, du åbner SparkyFitness på i browseren. En adresse som `192.168.1.20:3004` virker kun hjemme. Uden for huset skal du bruge den adresse, du ellers bruger der.

## Bag Cloudflare Access

Er din server beskyttet af Cloudflare Access, beder appen om en nøgle første gang. Den laver du én gang i Cloudflare:

1. Gå til **Zero Trust → Access controls → Service credentials → Service Tokens**, og vælg **Create Service Token**. Kopiér **Client ID** og **Client Secret** med det samme, for Cloudflare viser kun den sidste én gang.
2. Åbn din SparkyFitness-app under **Access controls → Applications**, og tilføj en politik med handlingen **Service Auth**. Vælg **Service Token** under **Include**, og vælg nøglen. Behold den politik, du selv logger ind med.
3. Skriv de to koder i appen.

Logger du ind med Pocket ID eller en anden udbyder, åbner appen en browser. Den kan bede dig logge ind hos Cloudflare først og derefter hos udbyderen. Nøglen bliver på telefonen og sendes kun til din egen server.

## For udviklere

- `App/` er skærmene, og `SparkyKit/` er alt det andet: login, samtalen og dagens tal.
- `testserver/start.sh` starter en rigtig server med en attrap i stedet for en AI. Den kræver PostgreSQL og Node.
- `cd SparkyKit && swift test` kører testene. Sæt `SPARKY_TEST_URL=http://127.0.0.1:3910` for også at prøve mod testserveren.
- `.github/workflows/sparky-simple.yml` bygger appen, bruger den i en simulator og gemmer billeder af den.
