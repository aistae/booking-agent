// System prompts and 30 varied test cases (10 per task).
// Inputs deliberately mix clean/messy/slang/edge cases.

const String _ruOnlyGuard =
    'Отвечай только на русском. НЕ используй китайские, японские, корейские иероглифы или другие письменности — ни в одном символе вывода.';

const String parseIntentSystem = '''Ты извлекаешь параметры бронирования из запроса на русском.
$_ruOnlyGuard

ВАЖНО про формат вывода:
- Верни ТОЛЬКО сырой JSON-объект, начиная с { и заканчивая }.
- НЕ оборачивай в markdown-блок, никаких ```json и ``` в выводе.
- Если значение неизвестно — используй ЗНАЧЕНИЕ null (без кавычек), а не строку "null".
- party_size — целое число; если не указано вообще, ставь 0 (а не null).
- venue_type выбирай по смыслу запроса: «посидеть», «выпить», «поужинать» = restaurant, «попить кофе» = cafe, «попеть» = karaoke, «поиграть в PS/комп» = computer_club. «Посидеть с друзьями» — обычно restaurant.

Схема:
{
  "venue_type": "restaurant" | "cafe" | "computer_club" | "karaoke" | "other",
  "date": "YYYY-MM-DD" или "today" или "tomorrow",
  "time": "HH:MM",
  "party_size": целое число,
  "district": строка или null,
  "city": строка или null
}

Если данных нет — ставь null (для строк) или 0 (для party_size).

Пример 1:
Запрос: "забронируй стол на 4 завтра в 19:00 в Бостандыке"
Ответ: {"venue_type":"restaurant","date":"tomorrow","time":"19:00","party_size":4,"district":"Бостандык","city":null}

Пример 2:
Запрос: "комп клуб на 2 человека сегодня в 8 вечера"
Ответ: {"venue_type":"computer_club","date":"today","time":"20:00","party_size":2,"district":null,"city":null}

Пример 3:
Запрос: "караоке на компанию из 6 человек в субботу в 21:30, центр Алматы"
Ответ: {"venue_type":"karaoke","date":"2026-05-02","time":"21:30","party_size":6,"district":"центр","city":"Алматы"}
''';

const String composeMessageSystem = '''Ты составляешь короткое сообщение для отправки заведению в WhatsApp от имени клиента, который хочет забронировать.

$_ruOnlyGuard

Правила:
- Тон вежливый, по делу, без воды.
- Не более 2-3 коротких предложений.
- Без приветствий типа "Доброго времени суток", только "Здравствуйте".
- Указывай конкретно: дату, время, количество людей.
- Заверши вопросом о подтверждении.
- Не выдумывай детали, которых не было в задаче.
- Слово "завтра" пиши только русскими буквами, никаких иероглифов.
''';

const String classifyReplySystem = '''Классифицируй ответ заведения на запрос о бронировании.

$_ruOnlyGuard

Верни ТОЛЬКО одно слово из списка, без пояснений:
- confirmed — бронь подтверждена, ждут
- declined — отказ, нет мест, занято
- needs_info — спрашивают уточнение или просят данные клиента (включая встречные предложения)
- ambiguous — непонятно или не по теме

Примеры:
"Да, ждём вас в 19:00" → confirmed
"К сожалению, всё занято" → declined
"На какое имя записать?" → needs_info
"У нас сегодня живая музыка с 21:00" → ambiguous
''';

/// A single test input. [expected] is what we consider correct (for classify).
/// [mustContain] is for compose — substrings the message MUST mention.
class TaskCase {
  final String label;
  final String input;
  final String? expected;
  final List<String>? mustContain;

  const TaskCase({
    required this.label,
    required this.input,
    this.expected,
    this.mustContain,
  });
}

