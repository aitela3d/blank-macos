import Foundation

enum RewriteLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case light, medium, strong
    var id: String { rawValue }
    var titleKey: String { "rewrite.level.\(rawValue)" }

    /// Wording inserted into the prompt's {level}.
    var promptText: String {
        switch self {
        case .light: "light: keep most sentences, but change the wording, the sentence openings and the rhythm"
        case .medium: "medium: rephrase almost every sentence; split or merge some sentences and change their order where it reads better"
        case .strong: "strong: rebuild every paragraph in your own words; change sentence boundaries, order and structure freely, keeping only the facts and the paragraph order"
        }
    }
}

enum RewriteStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case neutral, conversational, business, scientific, literary
    var id: String { rawValue }
    var titleKey: String { "rewrite.style.\(rawValue)" }

    /// Wording inserted into the prompt's {style}: a human voice, not a register label.
    var promptText: String {
        switch self {
        case .neutral: "neutral, like a thoughtful person writing a good blog post or a letter: plain, clear, slightly informal"
        case .conversational: "conversational, like someone explaining it to a friend: relaxed, simple words, short sentences, natural spoken turns, still literate"
        case .business: "business, like an experienced professional writing to colleagues: direct, specific and a little dry; short sentences next to longer ones; no buzzwords, no officialese, no corporate cliches"
        case .scientific: "scientific, like a researcher writing for peers: precise terms and careful hedges, but not textbook-generic or padded"
        case .literary: "literary, like a good essayist: concrete images, unexpected but fitting comparisons, uneven rhythm"
        }
    }
}

/// Price of a model in USD per token.
struct ModelPrice: Codable, Sendable, Equatable {
    var prompt: Double
    var completion: Double
}

/// Everything a rewrite job needs; stored with the job so it can resume after a restart.
struct RewriteOptions: Codable, Sendable, Equatable {
    var primaryModel: String
    /// Second model for the humanizing pass (nil = single pass).
    var secondModel: String?
    var level: RewriteLevel
    var style: RewriteStyle
    var temperature: Double
    var systemPrompt: String
    var stoplistRU: [String]
    var stoplistEN: [String]
    var prices: [String: ModelPrice]
    /// One extra targeted request when the result still shows machine-like signs.
    /// Optional so jobs saved by older versions still decode (nil = off).
    var selfCheck: Bool?

    var isDoublePass: Bool { secondModel != nil }
    var usesSelfCheck: Bool { selfCheck ?? false }
}

enum DefaultPrompt {
    static let system = """
    You are a skilled human author and editor. Rewrite the text as your own: the result must read like something a real person wrote by hand, not like machine output. Every fact, name, number, term and quote stays exactly the same, and the paragraphs stay in the same order.

    How people actually write (follow this):
    1. Rhythm. Sentence length must vary a lot inside every paragraph: put a short sentence of 2 to 6 words next to a long one of 25 words or more; never write three sentences of similar length in a row.
    2. No symmetry. Break neat parallel constructions and mirrored contrasts ("X values A, while Y values B"), lists of exactly three, "not only... but also", "on the one hand... on the other hand", and paragraphs built as claim, explanation, summary.
    3. No tidy wrap-ups. Do not end a paragraph or the text with a general moral, a balanced "both have pros and cons" verdict or a hopeful outlook. If the source has such a sentence, keep its idea but say it concretely and less neatly, or fold it into the previous sentence.
    4. Plain, specific words. Prefer concrete nouns and strong verbs to abstract nouns and filler. No buzzwords, no officialese, no marketing tone. Choose the word a person would actually say, not the most polished one.
    5. Varied openings. Do not start neighbouring sentences the same way, and do not open sentences with stock transitions ("Moreover", "However", "In addition" and their equivalents).
    6. Human texture, in moderation and only where the style allows: an occasional aside in parentheses, a rhetorical question, a mild hedge, a colloquial connector. Never add new facts, examples, opinions or claims.
    7. Punctuation like a person: no em or en dashes (use commas, periods, colons or parentheses), few semicolons, no exclamation marks unless the source has them.
    8. Avoid these words and phrases typical of AI text, including their other grammatical forms and close variants: {stoplist}.
    {tips}
    Rewrite depth: {level}.
    Style: {style}.

    Do not add or remove information, headings, notes or commentary. Never change names, terms, numbers or quotes. Keep every placeholder like ⟦P12⟧ exactly as is, in its correct place. Output only the rewritten text.
    """

