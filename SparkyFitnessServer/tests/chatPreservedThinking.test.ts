import { createHash } from 'node:crypto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { jsonSchema, tool, type UIMessageChunk } from 'ai';
import chatService from '../services/chatService.js';
import chatRepository from '../models/chatRepository.js';
import measurementRepository from '../models/measurementRepository.js';
import foodEntryService from '../services/foodEntryService.js';
import { getChatWriteMode } from '../models/chatWriteModeRepository.js';
import { loadMcpServerTools } from '../ai/tools/mcpServerTools.js';
import { bindsThinkingToRequest } from '../ai/modelCapabilities.js';

vi.mock('../ai/chatApprovalSummary.js', () => ({
  getChatApprovalSummary: vi.fn(async () => undefined),
  getFamilyApprovalSummary: vi.fn(async () => undefined),
}));
vi.mock('../ai/tools/mcpServerTools.js', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../ai/tools/mcpServerTools.js')>()),
  loadMcpServerTools: vi.fn(async () => ({})),
}));
vi.mock('../services/coachChatContextService.js', () => ({
  CoachChatError: class CoachChatError extends Error {},
  getCoachChatContext: vi.fn(async () => ({
    extraPrompt: null,
    toolCategories: null,
  })),
}));
vi.mock('../models/chatWriteModeRepository.js', () => ({
  getChatWriteMode: vi.fn(async () => 'ask_for_edit_delete'),
  saveChatWriteMode: vi.fn(),
}));
vi.mock('../models/chatRepository');
vi.mock('../models/userRepository');
vi.mock('../models/measurementRepository');
vi.mock('../config/logging', () => ({ log: vi.fn() }));
vi.mock('../models/globalSettingsRepository.js', () => ({
  isPrivateNetworkAiAllowed: vi.fn().mockResolvedValue(false),
}));
vi.mock('../utils/timezoneLoader', () => ({
  loadUserTimezone: vi.fn(async () => 'UTC'),
}));
vi.mock('../services/foodEntryService', () => ({
  default: { createFoodEntry: vi.fn(), deleteFoodEntry: vi.fn() },
}));

type Block = Record<string, unknown> & { type: string };
type AnthropicRequest = {
  stream?: boolean;
  system: Array<{ text: string }>;
  tools: Array<{
    name: string;
    description: string;
    defer_loading?: boolean;
    cache_control?: unknown;
  }>;
  messages: Array<{ role: string; content: Block[] }>;
};

const withoutCacheMarks = (value: unknown): string =>
  JSON.stringify(value, (key, v) => (key === 'cache_control' ? undefined : v));

const referencesIn = (value: unknown): string[] =>
  [...JSON.stringify(value).matchAll(/"tool_name":"(\w+)"/g)].map((m) => m[1]);

// What a thinking block after `before` is tied to: the system prompt, the
// tools and the messages. A deferred tool counts once something names it.
function prefixSignature(request: AnthropicRequest, before: unknown[]): string {
  const named = new Set(referencesIn(before));
  const tools = request.tools
    .filter((t) => !t.defer_loading || named.has(t.name))
    .sort((a, b) => a.name.localeCompare(b.name));
  return createHash('sha256')
    .update(withoutCacheMarks([request.system, tools, before]))
    .digest('hex');
}

