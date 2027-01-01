import { createHash } from 'node:crypto';
import {
  asSchema,
  type ModelMessage,
  type Tool,
  type ToolSet,
  type UIMessage,
} from 'ai';
import {
  isChatToolCategorySlug,
  type ChatToolCategorySlug,
} from '@workspace/shared';
import { ENABLE_TOOLS_TOOL_NAME } from './tools/metaTools.js';

/**
 * Newer Claude models tie every thinking block to the request that produced
 * it: the system prompt, the set of tools and all earlier messages. The agent
 * loop sends those blocks back on each step, so changing any of the three
 * between two steps of one reply fails the request with a 400 ("Invalid
 * `signature` in `thinking` block").
 *
 * For these models chat therefore publishes every tool from the first step.
 * The ones the turn did not load carry `defer_loading`, which keeps them out of
 * the model's context, and sparky_enable_tools answers with references that
 * load them. When a tool has to go for safety, the thinking goes with it.
 */

function withAnthropicOptions(
  current: Tool,
  options: Record<string, boolean>
): Tool {
  return {
    ...current,
    providerOptions: {
      ...current.providerOptions,
      anthropic: { ...current.providerOptions?.anthropic, ...options },
    },
  } as Tool;
}

/**
 * Defers every sent tool that is not loaded, and makes sparky_enable_tools
 * load them by reference. Changes `tools` in place, so call it before the
 * request and before a saved reply is turned back into model messages.
 *
 * `sentNames` are the tools the request will hold: a reference to any other
 * tool is refused by the provider.
 */
export function deferUnloadedTools(
  tools: ToolSet,
  loadedNames: readonly string[],
  sentNames: readonly string[],
  toolNamesByCategory: Record<ChatToolCategorySlug, string[]>
): void {
  const loaded = new Set([...loadedNames, ENABLE_TOOLS_TOOL_NAME]);
  const deferred = new Set(sentNames.filter((name) => !loaded.has(name)));
  for (const name of deferred) {
    if (tools[name])
      tools[name] = withAnthropicOptions(tools[name], { deferLoading: true });
  }

  const enable = tools[ENABLE_TOOLS_TOOL_NAME];
  if (!enable) return;
  tools[ENABLE_TOOLS_TOOL_NAME] = {
    ...enable,
    toModelOutput: ({ input, output }: { input: unknown; output: unknown }) => {
      const categories = (input as { categories?: unknown } | undefined)
        ?.categories;
      const names = new Set(
        (Array.isArray(categories) ? categories : [])
          .filter(isChatToolCategorySlug)
          .flatMap((slug) => toolNamesByCategory[slug])
          .filter((name) => deferred.has(name))
      );
      // Nothing to load: the categories are in already, chat is read only, or
      // the call was not valid. The tool's own text says enough.
      if (names.size === 0) return { type: 'text', value: String(output) };
      // Only references: the provider does not accept them next to text.
      return {
        type: 'content',
        value: [...names].map((toolName) => ({
          type: 'custom' as const,
          providerOptions: { anthropic: { type: 'tool-reference', toolName } },
        })),
      };
    },
  } as Tool;
}

/**
 * Identifies everything a thinking block is tied to, so a reply that waited
 * for an Allow / Deny answer can tell whether its thinking is still valid.
 */
export async function requestPrefixHash(
  system: string,
  tools: ToolSet,
  sentNames: readonly string[],
  messages: readonly unknown[]
): Promise<string> {
  const definitions = await Promise.all(
    [...sentNames]
      .sort()
      .filter((name) => tools[name])
      .map(async (name) => [
        name,
        tools[name].description,
        await asSchema(tools[name].inputSchema).jsonSchema,
        tools[name].providerOptions?.anthropic?.deferLoading === true,
      ])
  );
  return createHash('sha256')
    .update(JSON.stringify([system, definitions, messages]))
    .digest('hex');
}

/** The saved reply without its thinking, for a request that has changed. */
export function withoutThinking(message: UIMessage): UIMessage {
  return {
    ...message,
    parts: message.parts.filter((part) => part.type !== 'reasoning'),
  };
}

/** The same for messages that are already in the model's format. */
export function withoutThinkingInMessages(
  messages: readonly ModelMessage[]
): ModelMessage[] {
  return messages.map((message) =>
    message.role === 'assistant' && Array.isArray(message.content)
      ? {
          ...message,
          content: message.content.filter((part) => part.type !== 'reasoning'),
        }
      : message
  );
}
