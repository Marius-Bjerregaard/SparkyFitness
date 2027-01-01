/// The server words approval cards in English. Its fixed words and short dates
/// are turned into Danish here. Names of food and medicine are left as they are.
enum DanishSummary {
    private static let months = [
        "Jan": "jan.", "Feb": "feb.", "Mar": "marts", "Apr": "april", "May": "maj",
        "Jun": "juni", "Jul": "juli", "Aug": "aug.", "Sep": "sept.", "Oct": "okt.",
        "Nov": "nov.", "Dec": "dec.",
    ]

    /// Whole cards.
    private static let sentences = [
        "Replace your current run program": "Erstat dit nuværende løbeprogram",
        "Start the next block and replace your run program":
            "Start næste blok, og erstat dit løbeprogram",
        "Skip the next block of your season plan": "Spring næste blok i din sæsonplan over",
        "The blocks of your season plan still to come": "De næste blokke i din sæsonplan",
    ]

    /// How a card can begin.
    private static let beginnings = [
        ("Rewrite all diary entries of this food", "Ret alle linjer i dagbogen med denne mad"),
        ("Rewrite all diary entries of ", "Ret alle linjer i dagbogen med "),
        ("Clear notes on ", "Ryd noterne på "),
        ("Remove the end date of your run program", "Fjern slutdatoen på dit løbeprogram"),
        ("Remove the end date of ", "Fjern slutdatoen på "),
        ("Season plan to your race on ", "Sæsonplan frem til dit løb "),
        ("Progress photo", "Billede af dig"),
        ("Favorite: ", "Favorit: "),
        ("Lifting days: ", "Styrkedage: "),
        ("Change Fast ", "Ret fasten "),
        ("Change ", "Ret "),
        ("Delete ", "Slet "),
        ("Fast ", "Fasten "),
    ]

    /// What can stand right before an old value and an arrow.
    private static let labels = [
        "Calories": "Kalorier", "Protein": "Protein", "Carbs": "Kulhydrat", "Fat": "Fedt",
        "Water": "Vand", "Saturated fat": "Mættet fedt",
        "Polyunsaturated fat": "Flerumættet fedt",
        "Monounsaturated fat": "Enkeltumættet fedt", "Trans fat": "Transfedt",
        "Cholesterol": "Kolesterol", "Sodium": "Natrium", "Potassium": "Kalium",
        "Fiber": "Fibre", "Sugars": "Sukker", "Vitamin A": "A-vitamin",
        "Vitamin C": "C-vitamin", "Calcium": "Calcium", "Iron": "Jern",
        "Caffeine": "Koffein", "Alcohol": "Alkohol", "Added sugars": "Tilsat sukker",
        "Target weight": "Målvægt", "Weight": "Vægt", "Height": "Højde",
        "Body fat": "Fedtprocent", "Neck": "Hals", "Waist": "Talje", "Hips": "Hofter",
        "Steps": "Skridt", "Muscle mass": "Muskelmasse", "Bone mass": "Knoglemasse",
        "Body water": "Kropsvand", "BMR": "Hvileforbrænding", "Sleep": "Søvn",
        "name": "navn", "quantity": "mængde", "unit": "enhed", "meal type": "måltid",
        "entry date": "dato", "entry time": "tidspunkt", "volume": "mængde",
        "duration minutes": "minutter", "calories burned": "kalorier forbrændt",
        "distance": "distance", "dose amount": "dosis", "calories": "kalorier",
        "protein": "protein", "carbs": "kulhydrat", "fat": "fedt",
        "serving size": "portion", "serving unit": "portionens enhed",
        "start": "start", "end": "slut", "status": "status", "type": "type",
    ]

    /// Words that only the server puts beside an arrow or at the end.
    private static let values = [
        ("not set →", "ikke sat →"), ("→ not set", "→ ikke sat"),
        ("→ no end", "→ ingen slutning"), ("→ now", "→ nu"),
        ("a saved reading →", "en gemt måling →"),
        (", replacing later scheduled goals", ", i stedet for senere planlagte mål"),
        (", merged into ", ", og saml det i "),
    ]

    private static let meals = [
        "breakfast": "morgenmad", "lunch": "frokost", "dinner": "aftensmad",
        "snacks": "snacks",
    ]

    static func translate(_ english: String) -> String {
        if let sentence = sentences[english] { return sentence }
        var text = english
        if let (from, to) = beginnings.first(where: { text.hasPrefix($0.0) }) {
            text = to + text.dropFirst(from.count)
        }
        // "Protein 150 g → 120 g", "meal type lunch → dinner", "Target weight → 80 kg"
        text.replace(/(^|, |: )([A-Za-z][A-Za-z ]*?)(?= (?:not set|a saved|saved session|[\d.]|→))/) {
            match in
            "\(match.1)\(labels[String(match.2)] ?? String(match.2))"
        }
        text.replace(/\bmeal type (\w+) → (\w+)/) { match in
            let meal = { (word: Substring) in meals[word.lowercased()] ?? String(word) }
            return "måltid \(meal(match.1)) → \(meal(match.2))"
        }
        text.replace(/, (breakfast|lunch|dinner|snacks)(?=, |: |$)/.ignoresCase()) { match in
            ", \(meals[match.1.lowercased()] ?? "")"
        }
        text.replace(/\bsaved session of ([\d.]+) h → this log/) { match in
            "gemt nat på \(match.1) t → den nye"
        }
        for (from, to) in values { text.replace(from, with: to) }
        text.replace(
            /(, from )?\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) (\d{1,2})\b/
        ) { match in
            "\(match.1 == nil ? "" : ", fra ")\(match.3). \(months[String(match.2)] ?? "")"
        }
        return text
    }
}
