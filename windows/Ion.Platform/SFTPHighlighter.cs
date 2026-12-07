using System.Collections.Concurrent;
using System.Diagnostics;
using System.Reflection.PortableExecutable;
using System.Security.Cryptography;
using System.Text.Json;

namespace Ion.Platform;

public sealed class SFTPHighlighter
{
    const long MaximumPackageBytes = 256L * 1024 * 1024;
    const long MaximumFileBytes = 64L * 1024 * 1024;
    static readonly ConcurrentDictionary<string, SFTPHighlighter> Stores = new(StringComparer.OrdinalIgnoreCase);
    readonly string root, settings;
    readonly SemaphoreSlim children = new(2);
    State? state;

    public sealed record State(string Package, string Executable, Dictionary<string, string> Files, bool Enabled);
    public sealed record Candidate(State State, string OriginalPath);
    public event Action? Changed;
    public State? Current => state;

    public static SFTPHighlighter ForData(string data) => Stores.GetOrAdd(Path.GetFullPath(data), path => new(path));

    SFTPHighlighter(string data)
    {
        root = Path.Combine(data, "text-highlighter");
        settings = Path.Combine(root, "settings.json");
        try
        {
            if (!File.Exists(settings)) return;
            using var input = File.OpenRead(settings);
            if (input.Length > 64 * 1024) return;
            var saved = JsonSerializer.Deserialize<State>(input);
            if (saved != null && Valid(saved)) state = saved;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { }
    }

    public Task<Candidate> StageAsync(string path) => Task.Run(() =>
    {
        path = Path.GetFullPath(path);
        if (!Path.GetExtension(path).Equals(".exe", StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Select a Windows executable.");
        Directory.CreateDirectory(root);
        RejectLink(root);
        string package = Guid.NewGuid().ToString("N");
        string destination = Path.Combine(root, package);
        Directory.CreateDirectory(destination);
        try
        {
            var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            string executable = Path.GetFileName(path);
            long total = 0;
            var source = Path.GetDirectoryName(path)!;
            foreach (var file in Directory.EnumerateFiles(source, "*.dll").Prepend(path))
            {
                string name = Path.GetFileName(file);
                RejectLink(file);
                var size = new FileInfo(file).Length;
                total += size;
                if (!SafeName(name) || files.Count >= 128 || size <= 0 || size > MaximumFileBytes || total > MaximumPackageBytes)
                    throw new InvalidDataException("Highlighter package exceeds its size limit.");
                var copy = Path.Combine(destination, name);
                using (var input = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    if (input.Length != size) throw new IOException("Highlighter package changed.");
                    File.Copy(file, copy); // Preserve Windows alternate streams, including the download zone.
                }
                using var staged = File.OpenRead(copy);
                using (var pe = new PEReader(staged, PEStreamOptions.LeaveOpen))
                {
                    var header = pe.PEHeaders;
                    bool dll = header.CoffHeader.Characteristics.HasFlag(Characteristics.Dll);
                    if (header.PEHeader == null || dll == name.Equals(executable, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("Expected an executable and optional runtime DLLs.");
                }
                staged.Position = 0;
                files.Add(name, Convert.ToHexString(SHA256.HashData(staged)));
            }
            return new Candidate(new State(package, executable, files, false), path);
        }
        catch
        {
            DeletePackage(package);
            throw;
        }
    });

    public void Discard(Candidate candidate) => DeletePackage(candidate.State.Package);

    public Task<SFTPHighlightInfo> TestAsync(Candidate candidate, CancellationToken token) =>
        InfoAsync(candidate.State, token);

    public void Install(Candidate candidate) => Save(candidate.State);

    public void Enable(bool enabled)
    {
        if (state is {} current) Save(current with { Enabled = enabled });
    }

    public void Remove() => Save(null);

    void Save(State? next)
    {
        Directory.CreateDirectory(root);
        RejectLink(root);
        string temporary = Path.Combine(root, Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            File.WriteAllBytes(temporary, JsonSerializer.SerializeToUtf8Bytes(next));
            File.Move(temporary, settings, overwrite: true);
        }
        finally { File.Delete(temporary); }
        var previous = state;
        state = next;
        Changed?.Invoke();
        if (previous != null && previous.Package != next?.Package) DeletePackage(previous.Package);
    }

    void DeletePackage(string package)
    {
        if (!Guid.TryParseExact(package, "N", out _)) return;
        try { Directory.Delete(Path.Combine(root, package), recursive: true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    static bool SafeName(string name) => name.Length is > 0 and <= 255 &&
        name != "." && name != ".." && name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 &&
        !name.EndsWith('.') && !name.EndsWith(' ') && name.IndexOfAny(['/', '\\', ':']) < 0;

    static bool Valid(State saved) =>
        Guid.TryParseExact(saved.Package, "N", out _) && saved.Executable != null && SafeName(saved.Executable) &&
        saved.Executable.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) &&
        saved.Files is { Count: > 0 and <= 128 } && saved.Files.ContainsKey(saved.Executable) &&
        saved.Files.All(x => SafeName(x.Key) && (x.Key == saved.Executable || x.Key.EndsWith(".dll", StringComparison.OrdinalIgnoreCase)) &&
            x.Value is { Length: 64 } && x.Value.All(Uri.IsHexDigit));

    static void RejectLink(string path)
    {
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Highlighter package contains a reparse point.");
    }

    public async Task<SFTPHighlightInfo> InfoAsync(State source, CancellationToken token) =>
        SFTPHighlighterProtocol.ReadInfo(await InvokeAsync(source, "--ion-highlighter-info", null,
            SFTPHighlighterProtocol.InfoBytes, TimeSpan.FromSeconds(5), token).ConfigureAwait(false));

    public async Task<SFTPHighlightResult> HighlightAsync(State source, SFTPHighlightInfo info,
        string text, string path, string language, CancellationToken token)
    {
        string id = Guid.NewGuid().ToString("N");
        var input = SFTPHighlighterProtocol.Request(text, path, language, id, info);
        if (input == null) return new("too_large", null, []);
        byte[] output = await InvokeAsync(source, "--ion-highlighter-request", input,
            info.ResponseBytes, TimeSpan.FromSeconds(3), token).ConfigureAwait(false);
        return SFTPHighlighterProtocol.ReadResponse(output, id, language, text, info);
    }

    async Task<byte[]> InvokeAsync(State source, string command, byte[]? input, int limit,
        TimeSpan timeout, CancellationToken token)
    {
        await children.WaitAsync(token).ConfigureAwait(false);
        try
        {
            // Hashing and process startup must not run on the window dispatcher.
            return await Task.Run(() => RunAsync(source, command, input, limit, timeout, token), token).ConfigureAwait(false);
        }
        finally { children.Release(); }
    }

    async Task<byte[]> RunAsync(State source, string command, byte[]? input, int limit,
        TimeSpan timeout, CancellationToken token)
    {
        if (!Valid(source)) throw new InvalidDataException("Invalid highlighter configuration.");
        string directory = Path.Combine(root, source.Package);
        var locks = new List<FileStream>();
        try
        {
            RejectLink(root);
            RejectLink(directory);
            // Hold the executable and adjacent DLLs open without write/delete sharing throughout the run.
            foreach (var file in Directory.EnumerateFiles(directory))
                if (!source.Files.ContainsKey(Path.GetFileName(file)))
                    throw new IOException("Highlighter package changed.");
            long total = 0;
            foreach (var (name, digest) in source.Files)
            {
                token.ThrowIfCancellationRequested();
                string path = Path.Combine(directory, name);
                RejectLink(path);
                var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
                locks.Add(stream);
                total += stream.Length;
                if (stream.Length > MaximumFileBytes || total > MaximumPackageBytes ||
                    !Convert.ToHexString(await SHA256.HashDataAsync(stream, token).ConfigureAwait(false))
                        .Equals(digest, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("Highlighter package changed.");
            }

            var start = new ProcessStartInfo(Path.Combine(directory, source.Executable))
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = directory,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardInputEncoding = new System.Text.UTF8Encoding(false)
            };
            start.ArgumentList.Add(command);
            start.Environment.Clear();
            start.Environment["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            start.Environment["PATH"] = Environment.SystemDirectory;
            token.ThrowIfCancellationRequested();
            using var process = Process.Start(start) ?? throw new IOException("Cannot start highlighter.");
            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
            deadline.CancelAfter(timeout);
            void Kill()
            {
                try { process.Kill(entireProcessTree: true); }
                catch (InvalidOperationException) { }
                catch (System.ComponentModel.Win32Exception) { }
            }
            using var cancellation = deadline.Token.Register(Kill);

            async Task<T> Watch<T>(Task<T> operation)
            {
                try { return await operation.ConfigureAwait(false); }
                catch { deadline.Cancel(); throw; }
            }

            var stdout = Watch(ReadAsync(process.StandardOutput.BaseStream, limit, keep: true, deadline.Token));
            var stderr = Watch(ReadAsync(process.StandardError.BaseStream, 64 * 1024, keep: false, deadline.Token));
            async Task<bool> WriteAsync()
            {
                using var writer = process.StandardInput;
                if (input != null) await writer.BaseStream.WriteAsync(input, deadline.Token).ConfigureAwait(false);
                return true;
            }
            var write = Watch(WriteAsync());
            var exit = process.WaitForExitAsync(deadline.Token);
            try
            {
                await Task.WhenAll(stdout, stderr, write, exit).WaitAsync(deadline.Token).ConfigureAwait(false);
                if (process.ExitCode != 0) throw new IOException("Highlighter execution failed.");
                return await stdout.ConfigureAwait(false);
            }
            finally
            {
                if (!process.HasExited) Kill();
                // Observe pipe faults after closing the process so no background task owns its streams.
                process.StandardOutput.Dispose();
                process.StandardError.Dispose();
                _ = Task.WhenAll(stdout, stderr, write, exit).ContinueWith(task => _ = task.Exception,
                    CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default);
            }
        }
        finally
        {
            foreach (var stream in locks) stream.Dispose();
        }
    }

    static async Task<byte[]> ReadAsync(Stream source, int limit, bool keep, CancellationToken token)
    {
        using var data = new MemoryStream();
        var buffer = new byte[8192];
        int total = 0;
        while (true)
        {
            int count = await source.ReadAsync(buffer.AsMemory(0, Math.Min(buffer.Length, limit - total + 1)), token)
                .ConfigureAwait(false);
            if (count == 0) return data.ToArray();
            total += count;
            if (total > limit) throw new InvalidDataException("Highlighter output exceeds its limit.");
            if (keep) data.Write(buffer, 0, count);
        }
    }
}
