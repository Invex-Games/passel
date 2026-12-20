// Passel's client core: plain TypeScript, no framework, shared by the web app and the extension.

export { ApiClient, ApiError, defaultDevUser, isValidDevUser, type ApiClientOptions } from './api.ts';
export {
    buildReport,
    ClientErrorReporter,
    fallbackAppVersion,
    installErrorReporting,
    maxMessageLength,
    maxStackLength,
    retryAfterMs,
    maxFrames,
    stackFrames,
    toAppVersion,
    truncate,
    type ClientErrorReport,
    type ClientErrorReporterOptions,
    type ClientKind,
    type ErrorEventTarget,
    type ReportOutcome,
    type ReportOptions,
} from './client-errors.ts';
export { linkUrl, maxUrlLength, toSendRequest } from './compose.ts';
export {
    EventStream,
    defaultRetryMs,
    idleTimeoutMs,
    maxRetryMs,
    toFeedEvent,
    type ConnectionState,
    type EventStreamOptions,
    type FeedEvent,
} from './events.ts';
export { FeedStore, type FeedState, type FeedStatus, type FeedStoreOptions, type SendResult } from './feed.ts';
export { readEventStream, SseParser, type SseEvent, type SseHandlers } from './sse.ts';
export { globalTimers, type Timers } from './timing.ts';
export {
    isBlank,
    parseItem,
    parseItemPage,
    parseProblem,
    parseUser,
    type Item,
    type ItemPage,
    type Link,
    type Note,
    type Problem,
    type SendItemRequest,
    type User,
} from './types.ts';
