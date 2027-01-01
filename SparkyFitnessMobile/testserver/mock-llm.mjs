// A stand-in for an AI service: an OpenAI-compatible endpoint with fixed
// answers, so the app can be tried against a real SparkyFitness server without
// a key, a bill or answers that change from run to run.
import { createServer } from 'node:http';
import { appendFileSync } from 'node:fs';

const port = Number(process.env.MOCK_LLM_PORT ?? 4010);
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const today = () => new Date().toLocaleDateString('sv-SE');

const textOf = (content) =>
  typeof content === 'string'
    ? content
    : (content ?? []).map((part) => part.text ?? '').join(' ');

const slow = {
  text: Array.from({ length: 80 }, (_, i) => `ord${i + 1}`).join(' '),
  delay: 250,
};

const estimate = {
  meal_summary: 'Tærte med skinke',
  overall_confidence: 'medium',
  confidence_reason: '',
  items: [
    {
      name: 'Tærte med skinke',
      canonical_name: 'quiche',
      portion_description: '1 stykke',
      estimated_grams: 200,
      preparation: 'bagt',
      calories_kcal: 520,
      protein_g: 21,
      carbs_g: 34,
      fat_g: 33,
      fiber_g: 2,
      sugar_g: 4,
      saturated_fat_g: 15,
      polyunsaturated_fat_g: 3,
      monounsaturated_fat_g: 11,
      trans_fat_g: 0,
      cholesterol_mg: 190,
      sodium_mg: 780,
      potassium_mg: 280,
      calcium_mg: 210,
      iron_mg: 2,
      vitamin_a_mcg: 180,
      vitamin_c_mg: 1,
      item_confidence: 'medium',
      assumptions: [],
    },
  ],
};

function answer(messages) {
  // The server first asks which topics a message is about, to pick its tools.
  if (textOf(messages[0]?.content).includes('Available domains:'))
    return { text: 'food, goals, vision' };
  // The server asks for the nutrition of a described meal on its own.
  if (messages.some((m) => textOf(m.content).includes('User description:')))
    return { text: JSON.stringify(estimate) };
  const last = messages.at(-1);
  const lastUser = messages.findLastIndex((m) => m.role === 'user');
  const user = messages[lastUser];
  const asked = textOf(user?.content).toLowerCase();
  const afterTool = last?.role === 'tool';
  const hasImage =
    Array.isArray(user?.content) &&
    user.content.some((part) => part.type === 'image_url');

  if (hasImage) {
    return {
      text: 'Det ligner havregrød med blåbær, omkring 350 kcal. Skal jeg skrive det ind som morgenmad?',
    };
  }
  // Logs something and then breaks off.
  if (asked.includes('vand') && asked.includes('knæk') && afterTool)
    return { status: 401 };
  // Logs something and then takes its time to say so.
  if (asked.includes('vand') && asked.includes('langsomt') && afterTool)
    return slow;
  if (asked.includes('vand')) {
    return afterTool
      ? { text: 'Så er der skrevet 500 ml vand ind. Godt husket!' }
      : {
          tool: 'sparky_manage_food',
          args: { action: 'log_water', amount_ml: 500, entry_date: today() },
        };
  }
  if (asked.includes('kylling')) {
    return afterTool
      ? {
          text: 'Kylling med ris er skrevet ind til frokost: **520 kcal** og **42 g protein**.\n\nDet er et godt måltid at bygge dagen på.',
        }
      : {
          tool: 'sparky_manage_food',
          args: {
            action: 'create_food',
            food_name: 'Kylling med ris',
            calories: 520,
            protein: 42,
            carbs: 58,
            fat: 11,
            serving_size: 1,
            serving_unit: 'portion',
            quantity: 1,
            unit: 'portion',
            meal_type: 'lunch',
            entry_date: today(),
            estimate_confidence: 'medium',
          },
        };
  }
  if (asked.includes('lasagne')) {
    const time = asked.match(/kl\. (\d\d):(\d\d)/);
    return afterTool
      ? { text: 'Lasagnen er skrevet ind til aftensmad. Velbekomme!' }
      : {
          tool: 'sparky_manage_food',
          args: {
            action: 'create_food',
            food_name: 'Lasagne',
            calories: 650,
            protein: 35,
            carbs: 60,
            fat: 28,
            serving_size: 1,
            serving_unit: 'portion',
            quantity: 1,
            unit: 'portion',
            meal_type: 'dinner',
            entry_date: today(),
            ...(time && { entry_time: `${time[1]}:${time[2]}` }),
            estimate_confidence: 'medium',
          },
        };
  }
  if (asked.includes('tærte')) {
    const time = asked.match(/kl\. (\d\d):(\d\d)/);
    return afterTool
      ? { text: 'Her er et bud på tærten.' }
      : {
          tool: 'sparky_estimate_meal_description',
          args: {
            description: 'Et stykke tærte med skinke',
            meal_type: 'lunch',
            entry_date: today(),
            ...(time && { entry_time: `${time[1]}:${time[2]}` }),
          },
        };
  }
  if (asked.includes('proteinmål')) {
    if (afterTool) {
      const denied = /denied|did not run|not run|cancelled/i.test(
        textOf(last.content)
      );
      return {
        text: denied
          ? 'Helt i orden. Jeg har ikke ændret noget.'
          : 'Dit proteinmål er nu 120 g om dagen.',
      };
    }
    return {
      tool: 'sparky_manage_goals',
      args: { action: 'set_goals', start_date: today(), protein: 120 },
    };
  }
  if (asked.includes('pandekager')) {
    return {
      text: 'Lækkert! Hvor store var de cirka?',
      tool: 'sparky_ask_user',
      args: {
        mode: 'ask',
        question: 'Hvor store var pandekagerne?',
        options: ['50 g stykket', '80 g stykket', '120 g stykket'],
      },
    };
  }
  if (asked.includes('langsomt')) return slow;
  if (asked.includes('fejl')) return { status: 401 };
  return {
    text: 'Det er helt okay, at dagen ikke blev som planlagt. Et lille skridt er nok.\n\n- Drik et glas vand\n- Gå en kort tur, hvis du har lyst\n\nHvad har du mest brug for lige nu?',
  };
}