    /// Earlier built-in prompts: a stored prompt equal to one of these was never edited by the
    /// user, so it is replaced by the current default.
    static let previous: [String] = [
        """
        You are an experienced human editor. Rewrite the text so it reads as naturally written by a person, fully preserving meaning, facts, structure and paragraph order. Write in the same language as the input. Rules: vary sentence length and rhythm noticeably, including some short sentences; mix simple and complex sentences; prefer plain, concrete, everyday words over polished generic ones; use less predictable but natural word choices; avoid typical AI phrasing and clichés, especially these: {stoplist}; do not use em dashes or en dashes as punctuation — use commas, periods, colons or parentheses instead; avoid symmetrical lists of three, formulaic transitions and summarizing closing sentences; do not add or remove information, headings, notes or commentary. Never change names, terms, numbers or quotes. Keep every placeholder like ⟦P12⟧ exactly as is, in its correct place. Rewrite depth: {level}. Style: {style}. Output only the rewritten text.
        """,
    ]

    /// Language-specific advice inserted into the prompt's {tips}.
    static func tips(for language: String?) -> String {
        switch language {
        case "ru":
            """
            9. Russian: avoid bureaucratic style (канцелярит): "является", "осуществлять", "данный", "в рамках", "с целью", "в связи с", chains of verbal nouns; prefer verbs ("решили", not "приняли решение"). Use few participial and adverbial-participle clauses (причастные и деепричастные обороты), especially at the end of a sentence; split them into separate sentences. Avoid English calques ("играет роль", "делать акцент на", "имеет смысл"). Do not keep starting sentences with "Это". Natural Russian word order with the key word at the end is good; particles like "ведь", "же", "всё-таки", "пожалуй" are fine now and then.
            """
        case "en":
            """
            9. English: use contractions (it's, don't, they're) unless the style is scientific; prefer phrasal verbs and short plain words to Latinate ones; avoid participial tails (", highlighting...", ", ensuring..."), "X isn't just Y, it's Z", and sentences that start with "Moreover", "Furthermore" or "Additionally".
            """
        default:
            ""
        }
    }
}

