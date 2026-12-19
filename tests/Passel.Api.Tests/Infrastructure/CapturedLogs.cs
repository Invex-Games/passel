using System.Collections.Concurrent;
using Microsoft.Extensions.Logging;
using Passel.Api.Logging;

namespace Passel.Api.Tests.Infrastructure;

internal sealed record LogEntry(string Category, LogLevel Level, string Rendered, Dictionary<string, string> State);

/// <summary>Every entry the API logs, with its message, its values and any exception rendered as text.</summary>
internal sealed class CapturedLogs : ILoggerProvider
{
    private readonly ConcurrentQueue<LogEntry> _entries = new();

    public IReadOnlyList<LogEntry> All => [.. _entries];

    public ILogger CreateLogger(string categoryName) => new Logger(categoryName, _entries);

    public void Dispose()
    {
    }

    /// <summary>The request log's entries, once there are <paramref name="count" />: each is written after its response.</summary>
    public Task<IReadOnlyList<LogEntry>> WaitForRequests(int count) => WaitFor(RequestLogging.Category, count);

    /// <summary>The entries of <paramref name="category" />, once there are <paramref name="count" />, or after 10 seconds.</summary>
    public async Task<IReadOnlyList<LogEntry>> WaitFor(string category, int count)
    {
        var deadline = DateTime.UtcNow.AddSeconds(10);

        while (true)
        {
            var entries = All.Where(e => e.Category == category).ToList();

            if (entries.Count >= count || DateTime.UtcNow > deadline)
                return entries;

            await Task.Delay(50, TestContext.Current.CancellationToken);
        }
    }

    private sealed class Logger(string category, ConcurrentQueue<LogEntry> entries) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;

        public bool IsEnabled(LogLevel logLevel) => true;

        public void Log<TState>(
            LogLevel logLevel,
            EventId eventId,
            TState state,
            Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            var values = state is IEnumerable<KeyValuePair<string, object?>> pairs
                ? pairs.ToDictionary(p => p.Key, p => Convert.ToString(p.Value) ?? "")
                : [];

            var rendered = string.Join('\n',
                [formatter(state, exception), .. values.Select(v => $"{v.Key}={v.Value}"), exception?.ToString()]);

            entries.Enqueue(new(category, logLevel, rendered, values));
        }
    }
}