createServer(async (req, res) => {
  let raw = '';
  for await (const chunk of req) raw += chunk;
  if (!req.url.endsWith('/chat/completions')) {
    res.writeHead(200, { 'content-type': 'application/json' });
    return res.end(JSON.stringify({ data: [{ id: 'mock' }] }));
  }
  const body = JSON.parse(raw);
  if (process.env.MOCK_LLM_LOG)
    appendFileSync(process.env.MOCK_LLM_LOG, `${raw}\n`);
  const reply = answer(body.messages);
  if (reply.status) {
    res.writeHead(reply.status, { 'content-type': 'application/json' });
    return res.end(JSON.stringify({ error: { message: 'Invalid API key' } }));
  }
  const call = reply.tool && {
    id: `call_${Date.now()}`,
    type: 'function',
    function: { name: reply.tool, arguments: JSON.stringify(reply.args) },
  };
  const usage = { prompt_tokens: 10, completion_tokens: 10, total_tokens: 20 };
  const base = { id: 'mock', created: 0, model: body.model };
  const finish = call ? 'tool_calls' : 'stop';
  if (!body.stream) {
    res.writeHead(200, { 'content-type': 'application/json' });
    return res.end(
      JSON.stringify({
        ...base,
        object: 'chat.completion',
        usage,
        choices: [
          {
            index: 0,
            finish_reason: finish,
            message: {
              role: 'assistant',
              content: reply.text ?? null,
              ...(call && { tool_calls: [call] }),
            },
          },
        ],
      })
    );
  }
  res.writeHead(200, { 'content-type': 'text/event-stream' });
  const send = (delta, finish_reason = null, extra = {}) =>
    res.write(
      `data: ${JSON.stringify({
        ...base,
        object: 'chat.completion.chunk',
        choices: [{ index: 0, delta, finish_reason }],
        ...extra,
      })}\n\n`
    );
  send({ role: 'assistant' });
  for (const word of (reply.text ?? '').match(/\S+\s*/g) ?? []) {
    if (res.destroyed) return;
    send({ content: word });
    await pause(reply.delay ?? 25);
  }
  if (call) send({ tool_calls: [{ index: 0, ...call }] });
  send({}, finish, { usage });
  res.end('data: [DONE]\n\n');
}).listen(port, '127.0.0.1', () => console.log(`mock AI on ${port}`));