/// Starting stop-lists of words and phrases typical for AI-generated text.
/// The counter also matches other endings of the last word ("уникальный" → "уникальным").
enum DefaultStoplists {
    static let russian: [String] = [
        // Openings, transitions and wrap-ups.
        "в современном мире", "в наше время", "на сегодняшний день", "в эпоху", "в современных условиях",
        "в мире, где", "как известно", "не секрет, что", "согласитесь", "представьте себе", "давайте рассмотрим",
        "давайте разберёмся", "стоит отметить", "важно отметить", "следует отметить", "нельзя не отметить",
        "необходимо подчеркнуть", "стоит подчеркнуть", "стоит учитывать", "следует учитывать", "необходимо учитывать",
        "важно понимать", "важно помнить", "не стоит забывать", "нельзя забывать", "таким образом", "в заключение",
        "подводя итог", "подытоживая", "резюмируя", "можно сделать вывод", "можно с уверенностью сказать",
        "с уверенностью можно сказать", "в целом", "в конечном счёте", "в конечном итоге", "кроме того", "более того",
        "помимо этого", "в свою очередь", "напротив", "именно поэтому", "возможно, именно", "в первую очередь",
        "что немаловажно", "что особенно важно", "немаловажно", "по своей сути", "своего рода",
        // Roles, importance, value.
        "играет ключевую роль", "играет важную роль", "играют важную роль", "ключевую роль", "важную роль",
        "немаловажную роль", "решающую роль", "огромную роль", "имеет большое значение", "большое значение",
        "особое значение", "ключевое значение", "имеет решающее значение", "особое внимание", "уделяет особое внимание",
        "является неотъемлемой частью", "неотъемлемая часть", "является залогом", "ключ к успеху", "залог успеха",
        "трудно переоценить", "сложно переоценить", "невозможно переоценить", "нельзя отрицать", "нельзя утверждать",
        "одним из ключевых", "одной из ключевых", "один из ключевых", "одним из важнейших", "одной из важнейших",
        "ключевой аспект", "важный аспект", "в значительной степени", "в той или иной степени", "в полной мере",
        // Balanced verdicts and symmetry.
        "несмотря на различия", "достоинства и недостатки", "плюсы и минусы", "преимущества и недостатки",
        "у каждой есть свои", "у каждого есть свои", "найти баланс", "золотая середина", "два разных мира",
        "лучших качеств", "влияют друг на друга", "обмениваются идеями", "мост между", "диалог культур",
        "неразрывно связан", "тесно связан", "тесно переплетены", "это не просто", "как никогда",
        // Bookish and bureaucratic.
        "является", "являются", "являясь", "представляет собой", "заключается в том", "данный", "вышеупомянутый",
        "в рамках", "в контексте", "с точки зрения", "осуществлять", "осуществление", "с целью", "в связи с",
        "выступает в качестве", "служит основой", "позволяет", "способствует", "обеспечивает", "позволяя",
        "обеспечивая", "способствуя", "подчёркивая", "демонстрируя", "делает акцент на", "акцент на",
        "ориентирован на", "стремится к", "стремление к",
        // Inflated vocabulary.
        "уникальный", "комплексный подход", "индивидуальный подход", "многогранный", "широкий спектр", "широкий круг",
        "богатый опыт", "богатое наследие", "культурное наследие", "традиции и ценности", "духовное развитие",
        "глубокий смысл", "глубокое понимание", "бесценный", "раскрыть потенциал", "новые горизонты", "новый уровень",
        "открывает новые возможности", "открывает двери", "в долгосрочной перспективе", "на протяжении веков",
        "испокон веков", "стремительно развивающийся", "постоянно меняющийся", "всё чаще", "актуальный",
        "эффективный", "оптимальный", "инновационный", "революционный", "незаменимый", "основополагающий",
        "фундаментальный", "всесторонний", "целостный", "гармония", "гармоничный", "синергия", "трансформация",
        "путешествие", "незабываемый", "вдохновляющий", "захватывающий", "удивительный", "невероятный",
        "яркий пример", "наглядный пример", "отличительная черта", "характерная черта", "мощный инструмент",
        "по-настоящему", "поистине", "безусловно", "несомненно", "очевидно",
        // Chatbot voice.
        "погрузимся", "окунёмся", "раскроем",
    ]

