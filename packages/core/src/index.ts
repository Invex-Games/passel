// Passel's client core: plain TypeScript, no framework, shared by the web app and the extension.

export {
    ApiClient,
    ApiError,
    attachmentFileName,
    defaultDevUser,
    defaultExportFileName,
    defaultFilesExportName,
    devCredentials,
    errorFrom,
    fileTooLargeProblemType,
    fullProblemType,
    isValidDevUser,
    sendLimitMessage,
    serverStorageFullProblemType,
    storageFullProblemType,
    tooManyItemsProblemType,
    waitSeconds,
    type AccountExport,
    type ApiClientOptions,
    type Credentials,
    type FilesExportAnswer,
    type TransferOptions,
} from './api.ts';
export {
    AuthSession,
    localLock,
    MemoryTokenStorage,
    newNonce,
    parseStoredSession,
    signInErrorMessage,
    signInOutcome,
    webLock,
    webStorageTokens,
    type AuthSessionOptions,
    type Lock,
    type SessionState,
    type SignInOutcome,
    type StoredSession,
    type TokenStorage,
} from './auth.ts';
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
    browserDescription,
    browserDeviceName,
    describeThisDevice,
    deviceName,
    loadDevices,
    maxDeviceNameLength,
    needsDescribing,
    type BrowserInfo,
} from './devices.ts';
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
export {
    FeedStore,
    type FeedState,
    type FeedStatus,
    type FeedStoreOptions,
    type ItemDeletion,
    type SendResult,
} from './feed.ts';
export {
    chooseExportTarget,
    FileExporter,
    type ExportTarget,
    type FileExporterOptions,
    type FilesExport,
    type SaveFileHandle,
    type SaveFilePicker,
} from './file-exporter.ts';
export { FileSaver, type FileSave, type FileSaverOptions, type FileSaverState } from './file-saver.ts';
export {
    FileSender,
    uploadKeptMs,
    type FileSend,
    type FileSenderOptions,
    type FileSenderState,
    type FileSendPhase,
} from './file-sender.ts';
export { formatSize, maxFileNameLength, maxFileSize, saveFile, uploadName, type Downloader, type SavedFile } from './files.ts';
export { readEventStream, SseParser, type SseEvent, type SseHandlers } from './sse.ts';
export { mayHaveThumbnail, Thumbnails, type ThumbnailsOptions, type ThumbnailsState } from './thumbnails.ts';
export { globalTimers, type Timers } from './timing.ts';
export {
    isBlank,
    parseDevice,
    parseDeviceList,
    parseItem,
    parseItemPage,
    parseProblem,
    parseTokens,
    parseUpload,
    parseUser,
    type Device,
    type DeviceDescription,
    type DeviceKind,
    type FileItem,
    type Item,
    type ItemPage,
    type Link,
    type Note,
    type Problem,
    type SendItemRequest,
    type Tokens,
    type Upload,
    type User,
} from './types.ts';
export { fetchUpload, xhrUpload, type UploadInit, type UploadTransport } from './upload.ts';
