import { AssistantChatTransport } from '@assistant-ui/react-ai-sdk';
import { APICallError, type UIMessage, type UIMessageChunk } from 'ai';
import {
  ChatSendError,
  ChatTurnOverError,
  chatErrorText,
  chatTurnChunks,
  chatTurnReplyFrom,
  chatTurnStream,
  type ChatTurnChunksOptions,
  type ChatTurnReply,
} from './chatTurnStream';
import { generateClientId } from './generateClientId';

/** The turn a chat waits on, shared by its transport, Stop and the page. */
export class ActiveChatTurn {
  /** True once this chat sent a message itself instead of finding one. */
  sent = false;
  private showHistory?: () => Promise<void>;

  constructor(
    public id?: string,
    /** See `ChatTurnChunksOptions.quiet`. */
    public quiet = false
  ) {}

  begin(id: string) {
    this.id = id;
    this.sent = true;
    this.quiet = false;
  }

  end(id: string) {
    if (this.id === id) this.id = undefined;
  }

  /** How to show the saved history in place of what is on the screen. */
  onReload(showHistory: () => Promise<void>) {
    this.showHistory = showHistory;
  }

  async reload() {
    await this.showHistory?.();
  }
}

type TransportOptions = NonNullable<
  ConstructorParameters<typeof AssistantChatTransport<UIMessage>>[0]
> & {
  turn: ActiveChatTurn;
  texts: ChatTurnChunksOptions['texts'];
};

const turnStreamUrl = (turnId: string) => `/api/chat/turns/${turnId}/stream`;

function unlessAborted(
  sent: Promise<ReadableStream<UIMessageChunk>>,
  signal: AbortSignal
) {
  return new Promise<ReadableStream<UIMessageChunk>>((resolve, reject) => {
    const leave = () => {
      reject(signal.reason);
      sent.then((stream) => stream.cancel()).catch(() => {});
    };
    if (signal.aborted) return leave();
    signal.addEventListener('abort', leave, { once: true });
    sent
      .then(resolve, reject)
      .finally(() => signal.removeEventListener('abort', leave));
  });
}

/**
 * Gives every message a turn id, which makes the server finish the answer
 * whether or not anyone is connected, and follows the turn across dropped
 * connections. The runtime resumes `turn.id` by itself when it mounts.
 */
export class ChatTurnTransport extends AssistantChatTransport<UIMessage> {
  private readonly chatTurn: TransportOptions;
  private heardAt = 0;

  // The runtime clones a transport by calling this with the same options.
  constructor(options: TransportOptions) {
    super({
      ...options,
      resumable: {
        resumeApi: turnStreamUrl,
        // Only says what to resume: `turn` already keeps track of it.
        storage: {
          getStreamId: () => options.turn.id ?? null,
          setStreamId: () => {},
          clear: () => {},
        },
      },
    });
    this.chatTurn = options;
  }

  override __internal_clone() {
    return new ChatTurnTransport(this.chatTurn);
  }

  protected override processResponseStream(
    body: ReadableStream<Uint8Array<ArrayBufferLike>>
  ) {
    const heard = new TransformStream<
      Uint8Array<ArrayBufferLike>,
      Uint8Array<ArrayBufferLike>
    >({
      transform: (bytes, controller) => {
        this.heardAt = Date.now();
        controller.enqueue(bytes);
      },
    });
    return super.processResponseStream(body.pipeThrough(heard));
  }

  override async sendMessages(
    options: Parameters<AssistantChatTransport<UIMessage>['sendMessages']>[0]
  ) {
    const turnId = generateClientId();
    this.chatTurn.turn.begin(turnId);
    return this.stream(turnId, options.abortSignal, async (signal) => {
      // Leaving right after Send must not take the message back, so the
      // request itself is never aborted. Only its answer is left unread.
      const sent = super.sendMessages({
        ...options,
        abortSignal: undefined,
        body: { ...options.body, turnId },
      });
      try {
        return await unlessAborted(sent, signal);
      } catch (error) {
        if (!APICallError.isInstance(error) || !error.statusCode) throw error;
        const { statusCode, responseBody = '' } = error;
        if (statusCode === 410 || statusCode === 422)
          return chatTurnReplyFrom(statusCode, responseBody);
        const message = chatErrorText(responseBody) || error.message;
        // A proxy can give up on a message that the server is answering.
        throw statusCode >= 500
          ? new ChatSendError(message)
          : new ChatTurnOverError(message);
      }
    });
  }

  override async reconnectToStream({
    abortSignal,
  }: Parameters<AssistantChatTransport<UIMessage>['reconnectToStream']>[0]) {
    const { id } = this.chatTurn.turn;
    return id ? this.stream(id, abortSignal) : null;
  }

  /** Waits until the turn is over, for a chat that is no longer open. */
  async waitForEnd(turnId: string, signal: AbortSignal) {
    for await (const _ of this.chunks(turnId, signal)) {
      // Nobody is looking at them.
    }
  }

  private stream(
    turnId: string,
    abortSignal: AbortSignal | undefined,
    send?: ChatTurnChunksOptions['send']
  ): ReadableStream<UIMessageChunk> {
    const watching = new AbortController();
    const leave = () => watching.abort(abortSignal?.reason);
    abortSignal?.addEventListener('abort', leave, { once: true });
    if (abortSignal?.aborted) leave();
    return chatTurnStream(this.chunks(turnId, watching.signal, send), leave);
  }

  private chunks(
    turnId: string,
    signal: AbortSignal,
    send?: ChatTurnChunksOptions['send']
  ) {
    const { turn, texts } = this.chatTurn;
    return chatTurnChunks({
      signal,
      send,
      attach: (connection) => this.attach(turnId, connection),
      lastHeardAt: () => this.heardAt,
      reload: () => turn.reload(),
      quiet: turn.quiet,
      onEnd: () => turn.end(turnId),
      texts,
    });
  }

  private async attach(
    turnId: string,
    signal: AbortSignal
  ): Promise<ChatTurnReply> {
    const response = await fetch(turnStreamUrl(turnId), {
      credentials: 'include',
      signal,
    });
    return response.ok && response.body
      ? this.processResponseStream(response.body)
      : chatTurnReplyFrom(response.status, await response.text());
  }
}