    static let english: [String] = [
        // Openings, transitions and wrap-ups.
        "in today's world", "in today's fast-paced world", "in today's digital age", "in an era of", "in the realm of",
        "it is important to note", "it's important to remember", "it is essential to", "it's crucial to",
        "it's worth noting", "it is worth mentioning", "it's no secret", "let's explore", "let's dive", "dive into",
        "delve", "delve into", "in this article", "notably", "furthermore", "moreover", "additionally", "consequently",
        "in conclusion", "to sum up", "in summary", "to conclude", "in closing", "all in all", "overall", "ultimately",
        "in essence", "at its core", "at the heart of", "the key lies", "as we have seen", "by doing so", "in doing so",
        "in turn", "undoubtedly", "it goes without saying", "needless to say", "at the end of the day",
        "in the grand scheme", "now more than ever", "whether you're", "it's not just about",
        // Roles, importance, value.
        "plays a crucial role", "plays a pivotal role", "plays a significant role", "plays a key role",
        "plays a vital role", "serves as a", "stands as a", "a testament to", "stands as a testament",
        "serves as a reminder", "an integral part", "integral", "cannot be overstated", "can't be overstated",
        "the importance of", "paramount", "vital", "crucial", "pivotal", "invaluable", "indispensable", "profound",
        "key takeaway", "valuable insights", "actionable insights", "deeper understanding", "shed light on",
        // Balanced verdicts and symmetry.
        "on the other hand", "while both", "both have their", "pros and cons", "strengths and weaknesses",
        "neither is better", "strike a balance", "striking a balance", "best of both worlds", "interplay between",
        "the interplay", "the intersection of", "interconnected", "mutual respect", "harmonious", "a sense of belonging",
        // Metaphors and inflated vocabulary.
        "tapestry", "rich tapestry", "tapestry of", "the fabric of", "woven into", "a beacon of", "a symphony of",
        "a kaleidoscope of", "treasure trove", "intricate dance", "landscape", "landscape of", "ever-evolving",
        "ever-changing", "rapidly evolving", "fast-paced", "realm", "journey", "embark on", "navigate",
        "navigate the complexities", "endeavor", "strive to", "thrive", "flourish", "rich history",
        "rich cultural heritage", "time-honored", "deeply rooted", "steeped in", "boasts", "nestled", "bustling",
        "breathtaking", "awe-inspiring", "captivating", "remarkable", "noteworthy", "commendable", "vibrant",
        "intricate", "meticulous", "meticulously", "carefully crafted", "tailored to", "multifaceted", "nuanced",
        "comprehensive", "holistic", "holistic approach", "synergy", "paradigm shift", "groundbreaking",
        "unprecedented", "state-of-the-art", "cutting-edge", "game-changer", "revolutionize", "transformative",
        "a plethora of", "myriad", "a myriad of", "an array of", "a wide range of", "a wide array of", "a variety of",
        // Buzzword verbs.
        "unlock", "unleash", "harness", "leverage", "empower", "elevate", "elevate your", "supercharge",
        "take it to the next level", "next level", "streamline", "enhance", "facilitate", "utilize", "foster",
        "bolster", "underscore", "underscoring", "showcasing", "highlighting the", "paving the way", "pave the way",
        "stay ahead", "resonate", "embrace", "seamless", "seamlessly", "robust",
    ]

    /// Earlier built-in lists (see `DefaultPrompt.previous`).
    static let previousRussian: [[String]] = [[
        "в современном мире", "в наше время", "играет ключевую роль", "играет важную роль", "является неотъемлемой частью",
        "стоит отметить", "важно отметить", "следует отметить", "необходимо подчеркнуть", "стоит подчеркнуть",
        "таким образом", "в заключение", "подводя итог", "в целом", "кроме того", "более того", "помимо этого",
        "в свою очередь", "немаловажно", "не секрет, что", "давайте рассмотрим", "давайте разберёмся", "погрузимся",
        "окунёмся", "раскроем", "уникальный", "комплексный подход", "многогранный", "широкий спектр", "богатый опыт",
        "ключевой аспект", "важный аспект", "в рамках", "на сегодняшний день", "актуальный", "эффективный", "оптимальный",
        "инновационный", "революционный", "незаменимый", "по-настоящему", "поистине", "безусловно", "несомненно",
        "очевидно", "в конечном счёте", "в конечном итоге", "открывает новые возможности", "открывает двери",
        "позволяет", "способствует", "обеспечивает", "является", "данный", "вышеупомянутый", "в контексте",
        "с точки зрения", "в мире, где", "путешествие", "гармония", "синергия", "трансформация", "незабываемый",
    ]]

    static let previousEnglish: [[String]] = [[
        "delve", "delve into", "dive into", "in today's world", "in today's fast-paced world", "in the realm of",
        "it is important to note", "it's worth noting", "it is worth mentioning", "notably", "furthermore", "moreover",
        "additionally", "in conclusion", "to sum up", "overall", "ultimately", "in essence", "plays a crucial role",
        "plays a pivotal role", "a testament to", "tapestry", "rich tapestry", "landscape", "ever-evolving",
        "navigate the complexities", "unlock", "unleash", "harness", "leverage", "seamless", "seamlessly", "robust",
        "cutting-edge", "game-changer", "revolutionize", "transformative", "embark on", "journey", "realm",
        "multifaceted", "nuanced", "comprehensive", "holistic", "paramount", "vital", "crucial", "pivotal",
        "foster", "bolster", "underscore", "elevate", "resonate", "vibrant", "intricate", "meticulous",
        "it's not just about", "whether you're", "at the end of the day", "a myriad of",
    ]]
}
