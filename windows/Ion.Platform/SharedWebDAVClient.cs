using System.Net;
using System.Buffers;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using Ion.NativeBridge;
using SharedDAVResponse = Ion.NativeBridge.DAVResponse;

namespace Ion.Platform;

/// Platform network adapter. The protocol lives exclusively in the Zig operation.
public sealed class SharedWebDAVClient : IDisposable
{
    // The transport owns large receive buffers until the core has copied the response.
    sealed unsafe class ResponseBuffer(int capacity) : MemoryManager<byte>
    {
        byte* pointer = (byte*)NativeMemory.Alloc((nuint)capacity);

        public override Span<byte> GetSpan() =>
            pointer != null ? new Span<byte>(pointer, capacity) : throw new ObjectDisposedException(nameof(ResponseBuffer));

        public override MemoryHandle Pin(int elementIndex = 0)
        {
            if ((uint)elementIndex > (uint)capacity) throw new ArgumentOutOfRangeException(nameof(elementIndex));
            if (pointer == null) throw new ObjectDisposedException(nameof(ResponseBuffer));
            return new MemoryHandle(pointer + elementIndex);
        }

        public override void Unpin() { }

        protected override void Dispose(bool disposing)
        {
            if (pointer == null) return;
            NativeMemory.Clear(pointer, (nuint)capacity);
            NativeMemory.Free(pointer);
            pointer = null;
        }
    }

    internal static readonly HttpRequestOptionsKey<int> ResponseLimit = new("Ion.WebDAV.ResponseLimit");
    readonly HttpClient client;
    public SharedWebDAVClient() : this(new SocketsHttpHandler
    {
        AllowAutoRedirect = false, AutomaticDecompression = DecompressionMethods.None,
        UseCookies = false, Credentials = null, PreAuthenticate = false,
        MaxResponseHeadersLength = 64, ConnectTimeout = TimeSpan.FromSeconds(30)
    }) { }
    // Injection is internal and is used by tests, never persisted as a target option.
    internal SharedWebDAVClient(HttpMessageHandler handler)
    {
        client = new HttpClient(handler, disposeHandler: true) { Timeout = Timeout.InfiniteTimeSpan };
    }
    public Task<DAVAction> RunAsync(uint kind, byte[] target, string username, string password,
        byte[]? ciphertext = null, byte[]? revision = null, CancellationToken cancellation = default) => Task.Run(async () =>
    {
        if (target.Length > 256 * 1024 || (ciphertext?.Length ?? 0) > 32 * 1024 * 1024 ||
            (revision?.Length ?? 0) > 65536) throw new ArgumentException("DAV input limit");
        using var config = JsonDocument.Parse(target);
        if (config.RootElement.GetProperty("username").GetString() != username || username.Contains(':') ||
            password.Length == 0 || Encoding.UTF8.GetByteCount(password) > 4096 || password.Contains('\0')) throw new ArgumentException("Invalid DAV credentials");
        using var operation = new WebDAVOperation(kind, target, ciphertext, revision);
        var authorization = Convert.ToBase64String(Encoding.UTF8.GetBytes(username + ":" + password));
        string? origin = null;
        while (true)
        {
            if (cancellation.IsCancellationRequested) operation.Cancel();
            var action = operation.Next();
            if (action.Kind != 1) return action;
            if (!Uri.TryCreate(action.Url, UriKind.Absolute, out var url) || url.Scheme != "https" || url.UserInfo.Length != 0 ||
                url.AbsoluteUri != action.Url) throw new InvalidDataException("Invalid DAV URL");
            var currentOrigin = url.GetLeftPart(UriPartial.Authority);
            if (origin != null && origin != currentOrigin) throw new InvalidDataException("DAV origin changed");
            origin = currentOrigin;
            var response = await SendAsync(action, url, authorization, cancellation).ConfigureAwait(false);
            using (response.Owner)
            {
                if (cancellation.IsCancellationRequested) { operation.Cancel(); continue; }
                operation.Supply(action.RequestId, response);
            }
        }
    });