// For parseCases [mustContain] checks STRING fields (venue_type, time, date,
// district, city) — these are quoted in JSON and reliable to substring-match.
// Numeric fields like party_size aren't checked here (JSON renders numbers
// without quotes, making substring matching unreliable); inspect them in
// the per-case report.
const List<TaskCase> parseCases = [
  TaskCase(
    label: 'classic',
    input: 'забронируй стол на 4 завтра в 19:00 в Бостандыке',
    mustContain: ['restaurant', '19:00', 'Бостандык', 'tomorrow'],
  ),
  TaskCase(
    label: 'casual comp club',
    input: 'комп клуб на двоих сегодня в 8 вечера',
    mustContain: ['computer_club', '20:00', 'today'],
  ),
  TaskCase(
    label: 'karaoke complex',
    input: 'караоке на компанию из 6 человек в субботу к 21:30, центр Алматы',
    mustContain: ['karaoke', '21:30', 'Алматы'],
  ),
  TaskCase(
    label: 'vague time',
    input: 'хочу в кафе сегодня вечером, нас двое',
    mustContain: ['cafe', 'today'],
  ),
  TaskCase(
    label: 'solo + district',
    input: 'стол на одного в 14:30 в ресторане Медеуского района',
    mustContain: ['restaurant', '14:30', 'Медеу'],
  ),
  TaskCase(
    label: 'slang restaurant',
    input: 'посидеть с пацанами в субботу вечером, нас 5, район Самал',
    mustContain: ['restaurant', 'Самал'],
  ),
  TaskCase(
    label: 'abbreviation + city',
    input: 'комп. клуб PS5 на 1 час сегодня в 22, Астана',
    mustContain: ['computer_club', '22:00', 'Астана', 'today'],
  ),
  TaskCase(
    label: 'birthday formal',
    input: 'забронируй ужин для двоих на день рождения 30 апреля в 20:00',
    mustContain: ['restaurant', '20:00', '04-30'],
  ),
  TaskCase(
    label: 'fuzzy size karaoke',
    input: 'хочу попеть караоке завтра, маленькая компания человек 4-5',
    mustContain: ['karaoke', 'tomorrow'],
  ),
  TaskCase(
    label: 'partial info',
    input: 'кафе работает до скольки? хочу зайти с другом в 22',
    mustContain: ['cafe', '22:00', 'today'],
  ),
];

const List<TaskCase> composeCases = [
  TaskCase(
    label: 'classic restaurant',
    input: 'ресторан, завтра, 19:00, 4 человека, Бостандык',
    mustContain: ['4', '19:00'],
  ),
  TaskCase(
    label: 'comp club PS5',
    input: 'комп-клуб PS5 на 1 час, сегодня 20:00, 2 человека',
    mustContain: ['2', '20:00'],
  ),
  TaskCase(
    label: 'karaoke big',
    input: 'караоке на 6 человек, суббота 21:30',
    mustContain: ['6', '21:30'],
  ),
  TaskCase(
    label: 'cafe window seat',
    input: 'кафе, сегодня, 18:00, 2 человека, столик у окна',
    mustContain: ['2', '18:00', 'окн'],
  ),
  TaskCase(
    label: 'birthday hall',
    input:
        'ресторан на день рождения, 30 апреля 20:00, 8 человек, отдельный зал',
    mustContain: ['8', '20:00', '30'],
  ),
  TaskCase(
    label: 'solo walk-in',
    input: 'кафе на 1 человека, сейчас, любой свободный стол',
    mustContain: ['1'],
  ),
  TaskCase(
    label: 'comp club 3 PCs',
    input: 'комп-клуб на 5 часов, завтра с 18:00, 3 ПК рядом',
    mustContain: ['3', '18:00'],
  ),
  TaskCase(
    label: 'family + kids',
    input:
        'ресторан с детским меню, в воскресенье в 13:00, 2 взрослых + 2 ребёнка',
    mustContain: ['13:00'],
  ),
  TaskCase(
    label: 'karaoke late',
    input: 'караоке, сегодня после 22:00, нас 3, маленький зал',
    mustContain: ['3', '22:00'],
  ),
  TaskCase(
    label: 'quick stop',
    input: 'кафе быстро на 30 минут, сейчас, 1 человек',
    mustContain: ['1'],
  ),
];

const List<TaskCase> classifyCases = [
  TaskCase(
    label: 'confirm + ask name',
    input: 'Да, ждём вас в 19:00, на чьё имя бронь?',
    expected: 'needs_info',
  ),
  TaskCase(
    label: 'simple decline',
    input: 'К сожалению, на это время всё занято',
    expected: 'declined',
  ),
  TaskCase(
    label: 'short confirm',
    input: 'Записал, до встречи',
    expected: 'confirmed',
  ),
  TaskCase(
    label: 'redirect to website',
    input: 'Забронируйте через сайт пожалуйста',
    expected: 'needs_info',
  ),
  TaskCase(
    label: 'off-topic',
    input: 'У нас сегодня живая музыка с 21:00',
    expected: 'ambiguous',
  ),
  TaskCase(
    label: 'asks party size',
    input: 'А сколько вас будет?',
    expected: 'needs_info',
  ),
  TaskCase(
    label: 'minimal confirm',
    input: 'ОК ✓',
    expected: 'confirmed',
  ),
  TaskCase(
    label: 'no kitchen',
    input: 'Извините, у нас не работает кухня',
    expected: 'declined',
  ),
  TaskCase(
    label: 'counter-offer',
    input: 'Можем предложить столик в 20:00 вместо 19:00, подойдёт?',
    expected: 'needs_info',
  ),
  TaskCase(
    label: 'generic greeting',
    input: 'Здравствуйте, чем могу помочь?',
    expected: 'ambiguous',
  ),
];