// Stands in for the Messages API and applies its documented checks.
function fakeAnthropic(replies: Block[][]) {
  const requests: AnthropicRequest[] = [];
  const refuse = (message: string) =>
    Response.json(
      { type: 'error', error: { type: 'invalid_request_error', message } },
      { status: 400 }
    );
  const fetchMock = vi.fn(async (_url: unknown, init?: RequestInit) => {
    const request = JSON.parse(String(init?.body)) as AnthropicRequest;
    requests.push(request);
    const sent = new Map(request.tools.map((t) => [t.name, t]));
    for (const name of referencesIn(request.messages)) {
      if (!sent.has(name)) return refuse(`Tool reference '${name}' not found`);
    }
    if (request.tools.some((t) => t.defer_loading && t.cache_control))
      return refuse('defer_loading and cache_control');
    for (const [i, message] of request.messages.entries()) {
      for (const block of message.content) {
        if (
          block.type === 'thinking' &&
          block.signature !==
            prefixSignature(request, request.messages.slice(0, i))
        )
          return refuse(
            `messages.${i}.content.0: Invalid \`signature\` in \`thinking\` block.`
          );
      }
    }
    const reply = replies.shift();
    if (!reply) throw new Error('No scripted reply left.');
    const content: Block[] = [
      {
        type: 'thinking',
        thinking: '',
        signature: prefixSignature(request, request.messages),
      },
      ...reply,
    ];
    const stop_reason = reply.some((b) => b.type === 'tool_use')
      ? 'tool_use'
      : 'end_turn';
    const message = {
      id: `msg_${requests.length}`,
      type: 'message',
      role: 'assistant',
      model: 'claude-opus-5-6',
      usage: { input_tokens: 1, output_tokens: 1 },
    };
    if (!request.stream)
      return Response.json({ ...message, content, stop_reason });
    const events: Block[] = [
      {
        type: 'message_start',
        message: { ...message, content: [], stop_reason: null },
      },
      ...content.flatMap((block, index): Block[] => {
        const [empty, delta] =
          block.type === 'thinking'
            ? [
                { type: 'thinking', thinking: '', signature: '' },
                { type: 'signature_delta', signature: block.signature },
              ]
            : block.type === 'tool_use'
              ? [
                  { ...block, input: {} },
                  {
                    type: 'input_json_delta',
                    partial_json: JSON.stringify(block.input),
                  },
                ]
              : [
                  { type: 'text', text: '' },
                  { type: 'text_delta', text: block.text },
                ];
        return [
          { type: 'content_block_start', index, content_block: empty },
          { type: 'content_block_delta', index, delta },
          { type: 'content_block_stop', index },
        ];
      }),
      {
        type: 'message_delta',
        delta: { stop_reason, stop_sequence: null },
        usage: { output_tokens: 1 },
      },
      { type: 'message_stop' },
    ];
    return new Response(
      events
        .map((e) => `event: ${e.type}\ndata: ${JSON.stringify(e)}\n\n`)
        .join(''),
      { headers: { 'content-type': 'text/event-stream' } }
    );
  });
  vi.stubGlobal('fetch', fetchMock);
  return requests;
}

const text = (value: string): Block => ({ type: 'text', text: value });
const call = (id: string, name: string, input: unknown): Block => ({
  type: 'tool_use',
  id,
  name,
  input,
});
const enable = (...categories: string[]) =>
  call('toolu_enable', 'sparky_enable_tools', { categories });
const removeEntry = call('toolu_delete', 'sparky_manage_food', {
  action: 'delete_entry',
  entry_id: '00000000-0000-4000-8000-000000000001',
});

const USER = 'user-123';
const plainMessage = { role: 'user', content: 'I ate an apple' };

const drain = async (stream: ReadableStream<UIMessageChunk>) => {
  const chunks: UIMessageChunk[] = [];
  const reader = stream.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) return chunks;
    chunks.push(value);
  }
};

type StreamArgs = Parameters<typeof chatService.processChatMessageStream>;
const stream = async (messages: unknown[], toolCategories?: string[]) => {
  const result = await chatService.processChatMessageStream(
    messages as StreamArgs[0],
    'svc-1',
    USER,
    USER,
    false,
    toolCategories,
    'conversation-1',
    true
  );
  return drain(result.stream);
};
const errorsIn = (chunks: UIMessageChunk[]) =>
  chunks.filter((chunk) => chunk.type === 'error');

const useModel = (model: string) =>
  vi.mocked(chatRepository.getAiServiceSettingForBackend).mockResolvedValue({
    id: 'svc-1',
    service_type: 'anthropic',
    api_key: 'test-key',
    model_name: model,
    source: 'user',
  } as never);

beforeEach(() => {
  vi.clearAllMocks();
  useModel('claude-opus-5-6');
  vi.mocked(chatRepository.saveChatHistory).mockResolvedValue(true);
  vi.mocked(chatRepository.claimChatApproval).mockResolvedValue(true);
  vi.mocked(measurementRepository.getCustomCategories).mockResolvedValue([]);
  vi.mocked(foodEntryService.deleteFoodEntry).mockResolvedValue(true as never);
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.useRealTimers();
});

describe('bindsThinkingToRequest', () => {
  it.each([
    ['claude-opus-5-6', true],
    ['claude-opus-5-5', true],
    ['claude-sonnet-5-5', true],
    ['claude-haiku-5-5', true],
    ['claude-fable-5-1', true],
    ['claude-opus-6', true],
    ['claude-opus-5', false],
    ['claude-opus-5-20260401', false],
    ['claude-opus-4-8', false],
    ['claude-sonnet-5', false],
    ['claude-fable-5', false],
    ['claude-haiku-4-5-20251001', false],
    ['claude-3-5-sonnet-20241022', false],
  ])('%s: %s', (model, expected) => {
    expect(bindsThinkingToRequest('anthropic', model)).toBe(expected);
  });

  it('leaves other providers alone', () => {
    expect(bindsThinkingToRequest('openrouter', 'claude-opus-5-6')).toBe(false);
  });
});