    async Task<SharedDAVResponse> SendAsync(DAVAction action, Uri url, string authorization, CancellationToken cancellation)
    {
        string[] methods = ["", "PROPFIND", "MKCOL", "GET", "PUT", "MOVE", "DELETE", "LOCK", "UNLOCK"];
        if (action.Method == 0 || action.Method >= methods.Length) throw new InvalidDataException("Invalid DAV method");
        if (action.Deadline <= WebDAVOperation.Now) return new(0, 2, [], ReadOnlyMemory<byte>.Empty);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeout.CancelAfter(TimeSpan.FromMilliseconds(Math.Max(1, (long)action.Deadline - (long)WebDAVOperation.Now)));
        using var request = new HttpRequestMessage(new HttpMethod(methods[action.Method]), url);
        // Explicit 1.1 avoids HTTP/2 transport retries after GOAWAY for mutating methods.
        request.Options.Set(ResponseLimit, checked((int)action.ResponseLimit));
        request.Version = HttpVersion.Version11;
        request.VersionPolicy = HttpVersionPolicy.RequestVersionExact;
        // Content headers are present even on a bodyless GET/DELETE.
        request.Content = new ReadOnlyMemoryContent(action.Body);
        foreach (var header in action.Headers)
        {
            if (header.Length != 2 || header[0].Equals("Authorization", StringComparison.OrdinalIgnoreCase)) throw new InvalidDataException("Invalid DAV header");
            if (!request.Headers.TryAddWithoutValidation(header[0], header[1]) &&
                !(request.Content?.Headers.TryAddWithoutValidation(header[0], header[1]) ?? false)) throw new InvalidDataException("Invalid DAV header");
        }
        request.Headers.Authorization = new AuthenticationHeaderValue("Basic", authorization);
        request.Headers.AcceptEncoding.Clear();
        request.Headers.AcceptEncoding.ParseAdd("identity");
        ResponseBuffer? owner = null;
        try
        {
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false);
            var headers = response.Headers.NonValidated.Concat(response.Content.Headers.NonValidated)
                .SelectMany(pair => pair.Value.Select(value => new[] { pair.Key, value })).ToArray();
            if (headers.Length > 128 || JsonSerializer.SerializeToUtf8Bytes(headers).Length > 65536 ||
                response.Content.Headers.ContentLength > (long)action.ResponseLimit) return new(0, 5, [], ReadOnlyMemory<byte>.Empty);
            await using var stream = await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
            int limit = checked((int)(response.Content.Headers.ContentLength ?? (long)action.ResponseLimit));
            Memory<byte> buffer = limit > 64 * 1024
                ? (owner = new ResponseBuffer(limit)).Memory
                : GC.AllocateUninitializedArray<byte>(limit);
            int length = 0;
            while (length < limit)
            {
                var count = await stream.ReadAsync(buffer.Slice(length, Math.Min(64 * 1024, limit - length)), timeout.Token).ConfigureAwait(false);
                if (count == 0) break;
                length += count;
            }
            if (length == limit && await stream.ReadAsync(new byte[1], timeout.Token).ConfigureAwait(false) != 0)
                return new(0, 5, [], ReadOnlyMemory<byte>.Empty);
            if (response.Content.Headers.ContentLength is long expected && length != expected)
                return new(0, 1, [], ReadOnlyMemory<byte>.Empty);
            var result = new SharedDAVResponse((uint)response.StatusCode, 0, headers, buffer[..length], owner);
            owner = null; // the driver releases the buffer after supplying it
            return result;
        }
        catch (OperationCanceledException) { return new(0, cancellation.IsCancellationRequested ? 4u : 2u, [], ReadOnlyMemory<byte>.Empty); }
        catch (HttpRequestException error) { return new(0, error.HttpRequestError == HttpRequestError.SecureConnectionError ? 3u : 1u, [], ReadOnlyMemory<byte>.Empty); }
        catch (IOException) { return new(0, 1, [], ReadOnlyMemory<byte>.Empty); }
        finally { (owner as IDisposable)?.Dispose(); }
    }
    public void Dispose() => client.Dispose();
}