describe('models that tie thinking to the request', () => {
  it('keeps the system prompt and tools the same when tools are enabled mid-reply', async () => {
    const requests = fakeAnthropic([[enable('food')], [text('Done.')]]);
    const chunks = await stream([plainMessage]);

    expect(errorsIn(chunks)).toEqual([]);
    expect(requests).toHaveLength(2);
    expect(withoutCacheMarks(requests[1].system)).toBe(
      withoutCacheMarks(requests[0].system)
    );
    expect(withoutCacheMarks(requests[1].tools)).toBe(
      withoutCacheMarks(requests[0].tools)
    );
  });

  it('loads what was held back by reference, and only that', async () => {
    const requests = fakeAnthropic([[enable('food')], [text('Done.')]]);
    await stream([plainMessage]);

    const deferred = requests[0].tools
      .filter((t) => t.defer_loading)
      .map((t) => t.name);
    expect(deferred).toContain('sparky_manage_meal_plans');
    expect(deferred).not.toContain('sparky_manage_food');
    expect(deferred).not.toContain('sparky_enable_tools');

    const result = requests[1].messages.at(-1)?.content[0];
    const loaded = referencesIn(result);
    expect(loaded).toContain('sparky_manage_meal_plans');
    expect(loaded).not.toContain('sparky_manage_food');
    // Exercise plans are held back too, but were not asked for.
    expect(deferred).toContain('sparky_manage_workout_plans');
    expect(loaded).not.toContain('sparky_manage_workout_plans');
  });

  it('answers with text when there is nothing left to load', async () => {
    const requests = fakeAnthropic([[enable('goals')], [text('Done.')]]);
    expect(errorsIn(await stream([plainMessage]))).toEqual([]);
    expect(JSON.stringify(requests[1].messages.at(-1))).toContain(
      'Enabled tool categories: goals'
    );
  });

  it('works without streaming', async () => {
    const requests = fakeAnthropic([[enable('food')], [text('Done.')]]);
    const reply = await chatService.processChatMessage(
      [plainMessage],
      'svc-1',
      USER,
      USER
    );
    expect(reply.content).toBe('Done.');
    expect(requests).toHaveLength(2);
  });

  it('never refers to a tool that read-only chat leaves out', async () => {
    vi.mocked(getChatWriteMode).mockResolvedValue('read_only');
    const requests = fakeAnthropic([
      [enable('food', 'exercise')],
      [removeEntry],
      [text('Done.')],
    ]);
    expect(errorsIn(await stream([plainMessage]))).toEqual([]);
    expect(requests).toHaveLength(3);
    expect(foodEntryService.deleteFoodEntry).not.toHaveBeenCalled();
    vi.mocked(getChatWriteMode).mockResolvedValue('ask_for_edit_delete');
  });

  it('drops outside tools once a family account was used, without failing', async () => {
    const search = vi.fn(async () => 'notes');
    vi.mocked(loadMcpServerTools).mockResolvedValueOnce({
      mcp_notes__search: tool({
        description: 'Searches notes.',
        inputSchema: jsonSchema({ type: 'object', properties: {} }),
        execute: search,
      }),
    });
    const requests = fakeAnthropic([
      [
        call('toolu_family', 'sparky_manage_food', {
          action: 'search_meal',
          family_member_id: '00000000-0000-4000-8000-000000000002',
        }),
      ],
      [enable('exercise')],
      [text('Done.')],
    ]);
    expect(errorsIn(await stream([plainMessage]))).toEqual([]);
    const outside = requests.map((request) =>
      request.tools.some((t) => t.name === 'mcp_notes__search')
    );
    expect(outside).toEqual([true, false, false]);
    expect(search).not.toHaveBeenCalled();
    // Only the thinking from before the change is gone.
    const thinking = requests.map(
      (request) =>
        request.messages
          .flatMap((m) => m.content)
          .filter((block) => block.type === 'thinking').length
    );
    expect(thinking).toEqual([0, 0, 1]);
  });

  it('works with hand-picked categories', async () => {
    const requests = fakeAnthropic([
      [call('toolu_1', 'sparky_manage_food', { action: 'nonsense' })],
      [text('Done.')],
    ]);
    expect(errorsIn(await stream([plainMessage], ['food']))).toEqual([]);
    expect(requests).toHaveLength(2);
    expect(requests[0].tools.some((t) => t.defer_loading)).toBe(false);
  });

  describe('after an Allow / Deny answer', () => {
    // First leg: enable tools, then a delete that waits for an answer.
    const pause = async (
      first: Block = enable('food'),
      last: Block[][] = [[text('Deleted.')]]
    ) => {
      const requests = fakeAnthropic([[first], [removeEntry], ...last]);
      const chunks = await stream([plainMessage]);
      expect(errorsIn(chunks)).toEqual([]);
      expect(foodEntryService.deleteFoodEntry).not.toHaveBeenCalled();
      return { requests, answer: answerTo() };
    };
    // The saved reply with its waiting call allowed, as the client sends it.
    const answerTo = () => {
      const continued = vi
        .mocked(chatRepository.saveApprovalContinuation)
        .mock.calls.at(-1);
      const saved = (continued
        ? { ...continued[2], id: continued[0] }
        : vi
            .mocked(chatRepository.saveChatHistory)
            .mock.calls.map(([entry]) => entry)
            .find((entry) => entry.messageType === 'assistant')) as unknown as {
        id: string;
        parts: Array<Record<string, unknown>>;
        metadata: Record<string, unknown>;
      };
      // As it comes back from the database.
      const row = JSON.parse(JSON.stringify(saved)) as typeof saved;
      vi.mocked(chatRepository.getChatHistoryEntryById).mockResolvedValue({
        ...row,
        user_id: USER,
        message_type: 'assistant',
      } as never);
      return {
        id: row.id,
        role: 'assistant',
        parts: row.parts.map((part) =>
          part.state === 'approval-requested'
            ? {
                ...part,
                state: 'approval-responded',
                approval: { ...(part.approval as object), approved: true },
              }
            : part
        ),
      };
    };
    const thinkingIn = (request: AnthropicRequest) =>
      request.messages
        .flatMap((m) => m.content)
        .filter((block) => block.type === 'thinking');

    it('goes on with its thinking intact', async () => {
      const { requests, answer } = await pause();
      const chunks = await stream([plainMessage, answer]);
      expect(errorsIn(chunks)).toEqual([]);
      expect(foodEntryService.deleteFoodEntry).toHaveBeenCalledTimes(1);
      expect(requests).toHaveLength(3);
      expect(thinkingIn(requests[2])).toHaveLength(2);
    });

    it('goes on without its thinking when the request had to change', async () => {
      const { requests, answer } = await pause();
      // The system prompt holds the custom categories.
      vi.mocked(measurementRepository.getCustomCategories).mockResolvedValue([
        { name: 'Grip', measurement_type: 'kg', frequency: 'Daily' },
      ] as never);
      vi.useFakeTimers({ toFake: ['Date'] });
      vi.setSystemTime(Date.now() + 2 * 24 * 60 * 60 * 1000);
      const chunks = await stream([plainMessage, answer]);
      expect(errorsIn(chunks)).toEqual([]);
      expect(foodEntryService.deleteFoodEntry).toHaveBeenCalledTimes(1);
      expect(thinkingIn(requests[2])).toHaveLength(0);
    });

    it('goes on after a tool that failed before the pause', async () => {
      // The person sees another error text than the model did, and only that
      // one is saved, so the thinking after it no longer fits.
      const { requests, answer } = await pause(
        call('toolu_bad', 'sparky_manage_food', { action: 'nonsense' })
      );
      const chunks = await stream([plainMessage, answer]);
      expect(errorsIn(chunks)).toEqual([]);
      expect(foodEntryService.deleteFoodEntry).toHaveBeenCalledTimes(1);
      expect(requests).toHaveLength(3);
    });

    it('goes on after a second answer when the first had to drop thinking', async () => {
      const second = { ...removeEntry, id: 'toolu_delete_2' };
      const { requests, answer } = await pause(undefined, [
        [second],
        [text('Deleted.')],
      ]);
      vi.mocked(measurementRepository.getCustomCategories).mockResolvedValue([
        { name: 'Grip', measurement_type: 'kg', frequency: 'Daily' },
      ] as never);
      vi.useFakeTimers({ toFake: ['Date'] });
      vi.setSystemTime(Date.now() + 2 * 24 * 60 * 60 * 1000);
      expect(errorsIn(await stream([plainMessage, answer]))).toEqual([]);
      expect(errorsIn(await stream([plainMessage, answerTo()]))).toEqual([]);
      expect(requests).toHaveLength(4);
      expect(foodEntryService.deleteFoodEntry).toHaveBeenCalledTimes(2);
    });
  });
});

describe('models that accept a changed request', () => {
  it('still adds tools and rules step by step', async () => {
    useModel('claude-sonnet-5');
    const requests = fakeAnthropic([[enable('food')], [text('Done.')]]);
    await stream([plainMessage]);
    const names = (i: number) => requests[i].tools.map((t) => t.name);
    expect(requests[0].tools.some((t) => t.defer_loading)).toBe(false);
    expect(names(0)).not.toContain('sparky_manage_meal_plans');
    expect(names(1)).toContain('sparky_manage_meal_plans');
  });
});
